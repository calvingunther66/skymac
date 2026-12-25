"""One small answer layer per question, on top of the shared vector."""

import torch
from torch import nn

from .encoder import SIZE
from .questions import NAMES

REUSE_FEATURES = 20        # index_gate.features.SCREEN_FEATURES
TASK_FEATURES = 2          # log of the seconds since the last screen, same app


class Pair(nn.Module):
    """Compares a screen with an earlier one. The earlier vector is stored, so this costs no second pass."""

    def __init__(self, extra: int, width=64):
        super().__init__()
        self.close, self.apart = nn.Linear(SIZE, width, bias=False), nn.Linear(SIZE, width, bias=False)
        self.out = nn.Sequential(nn.Linear(2 * width + 1 + extra, width), nn.GELU(), nn.Dropout(0.1), nn.Linear(width, 1))
        self.register_buffer("mean", torch.zeros(extra))
        self.register_buffer("scale", torch.ones(extra))

    def forward(self, new, old, extra):
        a, b = nn.functional.normalize(new, dim=-1), nn.functional.normalize(old, dim=-1)
        alike = (a * b).sum(-1, keepdim=True)
        extra = torch.nan_to_num((extra - self.mean) / self.scale)      # a missing feature counts as average
        return self.out(torch.cat((self.close(a * b) * 20, self.apart((a - b).abs()) * 5, alike, extra), -1))[:, 0]


class Heads(nn.Module):
    def __init__(self):
        super().__init__()
        self.activity = nn.Sequential(nn.LayerNorm(SIZE), nn.Dropout(0.1), nn.Linear(SIZE, len(NAMES)))
        self.sensitive = nn.Sequential(nn.LayerNorm(SIZE), nn.Dropout(0.1), nn.Linear(SIZE, 1))
        self.same_task, self.reuse = Pair(TASK_FEATURES), Pair(REUSE_FEATURES)
