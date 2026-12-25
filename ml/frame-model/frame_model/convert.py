"""Core ML for the Neural Engine, and proof that the converted model still says the same."""

import shutil
import time

import numpy as np
import torch
from torch import nn

from .encoder import HIDDEN, Encoder
from .heads import Heads
from .paths import private


class Exported(nn.Module):
    """The encoder and the two answers that need one screen only. Pair answers use `vector` and run on the CPU."""

    def __init__(self, encoder: Encoder, heads=None):
        super().__init__()
        self.encoder, self.heads = encoder, heads

    def forward(self, words, mask):
        vector = self.encoder(words, mask)
        if self.heads is None:
            return vector
        return vector, self.heads.activity(vector), self.heads.sensitive(vector)


def convert(encoder, heads, name: str, length=256):
    import coremltools as ct

    model = Exported(encoder.cpu().float().eval(), heads.cpu().float().eval() if heads else None).eval()
    example = (torch.randn(1, length, HIDDEN), torch.ones(1, length))
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    outputs = ["vector", "activity", "sensitive"][: 3 if heads else 1]
    package = ct.convert(
        traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15,
        inputs=[ct.TensorType("words", (1, length, HIDDEN), np.float16), ct.TensorType("mask", (1, length), np.float16)],
        outputs=[ct.TensorType(o, dtype=np.float16) for o in outputs], compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    path = private(f"{name}.mlpackage")
    shutil.rmtree(path, ignore_errors=True)
    package.save(str(path))
    return path


def measure(path, words, rows, units="CPU_AND_NE", runs=100):
    """(seconds to load, milliseconds per text, outputs)."""
    import coremltools as ct

    started = time.time()
    model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit[units])
    loaded = time.time() - started
    length = model.get_spec().description.input[0].type.multiArrayType.shape[1]
    out, spent = [], []
    for row in rows:
        w, m = words.batch([row], length)
        feed = {"words": w.numpy().astype(np.float16), "mask": m.numpy().astype(np.float16)}
        began = time.perf_counter()
        out.append(model.predict(feed))
        spent.append((time.perf_counter() - began) * 1000)
    while len(spent) < runs:
        began = time.perf_counter()
        model.predict(feed)
        spent.append((time.perf_counter() - began) * 1000)
    return loaded, np.array(spent), out


def main():
    """Converts merged.pt, written by the notebook."""
    saved = torch.load(private("merged.pt"), map_location="cpu", weights_only=True)
    encoder, heads = Encoder(), Heads()
    encoder.load_state_dict(saved["encoder"]), heads.load_state_dict(saved["heads"])
    print(convert(encoder, heads, "FrameModel"))


if __name__ == "__main__":
    main()
