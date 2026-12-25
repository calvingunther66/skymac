"""The labelled screens and pairs, ready for training."""

import json
import math

import numpy as np

from .heads import REUSE_FEATURES
from .paths import private


def read(name):
    path = private(name)
    return [json.loads(line) for line in path.open()] if path.exists() else []


class Data:
    def __init__(self, words):
        """`words` turns text into token ids."""
        labels = {row["frame"]: row for row in read("labels.jsonl")}
        self.text = {row["frame"]: row["text"] for row in read("texts.jsonl")}
        self.screens = []
        for s in read("screens.jsonl"):
            self.text[s["frame"]] = s["text"]
            if s["before"]:
                self.text.setdefault(s["before"], s["before_text"])
            if s["frame"] in labels:
                self.screens.append({k: s[k] for k in ("frame", "part", "app", "before", "gap", "same_app", "weight", "check")} | labels[s["frame"]])
        self.pairs = read("pairs.jsonl")
        self.ids = {}
        self.words = words

    def tokens(self, frame):
        if frame not in self.ids:
            self.ids[frame] = self.words.ids(self.text[frame])
        return self.ids[frame]

    def part(self, name):
        return [s for s in self.screens if s["part"] == name], [p for p in self.pairs if p["part"] == name]


def task_features(s):
    return [math.log1p(s["gap"]), float(s["same_app"])]


def reuse_features(p):
    return [math.nan if v is None else v for v in p["features"][:REUSE_FEATURES]]


def spread(rows):
    """Mean and standard deviation of each column, ignoring gaps."""
    x = np.array(rows, dtype=float)
    known = ~np.isnan(x).all(0)
    mean, scale = np.zeros(x.shape[1]), np.ones(x.shape[1])
    mean[known], scale[known] = np.nanmean(x[:, known], 0), np.nanstd(x[:, known], 0)
    return mean, np.where(scale > 1e-6, scale, 1)
