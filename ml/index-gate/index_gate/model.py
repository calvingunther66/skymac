"""The exported model: one weight per feature. Small enough to read, and it holds nothing but numbers."""

import json
from pathlib import Path

import numpy as np

FORMAT = 1


class Model:
    """Logistic regression on standardised features. A missing feature counts as average, so it has no influence."""

    def __init__(self, spec: dict):
        self.spec = spec
        self.weight, self.mean, self.scale = (np.array(spec[k], dtype=float) for k in ("weight", "mean", "scale"))
        self.bias = spec["bias"]

    def raw(self, x: np.ndarray) -> np.ndarray:
        return np.nan_to_num((x - self.mean) / self.scale) @ self.weight + self.bias

    def score(self, x: np.ndarray) -> np.ndarray:
        """Probability that the cloud model would say essentially the same."""
        return 1 / (1 + np.exp(-self.raw(x)))


def load(path: Path) -> Model:
    return Model(json.loads(Path(path).read_text()))
