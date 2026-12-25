"""Chooses varied screens for the teacher, and pairs of screens for the reuse question."""

import json
import random
from collections import defaultdict
from datetime import date, datetime, timedelta

import numpy as np
from index_gate import simulate, train
from index_gate.cli import LABEL_AT, split
from index_gate.data import Frames
from index_gate.extract import DenyList, connect
from index_gate.paths import DATA_DIR as GATE_DIR
from index_gate.paths import DEFAULT_DB
from index_gate.text import ocr_tokens

from .paths import private, seal
from .render import Line, screen_text, student_text

COUNTS = {"train": 5200, "validation": 1300, "test": 1500}
CHECKED = 600              # of the test screens, for the owner to label by hand
PAIRS = {"train": 16000, "validation": 3000, "test": 6000}
ALIKE = 0.7                # a screen this close to one already chosen from the same app adds little


class Reader:
    """Reads screens for training. Anything on the deny-list, hidden, redacted or encrypted does not exist here."""

    def __init__(self, db=DEFAULT_DB):
        self.con = connect(db)
        self.deny = DenyList()
        self.hidden = {r[0] for r in self.con.execute(
            "SELECT st.segmentId FROM segment_tag st JOIN tag t ON t.id = st.tagId WHERE t.name = 'hidden'")}
        self.segments = {r[0]: r[1:] for r in self.con.execute("SELECT id, bundleID, windowName, browserUrl FROM segment")}

    def frames(self):
        """(frame, created, segment) of every readable frame, oldest first."""
        rows = self.con.execute(
            "SELECT id, createdAt, segmentId FROM frame WHERE redactionReason IS NULL ORDER BY createdAt, id").fetchall()
        fine = {s for s, v in self.segments.items() if s not in self.hidden and not self.deny.blocks(*v)}
        return [(f, c, s, s in fine) for f, c, s in rows]

    def lines(self, frame: int):
        """(window title, lines), or None when this screen may not be read."""
        doc = self.con.execute(
            "SELECT sc.c0, sc.c2 FROM doc_segment ds JOIN searchRanking_content sc ON sc.id = ds.docid "
            "WHERE ds.frameId = ? LIMIT 1", (frame,)).fetchone()
        if not doc or not doc[0] or any((t or "").startswith("rtx1.") for t in doc) or self.deny.blocks(None, doc[1], None):
            return None
        text = doc[0]
        nodes = self.con.execute(
            "SELECT textOffset, textLength, topY, height, encryptedText FROM node WHERE frameId = ? ORDER BY nodeOrder", (frame,)).fetchall()
        # Encrypted text was redacted by the recorder. The rest of the line is left out too.
        return doc[1], [Line(text[o:o + n], y, h) for o, n, y, h, secret in nodes if secret is None and o + n <= len(text)]

    def screen(self, frame: int, segment: int):
        found = self.lines(frame)
        if found is None:
            return None
        bundle, title, url = self.segments[segment]
        return bundle, title or found[0], url, found[1]


def spans():
    """The same stretches of time as the small gate, with one day left out between them."""
    s = split(Frames(GATE_DIR / "frames.npz"))
    day = timedelta(1)
    return {
        "train": s["train"],
        "validation": (s["validation"][0] + day, s["validation"][1]),
        "test": (s["test"][0] + day, date.max),
    }


def part_of(ms, bounds):
    d = datetime.fromtimestamp(ms / 1000).date()
    return next((k for k, (a, b) in bounds.items() if a <= d <= b), None)


def choose_screens(reader: Reader, seed=0):
    rng = random.Random(seed)
    bounds = spans()
    rows = reader.frames()
    groups = {k: defaultdict(list) for k in COUNTS}
    for i, (frame, created, segment, fine) in enumerate(rows):
        part = part_of(created, bounds) if fine else None
        if part:
            groups[part][reader.segments[segment][0] or "?"].append(i)
    out = []
    for part, by_app in groups.items():
        size = {a: len(v) ** 0.5 for a, v in by_app.items()}
        total = sum(size.values())
        picked_all = []
        for bundle, members in sorted(by_app.items()):
            quota = max(3, round(COUNTS[part] * size[bundle] / total))
            # Half of them are the first screen after a change of window or page, where a task is likely to change too.
            starts = [i for i in members if i and rows[i - 1][2] != rows[i][2]]
            rng.shuffle(starts)
            others = members[:]
            rng.shuffle(others)
            order = [i for pair in zip(starts, others) for i in pair] + others[len(starts):] + starts[len(others):]
            kept, tokens, tries = [], [], 0
            for i in dict.fromkeys(order):
                if len(kept) >= quota or tries > quota * 8:
                    break
                tries += 1
                frame, created, segment, _ = rows[i]
                screen = reader.screen(frame, segment)
                if screen is None or len(screen[3]) < 3:
                    continue
                words = ocr_tokens(*(line.text for line in screen[3]))
                if any(len(words & t) >= ALIKE * len(words | t) for t in tokens[-60:]):
                    continue
                tokens.append(words)
                before = None
                if i and rows[i - 1][3] and created - rows[i - 1][1] < 3600_000:
                    before = reader.screen(rows[i - 1][0], rows[i - 1][2])
                kept.append({
                    "frame": frame, "created": created, "part": part, "app": bundle,
                    "text": student_text(*screen), "long": screen_text(*screen, 1600),
                    "before": rows[i - 1][0] if before else None,
                    "before_text": student_text(*before) if before else None,
                    "before_long": screen_text(*before, 500) if before else None,
                    "gap": (created - rows[i - 1][1]) / 1000 if before else None,
                    "same_app": bool(before) and rows[i - 1][2] in reader.segments
                    and reader.segments[rows[i - 1][2]][0] == bundle,
                })
            for item in kept:
                item["weight"] = len(members) / len(kept)
            picked_all += kept
        rng.shuffle(picked_all)
        for n, item in enumerate(picked_all):
            item["check"] = part == "test" and n < CHECKED
        out += picked_all
    return out


def choose_pairs(reader: Reader, seed=0):
    """Pairs (new screen, described screen) with the small gate's features, labelled by the cloud's own descriptions."""
    data = Frames(GATE_DIR / "frames.npz")
    bounds = spans()
    rows = {k: data.between(a, b) for k, (a, b) in bounds.items()}
    data.fit_idf(rows["train"])
    rng = np.random.default_rng(seed)
    warm = {"train": None, "validation": rows["train"][-3000:], "test": rows["validation"][-3000:]}
    pairs = []
    for part in PAIRS:
        found = []

        def collect(i, pool, x, scores, found=found):
            usable = [k for k, j in enumerate(pool) if data.request[j] != data.request[i]]
            if usable:
                best = max(usable, key=lambda k: scores[k])
                other = usable[int(rng.integers(len(usable)))]
                for k in {best, other}:
                    found.append((i, pool[k], x[k], k == best))

        simulate.replay(data, rows[part], simulate.score_jaccard, train.POOL_POLICY_JACCARD, warmup=warm[part], collect=collect)
        keep = rng.permutation(len(found))[:PAIRS[part]]
        for i, j, x, best in (found[k] for k in sorted(keep)):
            pairs.append({
                "part": part, "new": int(data.a["frame"][i]), "old": int(data.a["frame"][j]), "best": bool(best),
                "new_segment": int(data.a["segment"][i]), "old_segment": int(data.a["segment"][j]),
                "day": int(data.day[i]), "similarity": data.similarity(i, j),
                "features": [None if np.isnan(v) else float(v) for v in x],
            })
    texts = {}
    for p in pairs:
        for side in ("new", "old"):
            if p[side] not in texts:
                screen = reader.screen(p[side], p[f"{side}_segment"])
                texts[p[side]] = student_text(*screen) if screen else None
    kept = [p for p in pairs if texts[p["new"]] and texts[p["old"]]]
    for p in kept:
        p["reuse"] = p["similarity"] >= LABEL_AT
        p.pop("new_segment"), p.pop("old_segment")
    return kept, texts


def run():
    reader = Reader()
    screens = choose_screens(reader)
    path = private("screens.jsonl")
    path.write_text("".join(json.dumps(s) + "\n" for s in screens))
    seal(path)
    for part in COUNTS:
        mine = [s for s in screens if s["part"] == part]
        print(part, len(mine), "screens,", len({s["app"] for s in mine}), "apps,",
              sum(s["before"] is not None for s in mine), "with a screen before,",
              sum(s["check"] for s in mine), "to check")
    pairs, texts = choose_pairs(reader)
    seal_json("pairs.jsonl", pairs)
    seal_json("texts.jsonl", [{"frame": f, "text": t} for f, t in texts.items() if t])
    for part in PAIRS:
        mine = [p for p in pairs if p["part"] == part]
        print(part, len(mine), "pairs,", f"{np.mean([p['reuse'] for p in mine]):.3f} reusable")


def seal_json(name, rows):
    path = private(name)
    path.write_text("".join(json.dumps(r) + "\n" for r in rows))
    seal(path)
