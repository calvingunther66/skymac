"""Is the trained model worth having? Compares it with simpler ones on weeks that nothing was trained on."""

import json

import numpy as np
import torch
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import average_precision_score, f1_score, roc_auc_score

from .data import reuse_features, task_features
from .paths import private
from .questions import NAMES


def answers(heads, vector, screens, pairs):
    """Every answer of the model, as probabilities."""
    heads = heads.cpu().float().eval()
    extra = lambda rows, f: torch.tensor([f(r) for r in rows], dtype=torch.float32)  # noqa: E731
    stack = lambda frames: torch.stack([vector[f] for f in frames])  # noqa: E731
    known = [s for s in screens if s["before"] and s["same_task"] is not None]
    with torch.no_grad():
        now = stack([s["frame"] for s in screens])
        out = {"activity": heads.activity(now).softmax(-1).numpy(), "sensitive": heads.sensitive(now)[:, 0].sigmoid().numpy()}
        out["same_task"] = heads.same_task(stack([s["frame"] for s in known]), stack([s["before"] for s in known]), extra(known, task_features)).sigmoid().numpy()
        out["reuse"] = heads.reuse(stack([p["new"] for p in pairs]), stack([p["old"] for p in pairs]), extra(pairs, reuse_features)).sigmoid().numpy()
    return out


def counted_words(data):
    """The cheap rival: word counts and a linear model, no neural network."""
    train, _ = data.part("train")
    test, _ = data.part("test")
    vectoriser = TfidfVectorizer(sublinear_tf=True, min_df=3, max_features=60000, ngram_range=(1, 2))
    x = vectoriser.fit_transform([data.text[s["frame"]] for s in train])
    y = vectoriser.transform([data.text[s["frame"]] for s in test])
    model = LogisticRegression(C=10, max_iter=400, class_weight="balanced").fit(x, [int(np.argmax(s["activity"])) for s in train])
    activity = np.zeros((len(test), len(NAMES)))
    activity[:, model.classes_] = model.predict_proba(y)
    private_ = [s["sensitive"] >= 0.5 for s in train]
    sensitive = LogisticRegression(C=10, max_iter=400, class_weight="balanced").fit(x, private_).predict_proba(y)[:, 1] if any(private_) else np.zeros(len(test))
    return {"activity": activity, "sensitive": sensitive}


def small_gate(pairs):
    """The gate from ml/index-gate, which looks at counts only."""
    path = private("gate.json")
    if not path.exists():
        return None
    g = json.loads(path.read_text())
    x = np.array([[np.nan if v is None else v for v in p["features"]] for p in pairs], dtype=float)
    return np.nan_to_num((x - np.array(g["mean"])) / np.array(g["scale"])) @ np.array(g["weight"]) + g["bias"]


def _auc(y, p):
    return float(roc_auc_score(y, p)) if 0 < np.sum(y) < len(y) else None


def screens_report(truth_activity, truth_sensitive, truth_same, known, out):
    truth = np.array(truth_activity)
    said = out["activity"].argmax(1)
    common = [c for c in range(len(NAMES)) if (truth == c).sum() >= 10]
    report = {
        "activity_macro_f1": float(f1_score(truth, said, labels=common, average="macro", zero_division=0)),
        "activity_right": float((truth == said).mean()),
        "activity_by_class": {NAMES[c]: [round(float(f1_score(truth == c, said == c, zero_division=0)), 3), int((truth == c).sum())] for c in common},
    }
    y = np.array(truth_sensitive, dtype=bool)
    report["sensitive_auc"], report["sensitive_share"] = _auc(y, out["sensitive"]), float(y.mean())
    report["sensitive_precision"] = float(average_precision_score(y, out["sensitive"])) if y.any() else None
    if "same_task" in out and len(known):
        report["same_task_auc"] = _auc(np.array(truth_same, dtype=bool), out["same_task"][known])
    return report


def against_teacher(screens, out):
    known = [s for s in screens if s["before"] and s["same_task"] is not None]
    return screens_report([int(np.argmax(s["activity"])) for s in screens], [s["sensitive"] >= 0.5 for s in screens],
                          [s["same_task"] >= 0.5 for s in known], np.arange(len(known)), out)


def against_person(screens, out, clear_only=False):
    """The same, on the screens that independent judges labelled (see judge.py). None until there are some."""
    path = private("checked.jsonl")
    if not path.exists():
        return None
    checked = {row["frame"]: row for row in map(json.loads, path.open())}
    if clear_only:                        # only questions on which every judge said the same
        checked = {f: {k: v if k in ("frame", *row["clear"]) else None for k, v in row.items() if k != "clear"} for f, row in checked.items()}
    rows = [n for n, s in enumerate(screens) if s["frame"] in checked]
    if len(rows) < 50:
        return None
    order = {s["frame"]: n for n, s in enumerate(s for s in screens if s["before"] and s["same_task"] is not None)}
    mine = [(n, checked[screens[n]["frame"]]) for n in rows]
    pairs = [(order[c["frame"]], c["same_task"]) for _, c in mine if c["frame"] in order and c.get("same_task") is not None]
    # A question without a label (the judge was not sure) is left out, for that question only.
    acts, secrets = ([(n, c[k]) for n, c in mine if c.get(k) is not None] for k in ("activity", "sensitive"))
    some = {"activity": out["activity"][[n for n, _ in acts]], "sensitive": out["sensitive"][[n for n, _ in secrets]]}
    some |= {"same_task": out["same_task"]} if "same_task" in out else {}
    return screens_report([NAMES.index(a) for _, a in acts], [s for _, s in secrets],
                          [t for _, t in pairs], np.array([n for n, _ in pairs], dtype=int), some)


def save(out, screens, path):
    """Every answer on the test screens, so that they can be judged again on the Mac without the model."""
    np.savez_compressed(path, frames=[s["frame"] for s in screens], **{f"{name}|{k}": v for name, a in out.items() for k, v in a.items()})


def judge_saved(path, clear_only=False) -> dict:
    """The saved answers against the labels of the independent judges, with the teacher itself as one more contestant."""
    with np.load(path) as z:
        frames, out = z["frames"].tolist(), {}
        for key in z.files:
            if "|" in key:
                name, k = key.split("|")
                out.setdefault(name, {})[k] = z[key]
    labels = {r["frame"]: r for r in map(json.loads, private("labels.jsonl").open())}
    screens = [{"before": s["before"], **labels[s["frame"]]} for s in map(json.loads, private("screens.jsonl").open()) if s["frame"] in labels]
    by_frame = {s["frame"]: s for s in screens}
    screens = [by_frame[f] for f in frames]
    out["teacher"] = {"activity": np.array([s["activity"] for s in screens]), "sensitive": np.array([s["sensitive"] for s in screens]),
                      "same_task": np.array([s["same_task"] for s in screens if s["before"] and s["same_task"] is not None])}
    return {k: against_person(screens, v, clear_only) for k, v in out.items()}


def reuse_report(pairs, scores: dict, reference="small gate", rounds=1000):
    """Of the screens that would be spared the cloud, how many would get a wrong description? Compared at equal savings."""
    best = np.array([p["best"] for p in pairs])
    wrong = ~np.array([p["reuse"] for p in pairs])[best]
    day = np.array([p["day"] for p in pairs])[best]
    scores = {k: np.asarray(v)[best] for k, v in scores.items() if v is not None}
    days = np.unique(day)
    rng = np.random.default_rng(0)
    draws = [np.concatenate([np.nonzero(day == d)[0] for d in rng.choice(days, len(days))]) for _ in range(rounds)]

    def rate(score, share, rows):
        chosen = rows[np.argsort(-score[rows], kind="stable")[: max(1, int(share * len(rows)))]]
        return float(wrong[chosen].mean())

    everything = np.arange(len(wrong))
    report = {"pairs": len(wrong), "auc": {k: _auc(~wrong, v) for k, v in scores.items()}, "wrong_when_sparing": {}}
    for share in (0.2, 0.3, 0.4, 0.5):
        row = {k: rate(v, share, everything) for k, v in scores.items()}
        for k, v in scores.items():
            if reference in scores and k != reference:
                gaps = [rate(v, share, d) - rate(scores[reference], share, d) for d in draws]
                row[f"{k} minus {reference}, 95%"] = [round(float(q), 4) for q in np.quantile(gaps, (0.025, 0.975))]
        report["wrong_when_sparing"][share] = row
    return report


def verdict(report) -> list[str]:
    """The rule was set before training: at least 3 points of macro F1 better than the best simpler model."""
    lines = []
    for judge in ("person", "teacher"):
        table = report.get(judge)
        if not table or not table.get("trained"):
            continue
        score = table["trained"]["activity_macro_f1"]
        name, rival = max(((k, v["activity_macro_f1"]) for k, v in table.items() if k != "trained"), key=lambda p: p[1])
        lines.append(f"Judged by the {judge}: activity macro F1 {score:.3f}, best simpler model ({name}) {rival:.3f}: "
                     + ("worth keeping." if score >= rival + 0.03 else "NOT 3 points better, so use the simpler one."))
    if not report.get("person"):
        lines.append("Not judged by a person yet. The teacher can be wrong, and then all of these numbers are too.")
    return lines
