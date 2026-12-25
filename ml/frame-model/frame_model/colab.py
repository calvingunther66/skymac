"""The steps of the notebook, one function each. Every step picks up where it stopped."""

import json
import shutil
import subprocess
import zipfile
from pathlib import Path

import torch

from . import evaluate, teacher, training
from .data import Data
from .encoder import Words, load
from .heads import Heads
from .paths import DATA_DIR, private

RESULT = ("report.json", "answers.npz", "labels.jsonl", "best.pt", "heads.pt", "frozen_heads.pt")


def gpu():
    if not torch.cuda.is_available():
        raise SystemExit("No GPU. Choose Runtime > Change runtime type > T4 GPU, then run again.")
    info = torch.cuda.get_device_properties(0)
    print(f"{info.name}, {info.total_memory / 1e9:.0f} GB")
    return info.total_memory / 1e9


def label(limit=None):
    size = gpu()
    # The larger teacher makes fewer mistakes, but needs 16 GB for itself.
    name, batch = ("google/gemma-4-E4B-it", 32) if size > 21 else ("google/gemma-4-E2B-it", 8)
    print("teacher:", name)
    t = teacher.Teacher(name)
    teacher.run(t, batch, limit)
    private("teacher.txt").write_text(name)
    del t
    torch.cuda.empty_cache()


def look_at_labels(data: Data):
    """Counts only: enough to notice a teacher that always says the same."""
    from collections import Counter

    from .questions import NAMES

    said = Counter(NAMES[max(range(len(NAMES)), key=s["activity"].__getitem__)] for s in data.screens)
    agree = sum(s["picks"][0] == s["picks"][1] for s in data.screens) / len(data.screens)
    same = [s["same_task"] for s in data.screens if s["same_task"] is not None]
    print(len(data.screens), "screens:", dict(said.most_common()))
    print(f"same answer in both orders: {agree:.0%}; same task: {sum(p >= .5 for p in same) / len(same):.0%}; "
          f"private: {sum(s['sensitive'] >= .5 for s in data.screens) / len(data.screens):.0%}")


def vectors(data, encoder, name, parts=("train", "validation", "test")):
    path = private(name)
    if path.exists():
        return torch.load(path, weights_only=True)
    frames = set().union(*(training.frames_of(*data.part(p)) for p in parts))
    out = training.encode(encoder, data, frames, device=training.DEVICE, log=print)
    torch.save(out, path)
    return out


def train(epochs=3, max_steps=None):
    """First the answer layers on the unchanged model, then everything together."""
    data = Data(Words())
    look_at_labels(data)
    print("reading every screen with the unchanged model")
    before = vectors(data, load(), "vectors-frozen.pt")
    frozen = training.train_heads(data, before)
    torch.save(frozen.state_dict(), private("frozen_heads.pt"))
    best = private("best.pt")
    if not private("trained.txt").exists():
        heads = Heads()
        heads.load_state_dict(frozen.state_dict())
        print("post-training")
        training.train_all(data, load(), heads, epochs=epochs, max_steps=max_steps, checkpoint=best)
        private("trained.txt").write_text("done")
        private("vectors-trained.pt").unlink(missing_ok=True)
    return data, before, frozen


def trained():
    encoder, heads = load(), Heads()
    training.restore(encoder, heads, private("best.pt"))
    return encoder, heads


def judge(data, before, frozen):
    encoder, heads = trained()
    after = vectors(data, encoder, "vectors-trained.pt", parts=("test",))
    screens, pairs = data.part("test")
    out = {"trained": evaluate.answers(heads, after, screens, pairs), "unchanged model": evaluate.answers(frozen, before, screens, pairs),
           "word counts": evaluate.counted_words(data)}
    evaluate.save(out, screens, private("answers.npz"))
    person = {k: evaluate.against_person(screens, v) for k, v in out.items()}
    report = {
        "teacher": {k: evaluate.against_teacher(screens, v) for k, v in out.items()},
        "person": person if person["trained"] else None,
        "reuse": evaluate.reuse_report(pairs, {
            "trained": out["trained"]["reuse"], "unchanged model": out["unchanged model"]["reuse"], "small gate": evaluate.small_gate(pairs),
            "same words": [p["features"][0] for p in pairs]}),
        "screens": {p: len(data.part(p)[0]) for p in ("train", "validation", "test")},
    }
    report["verdict"] = evaluate.verdict(report)
    private("report.json").write_text(json.dumps(report, indent=1))
    for name, r in report["teacher"].items():
        print(f"{name:16}", {k: round(v, 3) for k, v in r.items() if isinstance(v, float)})
    print("reuse", json.dumps(report["reuse"], indent=1))
    print("\n".join(report["verdict"]))
    return encoder, heads


def package(encoder, heads, here: Path):
    """Core ML needs an older torch than Colab has, so the conversion gets its own environment."""
    torch.save({"encoder": encoder.cpu().float().state_dict(), "heads": heads.cpu().float().state_dict()}, private("merged.pt"))
    torch.save(heads.state_dict(), private("heads.pt"))
    env = Path("/content/coreml")
    if not (env / "bin/python").exists():
        subprocess.run(["uv", "venv", "-q", "--python", "3.12", str(env)], check=True)
        subprocess.run(["uv", "pip", "install", "-q", "--python", str(env / "bin/python"), "torch==2.7.1", "--index-url", "https://download.pytorch.org/whl/cpu"], check=True)
        subprocess.run(["uv", "pip", "install", "-q", "--python", str(env / "bin/python"), "coremltools==9.0", "numpy<2.4", "safetensors", "tokenizers", "huggingface-hub"], check=True)
    done = subprocess.run([str(env / "bin/python"), "-W", "ignore", "-m", "frame_model.convert"], cwd=here, capture_output=True, text=True)
    if done.returncode:
        print("The conversion failed; the result still holds the weights.\n", done.stderr[-1500:])
    result = Path("/content/frame-model-result.zip")
    with zipfile.ZipFile(result, "w", zipfile.ZIP_DEFLATED) as z:
        for name in RESULT:
            if private(name).exists():
                z.write(private(name), name)
        for file in private("FrameModel.mlpackage").rglob("*"):
            if file.is_file():
                z.write(file, file.relative_to(DATA_DIR))
    print(result, f"{result.stat().st_size / 1e6:.0f} MB")
    return result


def erase():
    shutil.rmtree(DATA_DIR, ignore_errors=True)
    for path in ("/content/skymac-frames.zip", "/content/frame-model-result.zip"):
        Path(path).unlink(missing_ok=True)
    print("Your screens, labels and weights are gone from this machine.")
