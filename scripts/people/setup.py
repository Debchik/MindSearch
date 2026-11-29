"""Download verified model files; prepare the local developer runtime."""
import hashlib
import json
import os
from pathlib import Path
import sys
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
BASE = "https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/"
MODELS = {
    "face_detection_yunet/face_detection_yunet_2023mar.onnx":
        "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4",
    "face_recognition_sface/face_recognition_sface_2021dec.onnx":
        "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79",
}

def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def main():
    index = Path(sys.argv[1]).resolve()
    models = ROOT / ".dev" / "people-models"
    index.mkdir(parents=True, exist_ok=True)
    models.mkdir(parents=True, exist_ok=True)
    for remote, expected in MODELS.items():
        dest = models / Path(remote).name
        if dest.exists() and digest(dest) == expected:
            continue
        print("Downloading", dest.name, flush=True)
        temp = dest.with_suffix(".part")
        try:
            urllib.request.urlretrieve(BASE + remote, temp)
            if digest(temp) != expected:
                raise RuntimeError("Model SHA256 mismatch: " + dest.name)
            temp.replace(dest)
        finally:
            temp.unlink(missing_ok=True)
    config = dict(python=sys.executable, worker=str(ROOT / "scripts/people/worker.py"), models=str(models))
    dest = index / "people-runtime.json"
    temp = dest.with_suffix(".tmp")
    temp.write_text(json.dumps(config), encoding="utf-8")
    temp.chmod(0o600)
    temp.replace(dest)

if __name__ == "__main__":
    os.umask(0o077)
    main()
