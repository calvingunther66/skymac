"""Packs what the notebook needs into one file: the chosen screens as masked text, and this package. No pictures."""

import json
import shutil
import zipfile
from pathlib import Path

from index_gate.paths import DATA_DIR as GATE_DIR

from .paths import private, seal
from .render import LEFT_OUT

NEEDED = ("screens.jsonl", "pairs.jsonl", "texts.jsonl")


def run():
    shutil.copy2(GATE_DIR / "model.json", private("gate.json"))
    path = private("skymac-frames.zip")
    code = Path(__file__).parent
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name in (*NEEDED, "gate.json", "checked.jsonl"):
            if private(name).exists():
                z.write(private(name), f"data/{name}")
        for file in sorted(code.glob("*.py")):
            z.write(file, f"frame_model/{file.name}")
    seal(path)
    texts = [json.loads(x)["text"] for x in private("texts.jsonl").open()]
    print(path, f"{path.stat().st_size / 1e6:.1f} MB,", len(texts), "screens for pairs,", sum(LEFT_OUT in t for t in texts), "of them private and left out")
