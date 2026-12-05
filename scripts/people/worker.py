"""Local, opt-in People pass for the MindSearch macOS development build.

Only reads media already admitted by DigUp's crawler. No network or external identity
lookup. All names are supplied by the user. Keep source observations even when ignored.
"""
import argparse
import json
import os
import signal
import sqlite3
import sys
import time
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageOps
from sklearn.cluster import DBSCAN

try:
    import pillow_heif
    pillow_heif.register_heif_opener()
except ImportError:
    pass

VERSION = "yunet-2023mar+sface-2021dec-v1"
# Conservative initial values; tune with a consented personal library.
MATCH = 0.48
MARGIN = 0.08
CLUSTER_DISTANCE = 0.48
FRAME_SECONDS = 3.0
MAX_VIDEO_FRAMES = 1200
STOP = False

SCHEMA = """
CREATE TABLE IF NOT EXISTS people_groups (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT,
    status TEXT NOT NULL DEFAULT 'unknown' CHECK(status IN ('unknown','named','ignored')),
    review_after REAL NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS people_faces (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
    group_id INTEGER REFERENCES people_groups(id) ON DELETE SET NULL,
    time REAL,
    embedding BLOB NOT NULL,
    thumb BLOB NOT NULL,
    quality REAL NOT NULL,
    manual INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS people_faces_file ON people_faces(file);
CREATE INDEX IF NOT EXISTS people_faces_group ON people_faces(group_id);
CREATE TABLE IF NOT EXISTS people_scans (
    file INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
    mtime REAL NOT NULL, size INTEGER NOT NULL,
    version TEXT NOT NULL, error TEXT
);
CREATE TABLE IF NOT EXISTS people_state (
    id INTEGER PRIMARY KEY CHECK(id=1),
    phase TEXT NOT NULL, done INTEGER NOT NULL, total INTEGER NOT NULL,
    errors INTEGER NOT NULL, message TEXT NOT NULL
);
"""

def stopped(*_):
    global STOP
    STOP = True

def should_stop(parent, enabled):
    return STOP or os.getppid() != parent or not enabled.is_file()

def watch_parent(parent):
    # On Windows getppid() stays unchanged even after the parent exits.
    if os.name != "nt":
        return lambda: os.getppid() == parent, lambda: None
    import ctypes
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    kernel.WaitForSingleObject.restype = wintypes.DWORD
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.CloseHandle.restype = wintypes.BOOL
    handle = kernel.OpenProcess(0x00100000, False, parent)  # SYNCHRONIZE
    return (lambda: bool(handle) and kernel.WaitForSingleObject(handle, 0) == 258,
            lambda: kernel.CloseHandle(handle) if handle else None)

def connect(path):
    db = sqlite3.connect(path, timeout=30)
    db.execute("PRAGMA foreign_keys=ON")
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript(SCHEMA)
    return db

def progress(db, phase, done=0, total=0, errors=0, message=""):
    with db:
        db.execute("INSERT OR REPLACE INTO people_state VALUES(1,?,?,?,?,?)",
                   (phase, done, total, errors, message))

def normalized(vec):
    vec = np.asarray(vec, dtype=np.float32).reshape(-1)
    norm = np.linalg.norm(vec)
    if len(vec) != 128 or not np.isfinite(norm) or norm < 1e-8:
        raise ValueError("invalid face vector")
    return vec / norm

def decode_vector(blob):
    return normalized(np.frombuffer(blob, dtype="<f4"))

def image_frames(path, kind, stop):
    if kind != "video":
        with Image.open(path) as im:
            im = ImageOps.exif_transpose(im).convert("RGB")
            im.thumbnail((1600, 1600), Image.Resampling.LANCZOS)
            yield None, cv2.cvtColor(np.asarray(im), cv2.COLOR_RGB2BGR)
        return
    capture = cv2.VideoCapture(path)
    try:
        if not capture.isOpened():
            raise ValueError("cannot decode video")
        fps = capture.get(cv2.CAP_PROP_FPS)
        frame_count = capture.get(cv2.CAP_PROP_FRAME_COUNT)
        duration = frame_count / fps if fps > 0 and frame_count > 0 else 0
        if not np.isfinite(duration) or duration <= 0:
            raise ValueError("video duration unavailable")
        step = max(FRAME_SECONDS, duration / MAX_VIDEO_FRAMES)
        decoded = 0
        for i in range(min(MAX_VIDEO_FRAMES, int(np.ceil(duration / step)))):
            if stop():
                raise InterruptedError()
            t = i * step
            capture.set(cv2.CAP_PROP_POS_MSEC, t * 1000)
            ok, frame = capture.read()
            if ok:
                decoded += 1
                actual = capture.get(cv2.CAP_PROP_POS_MSEC) / 1000
                yield (actual if np.isfinite(actual) and actual > 0 else t), frame
        if not decoded:
            raise ValueError("no video frames decoded")
    finally:
        capture.release()

class Models:
    def __init__(self, directory):
        self.detector = cv2.FaceDetectorYN.create(
            str(directory / "face_detection_yunet_2023mar.onnx"), "", (320, 320), 0.85, 0.3, 5000)
        self.recognizer = cv2.FaceRecognizerSF.create(
            str(directory / "face_recognition_sface_2021dec.onnx"), "")

    def faces(self, frame):
        height, width = frame.shape[:2]
        if max(height, width) > 1600:
            scale = 1600 / max(height, width)
            frame = cv2.resize(frame, (max(1, round(width * scale)), max(1, round(height * scale))))
        height, width = frame.shape[:2]
        if min(height, width) < 32:
            return
        self.detector.setInputSize((width, height))
        _, detections = self.detector.detect(frame)
        if detections is None:
            return
        for face in detections:
            if min(face[2], face[3]) < 32:
                continue
            aligned = self.recognizer.alignCrop(frame, face)
            vec = normalized(self.recognizer.feature(aligned))
            ok, jpeg = cv2.imencode(".jpg", aligned, [cv2.IMWRITE_JPEG_QUALITY, 82])
            if ok:
                yield vec.astype("<f4").tobytes(), jpeg.tobytes(), float(face[-1])

def in_scope(path, roots):
    path = os.path.normcase(os.path.realpath(path))
    for root in roots:
        root = os.path.normcase(os.path.realpath(root))
        try:
            if os.path.commonpath((path, root)) == root:
                return True
        except ValueError:
            pass
    return False

def assign(db, stop):
    # Load established groups from stored observations, not from a separate mutable
    # model. Edits made in the UI are effective on the next pass. Ignored people are
    # distinct groups, not one giant 'stranger' centroid.
    groups = {}
    for group, blob in db.execute("""
        SELECT p.group_id,p.embedding FROM people_faces p
        JOIN people_groups g ON g.id=p.group_id
        JOIN files f ON f.id=p.file
        JOIN people_scans s ON s.file=f.id AND s.mtime=f.mtime AND s.size=f.size
        WHERE g.status='unknown' OR p.manual=1
    """):
        groups.setdefault(group, []).append(decode_vector(blob))
    ids = sorted(groups)
    centers = np.stack([normalized(np.mean(groups[i], axis=0)) for i in ids]) if ids else None
    rows = list(db.execute("""
        SELECT p.id,p.embedding,p.file FROM people_faces p
        JOIN files f ON f.id=p.file
        JOIN people_scans s ON s.file=f.id AND s.mtime=f.mtime AND s.size=f.size
        WHERE p.manual=0 AND p.group_id IS NULL
        ORDER BY p.id
    """))
    if not rows:
        return
    features = np.stack([decode_vector(r[1]) for r in rows])
    remaining = []
    updates = []
    for start in range(0, len(rows), 512):
        if stop():
            raise InterruptedError()
        block = features[start:start+512]
        scores = block @ centers.T if centers is not None else None
        for offset in range(len(block)):
            i = start + offset
            if scores is not None:
                order = np.argsort(scores[offset])
                best = int(order[-1])
                second = float(scores[offset, order[-2]]) if len(order) > 1 else -1
                if scores[offset, best] >= MATCH and scores[offset, best] - second >= MARGIN:
                    updates.append((ids[best], rows[i][0]))
                    continue
            remaining.append(i)
    # DBSCAN's brute-force neighborhoods can grow quadratically. Bounded batches keep
    # laptop memory predictable; extremely large libraries may produce split groups,
    # which the review UI can merge. Noise gets singleton groups.
    new_groups = []
    for start in range(0, len(remaining), 4000):
        if stop():
            raise InterruptedError()
        indices = remaining[start:start+4000]
        labels = DBSCAN(eps=CLUSTER_DISTANCE, min_samples=2, metric="cosine",
                        algorithm="brute", n_jobs=1).fit_predict(features[indices])
        buckets = {}
        for i, label in zip(indices, labels):
            key = int(label) if label >= 0 else ("noise", i)
            buckets.setdefault(key, []).append(rows[i][0])
        new_groups.extend(buckets.values())
    if stop():
        raise InterruptedError()
    # Existing groups keep their IDs: UI corrections remain stable across scans.
    # If a group was merged/deleted during this calculation, leave the face
    # unassigned; the next pass will recover it.
    guard = " AND manual=0 AND group_id IS NULL"
    with db:
        # Serialize the last stop check with clearing the People tables.
        db.execute("BEGIN IMMEDIATE")
        if stop():
            raise InterruptedError()
        for group, face in updates:
            if db.execute("SELECT 1 FROM people_groups WHERE id=?", (group,)).fetchone():
                db.execute("UPDATE people_faces SET group_id=? WHERE id=?" + guard, (group, face))
        for members in new_groups:
            group = db.execute("INSERT INTO people_groups DEFAULT VALUES").lastrowid
            db.executemany("UPDATE people_faces SET group_id=? WHERE id=?" + guard,
                           ((group, face) for face in members))
        db.execute("DELETE FROM people_groups WHERE status='unknown' AND NOT EXISTS "
                   "(SELECT 1 FROM people_faces WHERE group_id=people_groups.id)")

def run(args):
    directory = Path(args.index)
    enabled = directory / "people-enabled"
    if not enabled.is_file():
        return
    parent = os.getppid()
    cancel = Path(args.cancel_file) if args.cancel_file else None
    parent_alive, close_parent = watch_parent(parent)
    stop = lambda: (should_stop(parent, enabled) or not parent_alive()
                    or (cancel is not None and cancel.exists()))
    cv2.setNumThreads(2)
    roots = [os.path.realpath(root) for root in args.roots]
    db = connect(directory / "index.sqlite")
    try:
        rows = [r for r in db.execute("""
            SELECT f.id,f.path,f.kind,f.mtime,f.size
            FROM files f LEFT JOIN people_scans s ON s.file=f.id
            WHERE f.kind IN ('image','screenshot','video')
            AND (s.file IS NULL OR s.mtime != f.mtime OR s.size != f.size OR s.version != ?)
            ORDER BY f.mtime DESC
        """, (VERSION,)) if in_scope(r[1], roots)]
        # Don't leave stale thumbnails/labels visible for changed files.
        with db:
            db.execute("""DELETE FROM people_faces WHERE file IN (
                SELECT f.id FROM files f JOIN people_scans s ON s.file=f.id
                WHERE s.mtime!=f.mtime OR s.size!=f.size OR s.version!=?)""", (VERSION,))
        errors = 0
        progress(db, "faces", 0, len(rows))
        if rows:
            models = Models(Path(args.models))
        for done, (fid, path, kind, mtime, size) in enumerate(rows, 1):
            if stop():
                raise InterruptedError()
            observations = []
            problem = None
            try:
                for t, frame in image_frames(path, kind, stop):
                    for vec, thumb, quality in models.faces(frame):
                        observations.append((fid, t, vec, thumb, quality))
                if stop():
                    raise InterruptedError()
            except InterruptedError:
                raise
            except Exception as exc:
                problem = str(exc)[:300]
                errors += 1
                observations = []
            with db:
                db.execute("BEGIN IMMEDIATE")
                if stop():
                    raise InterruptedError()
                # The source may have changed in the interim; do not commit a stale result.
                now = db.execute("SELECT mtime,size FROM files WHERE id=?", (fid,)).fetchone()
                if now == (mtime, size) and not stop():
                    db.execute("DELETE FROM people_faces WHERE file=?", (fid,))
                    db.executemany("INSERT INTO people_faces(file,time,embedding,thumb,quality) VALUES(?,?,?,?,?)",
                                   observations)
                    db.execute("INSERT OR REPLACE INTO people_scans VALUES(?,?,?,?,?)",
                               (fid, mtime, size, VERSION, problem))
            progress(db, "faces", done, len(rows), errors)
        # The helper also calls us on subsequent syncs. Avoid rebuilding reviewed
        # groups every time if nothing was added, but recover interrupted clustering.
        if rows or db.execute("SELECT 1 FROM people_faces WHERE group_id IS NULL LIMIT 1").fetchone():
            progress(db, "clustering", len(rows), len(rows), errors)
            assign(db, stop)
        progress(db, "ready", len(rows), len(rows), errors)
    except InterruptedError:
        progress(db, "paused", message="People indexing paused; it will resume on the next sync.")
        return 75
    except Exception as exc:
        progress(db, "error", message=str(exc)[:500])
        raise
    finally:
        db.close()
        close_parent()

if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, stopped)
    signal.signal(signal.SIGINT, stopped)
    parser = argparse.ArgumentParser()
    parser.add_argument("--index", required=True)
    parser.add_argument("--models", required=True)
    parser.add_argument("--cancel-file", help="Per-process cooperative cancellation marker")
    parser.add_argument("roots", nargs="*")
    sys.exit(run(parser.parse_args()) or 0)
