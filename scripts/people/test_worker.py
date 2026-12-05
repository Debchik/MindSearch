"""Offline tests with synthetic vectors; no real media or model weights."""
import sqlite3
import tempfile
import unittest
from pathlib import Path

import numpy as np
import worker

class WorkerTests(unittest.TestCase):
    def test_scope_and_unicode(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "Личные фото"
            root.mkdir()
            inside = root / "照片.jpg"
            inside.touch()
            other = Path(temp) / "Личные фото backup"
            other.mkdir()
            self.assertTrue(worker.in_scope(str(inside), [str(root)]))
            self.assertFalse(worker.in_scope(str(other / "x.jpg"), [str(root)]))

    def test_group_and_incremental_stranger(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "index.sqlite"
            with sqlite3.connect(path) as db:
                db.execute("CREATE TABLE files(id INTEGER PRIMARY KEY,path TEXT,kind TEXT,mtime REAL,size INTEGER)")
                db.executemany("INSERT INTO files VALUES(?,?,'image',1,10)", [(i, str(i)) for i in range(1,6)])
            db = worker.connect(path)
            try:
                def insert(fid, dim):
                    v = np.zeros(128, dtype="<f4")
                    v[dim] = 1
                    with db:
                        db.execute("INSERT INTO people_scans VALUES(?,1,10,?,NULL)", (fid, worker.VERSION))
                        db.execute("INSERT INTO people_faces(file,embedding,thumb,quality) VALUES(?,?,?,1)",
                                   (fid, v.tobytes(), b"thumb"))
                insert(1, 0)
                insert(2, 0)
                insert(3, 1)
                insert(4, 1)
                worker.assign(db, lambda: False)
                groups = db.execute("SELECT group_id FROM people_faces ORDER BY file").fetchall()
                self.assertEqual(groups[0], groups[1])
                self.assertEqual(groups[2], groups[3])
                self.assertNotEqual(groups[0], groups[2])
                stranger = groups[0][0]
                with db:
                    db.execute("UPDATE people_groups SET status='ignored' WHERE id=?", (stranger,))
                    db.execute("UPDATE people_faces SET manual=1 WHERE group_id=?", (stranger,))
                insert(5, 0)
                worker.assign(db, lambda: False)
                self.assertEqual(db.execute("SELECT group_id FROM people_faces WHERE file=5").fetchone()[0], stranger)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM people_faces").fetchone()[0], 5)
                self.assertEqual(db.execute("SELECT group_id FROM people_faces WHERE file=3").fetchone(), groups[2])
            finally:
                db.close()

if __name__ == "__main__":
    unittest.main()
