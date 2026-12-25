"""Gather training pairs with a causal replay, fit a small model, calibrate it."""

import random

import numpy as np
from scipy.optimize import minimize
from scipy.special import expit
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import roc_auc_score

from .data import Frames
from .features import FEATURES
from .model import FORMAT, Model
from .simulate import replay, score_jaccard

# What must hold for any sensible model: more shared text can only help, more new text can only hurt.
RISING = {"jaccard", "new_covered", "old_covered", "rare_jaccard", "rare_new_covered",
          "described_visible", "described_visible_rare", "same_title", "same_url", "same_segment"}
FALLING = {"new_rare_mass", "new_words", "new_numbers", "log_seconds"}

# Availability of candidates during the training replay follows this simple policy, so that the model is trained on
# pools like the ones it will meet (not every frame described).
POOL_POLICY_JACCARD = 0.7


def gather_pairs(data: Frames, rows: np.ndarray, label_at: float, seed=0, warmup=None):
    """Features and labels for (new screen, candidate) pairs described in *different* requests.

    Frames of one request were described together ("remains unchanged from the previous frame"), which the gate never
    gets to see in practice, so such pairs would teach the wrong lesson.
    """
    rng = random.Random(seed)
    xs, similarity, news = [], [], []

    def collect(i, pool, x, scores):
        usable = [k for k, j in enumerate(pool) if data.request[j] != data.request[i]]
        if not usable:
            return
        ranked = sorted(usable, key=lambda k: -scores[k])
        picked = set(ranked[:2]) | {usable[-1]} | set(rng.sample(usable, min(2, len(usable))))
        for k in picked:
            xs.append(x[k])
            similarity.append(data.similarity(i, pool[k]))
            news.append(i)

    replay(data, rows, score_jaccard, POOL_POLICY_JACCARD, warmup=warmup, collect=collect)
    similarity = np.array(similarity)
    return np.array(xs), similarity >= label_at, similarity, np.array(news)


def fit(x: np.ndarray, y: np.ndarray, *, l2=1e-3) -> dict:
    """Logistic regression whose weights may not contradict RISING and FALLING (scikit-learn has no such option)."""
    present = ~np.isnan(x).all(axis=0)
    mean, scale = np.zeros(x.shape[1]), np.ones(x.shape[1])
    mean[present] = np.nanmean(x[:, present], axis=0)
    spread = np.nanstd(x[:, present], axis=0)
    scale[present] = np.where(spread > 0, spread, 1)
    z = np.nan_to_num((x - mean) / scale)
    sign = np.where(y, 1.0, -1.0)

    def loss(p):
        margin = sign * (z @ p[:-1] + p[-1])
        slope = -sign * expit(-margin) / len(z)
        return (np.logaddexp(0, -margin).mean() + l2 * (p[:-1] ** 2).sum(),
                np.append(z.T @ slope + 2 * l2 * p[:-1], slope.sum()))

    def bounds(name, used):
        return (0, 0) if not used else (0, None) if name in RISING else (None, 0) if name in FALLING else (None, None)

    limits = [bounds(f, u) for f, u in zip(FEATURES, present)] + [(None, None)]
    p = minimize(loss, np.zeros(len(limits)), jac=True, bounds=limits, method="L-BFGS-B").x
    return {"format": FORMAT, "features": FEATURES, "weight": p[:-1].tolist(), "mean": mean.tolist(),
            "scale": scale.tolist(), "bias": float(p[-1])}


def calibrate(spec: dict, x: np.ndarray, y: np.ndarray) -> dict:
    """Platt scaling on pairs from a later period than the training pairs, folded into the weights."""
    lr = LogisticRegression(C=1e6).fit(Model(spec).raw(x)[:, None], y)
    a, b = float(lr.coef_[0, 0]), float(lr.intercept_[0])
    return {**spec, "weight": [a * w for w in spec["weight"]], "bias": a * spec["bias"] + b}


class Trees:
    """Boosted trees on the same pairs, only to check that the simple model leaves little on the table."""

    def __init__(self, x: np.ndarray, y: np.ndarray):
        monotonic = [1 if f in RISING else -1 if f in FALLING else 0 for f in FEATURES]
        self.clf = HistGradientBoostingClassifier(
            max_iter=80, max_leaf_nodes=12, learning_rate=0.08, min_samples_leaf=200, l2_regularization=1.0,
            monotonic_cst=monotonic, early_stopping=False, random_state=0,
        ).fit(x, y)

    def score(self, x: np.ndarray) -> np.ndarray:
        return self.clf.predict_proba(x)[:, 1]


def auc_table(model: Model, trees: Trees, x: np.ndarray, y: np.ndarray) -> dict:
    return {
        "model": float(roc_auc_score(y, model.raw(x))),
        "trees": float(roc_auc_score(y, trees.score(x))),
        "jaccard": float(roc_auc_score(y, x[:, FEATURES.index("jaccard")])),
    }
