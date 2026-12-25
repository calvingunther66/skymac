"""Honest numbers: replays on held-out days, day-level bootstrap, teacher noise and search impact."""

from dataclasses import dataclass

import numpy as np

from .data import Frames
from .simulate import POOL, SPAN_MS, Outcome


@dataclass
class DayTable:
    """Per-day sums for one policy, so that every rate can be resampled by day."""

    frames: np.ndarray
    avoided: np.ndarray
    judged: np.ndarray     # reuses whose two descriptions come from different requests
    wrong: np.ndarray

    def rates(self, days=slice(None)):
        n, a, j, w = (v[days].sum(axis=-1) for v in (self.frames, self.avoided, self.judged, self.wrong))
        return a / n, w / np.maximum(j, 1)


def reuse_similarity(data: Frames, out: Outcome):
    """(positions of reused frames, similarity to the description they got, described in different requests?)"""
    at = np.nonzero(out.reused)[0]
    f, s = out.frames[at], out.source[at]
    similarity = np.array([data.similarity(a, b) for a, b in zip(f, s)])
    return at, similarity, data.request[f] != data.request[s]


def day_table(data: Frames, out: Outcome, label_at: float, keep=None) -> DayTable:
    at, similarity, cross = reuse_similarity(data, out)
    day = data.day[out.frames]
    days = np.unique(day)
    mask = np.ones(len(out.frames), bool) if keep is None else keep(out.frames)
    use = mask[at]
    count = lambda d: (d[:, None] == days).sum(axis=0)  # noqa: E731
    return DayTable(
        count(day[mask]), count(day[at][use]), count(day[at][use & cross]),
        count(day[at][use & cross & (similarity < label_at)]),
    )


def bootstrap(tables: dict[str, DayTable], reference: str | None = None, rounds=2000, seed=0) -> dict:
    """95% intervals from resampling whole days; differences to `reference` use the same days on both sides."""
    n = len(next(iter(tables.values())).frames)
    picks = np.random.default_rng(seed).integers(0, n, (rounds, n))
    ci = lambda v: [float(q) for q in np.nanquantile(v, (0.025, 0.975))]  # noqa: E731
    draws = {k: t.rates(picks) for k, t in tables.items()}
    result = {}
    for k, t in tables.items():
        avoided, wrong = t.rates()
        result[k] = {
            "avoided": float(avoided), "avoided_ci": ci(draws[k][0]),
            "wrong": float(wrong), "wrong_ci": ci(draws[k][1]), "judged": int(t.judged.sum()),
        }
        if reference and k != reference:
            result[k]["avoided_minus_ref_ci"] = ci(draws[k][0] - draws[reference][0])
            result[k]["wrong_minus_ref_ci"] = ci(draws[k][1] - draws[reference][1])
    return result


def matched(table: DayTable, reference: list[DayTable], rounds=2000, seed=0) -> dict:
    """Wrong-rate difference to a baseline curve at exactly the share `table` avoids on the same days.

    Thresholds picked on the validation weeks do not avoid the same share on the test weeks, so comparing two single
    thresholds mixes two effects. Here the baseline is interpolated to equal savings, separately in every resample.
    """
    picks = np.random.default_rng(seed).integers(0, len(table.frames), (rounds, len(table.frames)))

    def difference(days):
        avoided, wrong = table.rates(days)
        curve_avoided, curve_wrong = zip(*(r.rates(days) for r in reference))
        order = np.argsort(curve_avoided)
        return wrong - np.interp(avoided, np.array(curve_avoided)[order], np.array(curve_wrong)[order])

    draws = [difference(p) for p in picks]
    return {"wrong_minus_ref": float(difference(slice(None))),
            "ci": [float(q) for q in np.quantile(draws, (0.025, 0.975))]}


def screen_pairs(data: Frames, rows: np.ndarray, same: bool, step=1, app: int | None = None) -> np.ndarray:
    """Pairs of frames of one app, described in different requests, whose screens are the same or clearly different.

    Same: token Jaccard >= 0.97 and equal title. Different: Jaccard < 0.4. The first shows how often the cloud model
    disagrees with itself, the second how often two unrelated descriptions look alike. Looks at `app` alone, or at
    every app the gate may touch.
    """
    recent: dict[int, list[int]] = {}
    pairs = []
    for n, i in enumerate(rows[data.app[rows] == app if app is not None else ~np.isin(data.app[rows], list(data.untrusted))].tolist()):
        past = recent.setdefault(int(data.app[i]), [])
        s = data.screen(i)
        if n % step == 0 and len(s.tokens) >= 20:
            for j in reversed(past[-POOL:]):
                o = data.screen(j)
                if data.request[i] == data.request[j] or s.created_ms - o.created_ms > SPAN_MS or len(o.tokens) < 20:
                    continue
                both = len(np.intersect1d(s.tokens, o.tokens, assume_unique=True))
                jaccard = both / (len(s.tokens) + len(o.tokens) - both)
                if (same and jaccard >= 0.97 and s.title == o.title) or (not same and jaccard < 0.4):
                    pairs.append((i, j))
                    break
        past.append(i)
    return np.array(pairs)


def search_hits(data: Frames, pairs, seed=0, queries=4, words=2, rare=2.0) -> dict:
    """Would a search still find the frame? Queries are random words of the frame's own cloud description.

    A query hits when all its words are in one text: the screen's OCR (always indexed), or the description it carries.
    """
    rng = np.random.default_rng(seed)
    total = ocr_hits = carried_hits = either = 0
    for i, j in pairs:
        terms = data.terms(i)
        terms = terms[data.word_weight[terms] >= rare]
        if len(terms) < words:
            continue
        on_screen = np.isin(data.term_ids(terms), data.ragged("stems", i))
        carried = np.isin(terms, data.terms(j))
        for _ in range(queries):
            q = rng.choice(len(terms), words, replace=False)
            a, b = on_screen[q].all(), carried[q].all()
            total += 1
            ocr_hits += a
            carried_hits += b
            either += a or b
    total = max(total, 1)
    return {"queries": total, "ocr_only": ocr_hits / total, "carried_only": carried_hits / total, "either": either / total}


def text_heavy(data: Frames, rows: np.ndarray, edges=(0, 8, 25, 50, 100, 200, 400, 10**9)) -> list[dict]:
    """How much of the cloud description could OCR alone have answered, by amount of text on screen?"""
    sizes = np.array([len(data.screen(i).tokens) for i in rows])
    table = []
    for low, high in zip(edges, edges[1:]):
        part = rows[(sizes >= low) & (sizes < high)]
        if len(part):
            hits = search_hits(data, [(i, i) for i in part])
            table.append({"tokens": [low, high], "frames": len(part), "ocr_answers": hits["ocr_only"]})
    return table


