"""Causal replay: walk through frames in capture order and decide for each whether the cloud would have been asked.

A frame may only reuse a description that already exists at that moment, and only one that the cloud model wrote. A
reused description is never a candidate, so mistakes cannot spread from frame to frame.
"""

from bisect import bisect_left
from collections import defaultdict
from dataclasses import dataclass, field

import numpy as np

from .data import GROUPER_EXCLUDED, Frames
from .features import FEATURES, pair_features

POOL = 40                     # described screens of the same app, nearest in time
SPAN_MS = 24 * 3600 * 1000    # and not older than this
MIN_TOKENS = 8                # as in the grouper: with less text, equal text proves nothing


@dataclass
class Outcome:
    """What happened to every frame of the replay."""

    frames: np.ndarray
    source: np.ndarray                      # index of the description used; the frame itself when it was sent
    by_group: np.ndarray                    # avoided by the existing grouper
    score: np.ndarray                       # best score seen by the gate (NaN: no candidate)
    pairs: list = field(default_factory=list)

    @property
    def reused(self) -> np.ndarray:
        return self.source != self.frames


def group_runs(data: Frames, rows: np.ndarray, *, min_jaccard=0.9, max_gap=90_000, max_span=300_000,
               max_changed=12, max_size=40) -> list[list[int]]:
    """SemanticFrameGrouper.swift: runs of near-identical frames, compared with the first frame of the run."""
    excluded = data.apps.index(GROUPER_EXCLUDED) if GROUPER_EXCLUDED in data.apps else -1
    runs: list[list[int]] = []
    for i in rows.tolist():
        s = data.screen(i)
        if runs:
            run = runs[-1]
            first = data.screen(run[0])
            same_context = s.segment == first.segment or (
                data.app[i] == data.app[run[0]] and s.title == first.title and s.url == first.url)
            if (len(run) < max_size and data.app[i] != excluded and same_context
                    and s.created_ms - data.created[run[-1]] <= max_gap
                    and s.created_ms - first.created_ms <= max_span
                    and min(len(s.tokens), len(first.tokens)) >= MIN_TOKENS):
                both = len(np.intersect1d(s.tokens, first.tokens, assume_unique=True))
                total = len(s.tokens) + len(first.tokens)
                if both / (total - both) >= min_jaccard and total - 2 * both <= max_changed:
                    run.append(i)
                    continue
        runs.append([i])
    return runs


def replay(data: Frames, rows: np.ndarray, score, threshold: float, *, grouper=True, warmup: np.ndarray | None = None,
           order: np.ndarray | None = None, collect=None) -> Outcome:
    """`score(features) -> array`; the best candidate is reused when its score reaches `threshold`.

    `warmup` frames were described before the replay starts. `order` replaces capture order (robustness check).
    `collect(new, pool, features, scores)` sees every decision that could be a reuse (used to gather training pairs).
    Frames of `data.untrusted` apps are always sent (README, "What is never reused").
    """
    # Described frames per app, by capture time (frame positions are in capture order).
    recent: dict[int, list[int]] = defaultdict(list)
    for i in (warmup if warmup is not None else []):
        recent[int(data.app[i])].append(int(i))

    runs = group_runs(data, rows) if grouper else [[i] for i in rows.tolist()]
    if order is not None:
        rank = dict(zip(rows.tolist(), order.tolist()))
        runs.sort(key=lambda run: rank[run[len(run) // 2]])

    slot = {int(i): k for k, i in enumerate(rows)}
    source, by_group = rows.copy(), np.zeros(len(rows), bool)
    best_score = np.full(len(rows), np.nan)
    for run in runs:
        i = run[len(run) // 2]
        new = data.screen(i)
        described = recent[int(data.app[i])]
        at = bisect_left(described, i)
        near = sorted(described[max(0, at - POOL): at + POOL], key=lambda j: abs(new.created_ms - data.created[j]))
        pool = sorted(j for j in near[:POOL] if abs(new.created_ms - data.created[j]) <= SPAN_MS)
        used = i
        if pool and len(new.tokens) >= MIN_TOKENS:
            events = [data.events.between(int(data.created[j]), new.created_ms, int(data.app[i]), new.title)
                      for j in pool] if data.events.usable else None
            x = pair_features(new, [data.screen(j) for j in pool], events)
            s = score(x)
            k = int(np.argmax(s))
            best_score[slot[i]] = s[k]
            trusted = int(data.app[i]) not in data.untrusted
            if collect and trusted:
                collect(i, pool, x, s)
            if s[k] >= threshold and trusted:
                used = pool[k]
        if used == i:
            described.insert(at, i)
        for member in run:
            source[slot[member]] = used
            by_group[slot[member]] = member != i
    return Outcome(rows, source, by_group, best_score)


_F = {name: i for i, name in enumerate(FEATURES)}


def score_jaccard(x: np.ndarray) -> np.ndarray:
    return x[:, _F["jaccard"]]


def score_same_title(x: np.ndarray) -> np.ndarray:
    """"Same window title, recent": the newest screen with this title; the threshold is a time limit (as -log seconds)."""
    return np.where(x[:, _F["same_title"]] == 1, -x[:, _F["log_seconds"]], -np.inf)


def score_never(x: np.ndarray) -> np.ndarray:
    return np.full(len(x), -np.inf)
