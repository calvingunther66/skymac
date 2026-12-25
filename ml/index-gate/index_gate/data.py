"""The cache written by `extract`, as screens and as description similarities."""

import json
import math
from datetime import date, datetime
from pathlib import Path

import numpy as np

from .events import EventLog
from .features import BACK_REFERENCES, Screen
from .text import token_id

GROUPER_EXCLUDED = "com.anthropic.claudefordesktop"
# Never reused: an app whose text does not follow its screen, and frames whose app the recorder could not name.
UNTRUSTED = (GROUPER_EXCLUDED, "unknown", "?")


class Frames:
    def __init__(self, cache: Path):
        with np.load(cache) as z:
            self.a = {k: z[k] for k in z.files}
        meta = json.loads(cache.with_name("apps.json").read_text())
        self.apps = meta["apps"]
        self.dropped = meta["dropped"]
        self.events = EventLog(meta["events"])
        self.untrusted = {code for code, name in enumerate(self.apps) if name in UNTRUSTED}
        self.n = len(self.a["frame"])
        self.created = self.a["created"]
        self.app = self.a["app"]
        self.request = self.a["request"]
        self.day = np.array([datetime.fromtimestamp(ms / 1000).date().toordinal() for ms in self.created])
        self._screens: dict[int, Screen] = {}
        self._back = np.array(sorted(token_id(w) for w in BACK_REFERENCES), dtype=np.uint32)

    def ragged(self, name: str, i: int) -> np.ndarray:
        off = self.a[f"{name}_off"]
        return self.a[f"{name}_flat"][off[i]: off[i + 1]]

    def screen(self, i: int) -> Screen:
        s = self._screens.get(i)
        if s is None:
            tokens, desc = self.ragged("ocr", i), self.ragged("desc", i)
            s = Screen(
                int(self.created[i]), int(self.a["segment"][i]), int(self.a["title"][i]), int(self.a["url"][i]),
                tokens, np.intersect1d(tokens, desc, assume_unique=True), len(desc),
                len(np.intersect1d(desc, self._back, assume_unique=True)),
            )
            self._screens[i] = s
        return s

    def between(self, first: date, last: date) -> np.ndarray:
        """Indices of the frames captured on these days, both included, oldest first."""
        return np.nonzero((self.day >= first.toordinal()) & (self.day <= last.toordinal()))[0]

    def fit_idf(self, rows: np.ndarray) -> None:
        """Word weights for the label, from the descriptions of the training period only."""
        vocab, position = np.unique(self.a["terms_flat"], return_inverse=True)
        off = self.a["terms_off"]
        counts = np.zeros(len(vocab), dtype=np.int64)
        for i in rows:
            counts[position[off[i]: off[i + 1]]] += 1
        self.word_weight = np.log((len(rows) + 1) / (counts + 1)).astype(np.float32)
        self._term = position.astype(np.int32)
        self._vocab = vocab
        self._mass = np.add.reduceat(np.append(self.word_weight[position], 0), off[:-1]) * (np.diff(off) > 0)

    def terms(self, i: int) -> np.ndarray:
        """The words of a description, as positions in `word_weight`."""
        off = self.a["terms_off"]
        return self._term[off[i]: off[i + 1]]

    def term_ids(self, terms: np.ndarray) -> np.ndarray:
        return self._vocab[terms]

    def similarity(self, i: int, j: int) -> float:
        """Cosine-like overlap of two descriptions, weighted towards words that descriptions rarely use."""
        norm = math.sqrt(self._mass[i] * self._mass[j])
        if not norm:
            return 0.0
        shared = np.intersect1d(self.terms(i), self.terms(j), assume_unique=True)
        return float(self.word_weight[shared].sum() / norm)
