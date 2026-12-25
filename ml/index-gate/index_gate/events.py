"""Input events (clicks, typing, scrolling, shortcuts) between two captures.

There are not enough of them yet, so every slot is missing and the model cannot use them. No benefit is assumed. Once
the log is long enough, `index-gate run` trains a second model with them and reports whether it beats the one without.
"""

import numpy as np

KINDS = {"click": "clicks", "typing": "typed_keys", "scroll": "scrolls", "shortcut": "shortcuts"}
MIN_EVENTS = 5000
MIN_DAYS = 28


class EventLog:
    """`rows`: (time ms, kind, typed key count or None, app code, title hash), oldest first."""

    def __init__(self, rows):
        self.time = np.array([r[0] for r in rows], dtype=np.int64)
        self.kind = np.array([list(KINDS).index(r[1]) if r[1] in KINDS else -1 for r in rows], dtype=np.int64)
        self.typed = np.array([r[2] or 0 for r in rows], dtype=np.int64)
        self.app = np.array([r[3] for r in rows], dtype=np.int64)
        self.title = np.array([r[4] for r in rows], dtype=np.int64)

    @property
    def usable(self) -> bool:
        return len(self.time) >= MIN_EVENTS and len(np.unique(self.time // 86_400_000)) >= MIN_DAYS

    def between(self, old_ms: int, new_ms: int, app: int, title: int) -> dict:
        """The event slots for a pair, or {} (all missing) when the log does not cover the whole time between them."""
        first, last = min(old_ms, new_ms), max(old_ms, new_ms)
        if not len(self.time) or first < self.time[0]:
            return {}
        a, b = np.searchsorted(self.time, [first, last], side="right")
        slots = {name: float(np.log1p((self.kind[a:b] == k).sum())) for k, name in enumerate(KINDS.values())}
        slots["typed_keys"] = float(np.log1p(self.typed[a:b].sum()))
        slots["app_switches"] = float(np.log1p((np.diff(self.app[a:b]) != 0).sum()))
        if b > 0:
            slots["seconds_since_action"] = float(np.log1p((last - self.time[b - 1]) / 1000))
            slots["action_in_window"] = float(self.app[b - 1] == app and self.title[b - 1] == title)
        return slots
