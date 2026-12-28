"""`uv run index-gate run` does everything; `uv run index-gate shadow` scores what skymac logged in shadow mode."""

import argparse
import json
import os
import time
from datetime import date, timedelta
from pathlib import Path

os.environ.setdefault("OMP_NUM_THREADS", "2")

import numpy as np  # noqa: E402

from . import evaluate, fixture, simulate, train  # noqa: E402
from .data import GROUPER_EXCLUDED, Frames  # noqa: E402
from .events import MIN_DAYS  # noqa: E402
from .extract import extract  # noqa: E402
from .features import SCREEN_FEATURES  # noqa: E402
from .model import Model  # noqa: E402
from .paths import DEFAULT_DB, data_dir  # noqa: E402

LABEL_AT = 0.25                 # similarity from which two descriptions count as "essentially the same" (README)
TEST_DAYS, VALIDATION_DAYS = 14, 48
WARMUP = 3000                   # frames described before a replay starts
# How much more often than the cloud model contradicts itself on an unchanged screen a reuse may be wrong.
POINTS = {"careful": 0.00, "balanced": 0.05, "bold": 0.10}

MODEL_GRID = [round(v, 3) for v in np.arange(0.40, 0.86, 0.05)]
JACCARD_GRID = [round(v, 3) for v in np.arange(0.35, 1.01, 0.05)]
TITLE_GRID = [-float(np.log1p(s)) for s in (7200, 1800, 600, 300, 120, 60, 30, 15, 8, 4, 2)]


def split(data: Frames):
    last = date.fromordinal(int(data.day.max()))
    test_days, validation_days = TEST_DAYS, VALIDATION_DAYS
    if data.events.usable:
        # Half of the days with input events must be left for training, or the model could not learn from them.
        covered = (last - date.fromtimestamp(data.events.time[0] / 1000)).days + 1
        if covered >= MIN_DAYS:
            test_days, validation_days = min(TEST_DAYS, covered // 4), min(VALIDATION_DAYS, covered // 4)
    test_from = last - timedelta(test_days - 1)
    validation_from = test_from - timedelta(validation_days)
    first = date.fromordinal(int(data.day.min()))
    day = timedelta(1)
    return {
        "train": (first, validation_from - day),
        "validation": (validation_from, test_from - day),
        "test": (test_from, last),
    }


def without_events(x):
    return np.where(np.arange(x.shape[1]) < len(SCREEN_FEATURES), x, np.nan)


def curve(data, rows, warmup, score, grid):
    """(threshold, avoided, wrong) on a replay, for each threshold."""
    out = []
    for threshold in grid:
        table = evaluate.day_table(data, simulate.replay(data, rows, score, threshold, warmup=warmup), LABEL_AT)
        avoided, wrong = table.rates()
        out.append((threshold, float(avoided), float(wrong)))
    return out


def threshold_at(points, column, target):
    """Threshold where the (rising as the threshold falls) curve crosses `target`; linear between grid points."""
    points = sorted(points, key=lambda p: p[column])
    values = [p[column] for p in points]
    return float(np.interp(target, values, [p[0] for p in points]))


def run(args):
    started = time.time()
    out = data_dir() if args.out is None else Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    cache = out / "frames.npz"
    if not (args.keep_cache and cache.exists()):
        extract(Path(args.db), cache)
    data = Frames(cache)
    spans = split(data)
    rows = {k: data.between(*v) for k, v in spans.items()}
    data.fit_idf(rows["train"])
    print({k: (str(v[0]), str(v[1]), len(rows[k])) for k, v in spans.items()}, flush=True)

    warm = {"validation": rows["train"][-WARMUP:], "test": np.concatenate([rows["train"], rows["validation"]])[-WARMUP:]}
    x, y, _, _ = train.gather_pairs(data, rows["train"], LABEL_AT)
    vx, vy, _, _ = train.gather_pairs(data, rows["validation"], LABEL_AT, warmup=warm["validation"])
    # The recorder cannot compute the event features yet and refuses a model that needs them, so this one never uses them.
    spec = train.calibrate(train.fit(without_events(x), y), without_events(vx), vy)
    model, trees = Model(spec), train.Trees(without_events(x), y)
    events_known = [bool(np.isfinite(part[:, len(SCREEN_FEATURES):]).any()) for part in (x, vx)]
    if args.with_events and not all(events_known):
        raise SystemExit("There are not enough input events in the training and validation periods yet.")
    print(f"trained on {len(x)} pairs ({y.mean():.3f} alike), {time.time() - started:.0f} s", flush=True)

    report = {
        "split": {k: [str(v[0]), str(v[1]), len(rows[k])] for k, v in spans.items()},
        "dropped": data.dropped, "label_at": LABEL_AT,
        "pairs": {"train": [len(x), float(y.mean())], "validation": [len(vx), float(vy.mean())]},
        "auc_validation": train.auc_table(model, trees, vx, vy),
    }

    # Noise of the cloud model itself, and how the label threshold separates same from different screens.
    noise = {}
    for name in ("validation", "test"):
        same = evaluate.screen_pairs(data, rows[name], True)
        different = evaluate.screen_pairs(data, rows[name], False, step=3)
        alone = evaluate.screen_pairs(data, rows[name], True, app=data.apps.index(GROUPER_EXCLUDED)) if GROUPER_EXCLUDED in data.apps else []
        s, d = (np.array([data.similarity(i, j) for i, j in p]) for p in (same, different))
        noise[name] = {
            "same": len(s), "different": len(d),
            "by_threshold": {t: [float((s < t).mean()), float((d >= t).mean())] for t in (0.15, 0.2, 0.25, 0.3, 0.35)},
            "same_in_claude_desktop": [float(np.mean([data.similarity(i, j) < LABEL_AT for i, j in alone])), len(alone)] if len(alone) else None,
            "search_same": evaluate.search_hits(data, same), "search_different": evaluate.search_hits(data, different),
        }
    report["noise"] = noise
    floor = noise["validation"]["by_threshold"][LABEL_AT][0]

    # Operating points: chosen on validation only. Baselines get the threshold that avoids as much as the model does.
    replay_on = lambda name, score, grid: curve(data, rows[name], warm[name], score, grid)  # noqa: E731
    validation = {
        "model": replay_on("validation", model.score, MODEL_GRID),
        "trees": replay_on("validation", trees.score, MODEL_GRID),
        "jaccard": replay_on("validation", simulate.score_jaccard, JACCARD_GRID),
        "same title": replay_on("validation", simulate.score_same_title, TITLE_GRID),
    }
    report["validation_curves"] = validation
    print(f"validation curves done, {time.time() - started:.0f} s", flush=True)

    scores = {"model": model.score, "trees": trees.score, "jaccard": simulate.score_jaccard,
              "same title": simulate.score_same_title}
    points, results = {}, {}
    for point, slack in POINTS.items():
        chosen = {"model": threshold_at(validation["model"], 2, floor + slack)}
        avoided = np.interp(chosen["model"], *zip(*[(p[0], p[1]) for p in validation["model"]]))
        for name in ("trees", "jaccard", "same title"):
            chosen[name] = threshold_at(validation[name], 1, avoided)
        points[point] = {"validation_avoided": float(avoided), "thresholds": chosen}

    grouper = simulate.replay(data, rows["test"], simulate.score_never, 0.0, warmup=warm["test"])
    tables = {"grouper": evaluate.day_table(data, grouper, LABEL_AT)}
    report["grouper"] = evaluate.bootstrap(tables)["grouper"]
    app = data.app[rows["test"]]
    common = [a for a, _ in sorted(zip(*np.unique(app, return_counts=True)), key=lambda p: -p[1])][:12]
    jaccard_curve = [evaluate.day_table(data, simulate.replay(data, rows["test"], simulate.score_jaccard, t, warmup=warm["test"]), LABEL_AT)
                     for t in JACCARD_GRID]
    report["test_curve_jaccard"] = [[t, *map(float, c.rates())] for t, c in zip(JACCARD_GRID, jaccard_curve)]
    for point, chosen in points.items():
        outcomes = {name: simulate.replay(data, rows["test"], scores[name], t, warmup=warm["test"])
                    for name, t in chosen["thresholds"].items()}
        tables = {name: evaluate.day_table(data, o, LABEL_AT) for name, o in outcomes.items()}
        results[point] = {"rates": evaluate.bootstrap(tables, reference="jaccard"), "search": {}, "apps": {}, "strict": {},
                          "at_equal_savings": {n: evaluate.matched(tables[n], jaccard_curve) for n in ("model", "trees")}}
        for name, o in outcomes.items():
            at, _, cross = evaluate.reuse_similarity(data, o)
            pairs = list(zip(o.frames[at[cross]], o.source[at[cross]]))
            results[point]["search"][name] = evaluate.search_hits(data, pairs)
            results[point]["strict"][name] = {
                t: float(evaluate.day_table(data, o, t).rates()[1]) for t in (0.2, 0.3, 0.35)}
        for a in common:
            keep = lambda f, a=a: data.app[f] == a  # noqa: E731
            results[point]["apps"][data.apps[a]] = {
                name: [float(v) for v in evaluate.day_table(data, outcomes[name], LABEL_AT, keep).rates()]
                + [int(evaluate.day_table(data, outcomes[name], LABEL_AT, keep).judged.sum())]
                for name in ("model", "jaccard")
            } | {"frames": int((app == a).sum())}
        # The indexer asks for the newest pending screens first, so also replay in the order the cloud really answered.
        order = data.a["requested"][rows["test"]] * 100 + np.arange(len(rows["test"])) % 100
        real = simulate.replay(data, rows["test"], model.score, chosen["thresholds"]["model"], warmup=warm["test"], order=order)
        results[point]["model_in_request_order"] = [float(v) for v in evaluate.day_table(data, real, LABEL_AT).rates()]
        print(point, json.dumps(results[point]["at_equal_savings"]), f"{time.time() - started:.0f} s", flush=True)
    report["operating_points"], report["test"] = points, results
    report["text_heavy"] = evaluate.text_heavy(data, rows["test"])

    threshold = points[args.point]["thresholds"]["model"]
    if all(events_known):
        informed_spec = train.calibrate(train.fit(x, y), vx, vy)
        informed = Model(informed_spec)
        informed_at = threshold_at(replay_on("validation", informed.score, MODEL_GRID), 2, floor + POINTS[args.point])
        table = lambda score, t: evaluate.day_table(  # noqa: E731
            data, simulate.replay(data, rows["test"], score, t, warmup=warm["test"]), LABEL_AT)
        with_events = table(informed.score, informed_at)
        report["events_helped"] = {
            "rates": evaluate.bootstrap({"with events": with_events, "without": table(model.score, threshold)}, reference="without"),
            "at_equal_savings": evaluate.matched(with_events, [table(model.score, t) for t in MODEL_GRID]),
        }
        if args.with_events:
            spec, threshold = informed_spec, informed_at
    else:
        report["events_helped"] = f"not testable: {len(data.events.time)} events"

    spec |= {"pool": simulate.POOL, "span_ms": simulate.SPAN_MS, "min_tokens": simulate.MIN_TOKENS}
    spec["threshold"] = threshold
    spec["trained_through"] = str(spans["validation"][1])
    for name, content in (("report.json", report), ("model.json", spec)):
        temporary = out / (name + ".tmp")
        temporary.write_text(json.dumps(content, indent=1, default=float))
        temporary.chmod(0o600)
        temporary.replace(out / name)
    print(f"wrote {out / 'model.json'} and report.json, {time.time() - started:.0f} s")


def shadow(args):
    """Compare each logged decision with what the cloud model then really said. Prints counts only."""
    from .extract import apple_frames, connect
    from .text import ocr_tokens, stem, token_id

    data = Frames(data_dir() / "frames.npz")
    data.fit_idf(data.between(*split(data)["train"]))
    weight = {int(t): float(w) for t, w in zip(data._vocab, data.word_weight)}
    con = connect(Path(args.db))
    entries = [json.loads(r[0]) for r in con.execute(
        "SELECT metadata FROM daily_metrics WHERE metricType = 'semantic_index_gate' ORDER BY id")]
    logged = [d for e in entries if e["mode"] == "shadow" for d in e["decisions"]]

    apple = apple_frames(con)

    def terms(frame):
        if frame in apple:
            return None
        row = con.execute("SELECT c.c0 FROM semantic_doc_frame d JOIN semanticRanking_content c ON c.id = d.docid "
                          "JOIN frame f ON f.id = d.frameId WHERE d.frameId = ? AND f.semanticStatus = 2", (frame,)).fetchone()
        return {token_id(stem(w)) for w in ocr_tokens(row[0])} if row else None

    mass = lambda t: sum(weight.get(i, 8.0) for i in t)  # noqa: E731
    judged, wrong, reuse = 0, 0, 0
    would_be_copies = {d[0] for d in logged if d[3]}
    for frame, candidate, _, reused in logged:
        if not reused:
            continue
        reuse += 1
        if candidate in would_be_copies:
            continue  # with the gate on, this source would itself have been a copy and not on offer
        a, b = terms(frame), terms(candidate)
        if a and b:
            judged += 1
            wrong += mass(a & b) / (mass(a) * mass(b)) ** 0.5 < LABEL_AT
    print(f"{len(logged)} decisions, {reuse} would have been reused, {judged} judged, {wrong} wrong")


def main():
    os.nice(15)
    parser = argparse.ArgumentParser(prog="index-gate", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    r = commands.add_parser("run", help="extract, train, evaluate and export")
    r.add_argument("--db", default=DEFAULT_DB)
    r.add_argument("--out", help="output folder (default: the private skymac folder)")
    r.add_argument("--point", choices=POINTS, default="careful", help="operating point written into the model")
    r.add_argument("--keep-cache", action="store_true", help="reuse the last extraction")
    r.add_argument("--with-events", action="store_true",
                   help="export the model that uses input events (the recorder must be able to compute them first)")
    r.set_defaults(go=run)
    s = commands.add_parser("shadow", help="score the decisions skymac logged in shadow mode")
    s.add_argument("--db", default=DEFAULT_DB)
    s.set_defaults(go=shadow)
    f = commands.add_parser("fixture", help="write the synthetic data that keeps Python and Swift equal")
    f.add_argument("--json", type=Path, default=Path(__file__).parent.parent / "tests/fixtures/parity.json")
    f.add_argument("--swift", type=Path)
    f.set_defaults(go=lambda a: fixture.write(a.json, a.swift))
    args = parser.parse_args()
    args.go(args)

