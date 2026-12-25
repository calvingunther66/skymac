"""Writes what skymac needs to run the model: `uv run frame-model export`.

The encoder is Google's, unchanged: post-training was not 3 points better, so by the rule set before training the simpler
model is used. Only the small answer layers come from the owner's screens. Nothing here may go into the repository.
"""

import hashlib
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy as np
import torch
from torch import nn

from .convert import convert
from .encoder import BOS, EOS, HIDDEN, PAD, SIZE, folder, load
from .encoder import Words
from .heads import TASK_FEATURES, Heads
from .paths import DATA_DIR, private, seal
from .questions import BELIEVED, NAMES

APP_DIR = DATA_DIR.parent / "frame-classifier"
LENGTH = 256


def write_tokenizer(path: Path) -> dict[str, int]:
    """The tokenizer as sorted tables that Swift reads in place: characters, single bytes, merges. Returns the special words."""
    saved = json.loads((folder() / "tokenizer.json").read_text())
    vocabulary = saved["model"]["vocab"]
    letters = sorted((ord(t), i) for t, i in vocabulary.items() if len(t) == 1)
    merges = sorted(
        ((vocabulary[a] << 32) | vocabulary[b], rank, vocabulary[a + b]) for rank, (a, b) in enumerate(saved["model"]["merges"]))
    with path.open("wb") as f:
        f.write(np.array([0x534B544B, len(letters), len(merges), 0], "<u4").tobytes())
        f.write(np.array(letters, "<u4").tobytes())
        f.write(np.array([vocabulary[f"<0x{n:02X}>"] for n in range(256)], "<u4").tobytes())
        f.write(np.array(merges, [("pair", "<u8"), ("rank", "<u4"), ("id", "<u4")]).tobytes())
    return {t["content"]: t["id"] for t in saved["added_tokens"]}


class SameTask(nn.Module):
    def __init__(self, heads):
        super().__init__()
        self.pair = heads.same_task

    def forward(self, new, old, extra):
        return self.pair(new, old, extra).sigmoid()


def convert_same_task(heads, path: Path):
    import coremltools as ct

    model = SameTask(heads).eval()
    example = (torch.randn(1, SIZE), torch.randn(1, SIZE), torch.randn(1, TASK_FEATURES))
    names = ("new", "old", "extra")
    ct.convert(
        torch.jit.trace(model, example), convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15,
        inputs=[ct.TensorType(n, e.shape, np.float32) for n, e in zip(names, example)],
        outputs=[ct.TensorType("same_task", dtype=np.float32)], compute_precision=ct.precision.FLOAT32).save(str(path))


def smaller(path: Path) -> Path:
    """8-bit weights: half the memory, and 99% of the activities stay the same."""
    import coremltools as ct
    import coremltools.optimize.coreml as cto

    model = ct.models.MLModel(str(path), skip_model_load=True)
    how = cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048)
    out = path.with_name(path.stem + "8.mlpackage")
    shutil.rmtree(out, ignore_errors=True)
    cto.linear_quantize_weights(model, cto.OptimizationConfig(global_config=how)).save(str(out))
    return out


def run():
    weights = private("frozen_heads.pt")
    heads = Heads()
    heads.load_state_dict(torch.load(weights, map_location="cpu", weights_only=True))
    heads.eval()
    with tempfile.TemporaryDirectory(dir=DATA_DIR.parent) as made:
        new = Path(made) / "new"
        new.mkdir()
        special = write_tokenizer(new / "tokenizer.bin")
        Words().table.tofile(new / "words.bin")
        full = convert(load(LENGTH), heads, "FrameModelUnchanged", LENGTH)
        packages = {"Encoder": smaller(full), "SameTask": Path(made) / "SameTask.mlpackage"}
        convert_same_task(heads, packages["SameTask"])
        for name, package in packages.items():
            done = subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), made], check=True, capture_output=True, text=True)
            assert not done.stderr or "error" not in done.stderr.lower(), done.stderr
            (Path(made) / f"{package.stem}.mlmodelc").rename(new / f"{name}.mlmodelc")
        (new / "model.json").write_text(json.dumps({
            "format": 1, "version": hashlib.sha256(weights.read_bytes()).hexdigest()[:12], "names": NAMES, "believed": BELIEVED,
            "length": LENGTH, "hidden": HIDDEN, "size": SIZE, "pad": PAD, "begin": BOS, "end": EOS, "special": special}))
        for file in new.rglob("*"):
            file.chmod(0o700) if file.is_dir() else seal(file)
        new.chmod(0o700)
        shutil.rmtree(APP_DIR, ignore_errors=True)
        new.rename(APP_DIR)
    print(APP_DIR, f"{sum(f.stat().st_size for f in APP_DIR.rglob('*') if f.is_file()) / 1e6:.0f} MB")
