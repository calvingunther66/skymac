"""Pair features: how much does a new screen look like an already described one?

Everything here is a count, a ratio or a flag, so neither the features nor the model can reveal what was on screen.
`SemanticIndexGate.swift` computes the same numbers; `tests/fixtures/parity.json` keeps both sides equal.
"""

from dataclasses import dataclass

import numpy as np

SCREEN_FEATURES = [
    "jaccard",            # shared tokens / all tokens
    "new_covered",        # share of the new screen's tokens that the candidate had
    "old_covered",        # share of the candidate's tokens that are still there
    "rare_jaccard",       # like jaccard, but tokens that every recent screen of this app shows count for little
    "rare_new_covered",
    "new_rare_mass",      # log1p of the summed weight of tokens that are only on the new screen
    "new_words",          # log1p of tokens without digits that are only on the new screen
    "new_numbers",        # log1p of tokens with digits that are only on the new screen
    "tokens_new",         # log1p of the token count of the new screen
    "tokens_old",
    "described_visible",  # of the tokens the description quotes from its own screen: share still visible
    "described_visible_rare",
    "described_quotes",   # log1p of how many tokens the description quotes from its own screen
    "description_tokens", # log1p of the description's token count
    "refers_back",        # log1p of words such as "unchanged" or "previous" in the description: a poor text to reuse
    "same_title",
    "same_url",           # missing when either side has no URL
    "same_segment",
    "log_seconds",        # log1p of the time between the two captures
    "pool_size",          # how many described screens of this app were available
]

# Filled in once skymac has recorded input events for a few weeks. Missing until then.
EVENT_FEATURES = [
    "clicks", "typed_keys", "scrolls", "shortcuts", "app_switches", "seconds_since_action", "action_in_window",
]

FEATURES = SCREEN_FEATURES + EVENT_FEATURES


@dataclass(frozen=True)
class Screen:
    """One screen. Token arrays are sorted and unique; the lowest bit of a token id says "contains a digit"."""

    created_ms: int
    segment: int
    title: int
    url: int                      # 0 when there is none
    tokens: np.ndarray
    quotes: np.ndarray            # description tokens that are also on this screen (empty when not described)
    description_tokens: int = 0
    back_references: int = 0


BACK_REFERENCES = (
    "unchanged", "remains", "remain", "continues", "continue", "continuing", "still", "same", "previous",
    "identical", "again", "now", "returns", "returned",
)


def token_weights(counts: np.ndarray, pool_size: int) -> np.ndarray:
    """Near 0.1 for tokens that every screen of the pool shows, larger for rare ones. Smoothed for small pools."""
    return 0.1 + np.log((pool_size + 10) / (counts + 9))


def pair_features(new: Screen, pool: list[Screen], events: list[dict] | None = None) -> np.ndarray:
    """One row per pool member, columns as in FEATURES."""
    m = len(pool)
    out = np.full((m, len(FEATURES)), np.nan)
    if m == 0:
        return out
    parts = [new.tokens] + [s.tokens for s in pool]
    sizes = np.array([len(p) for p in parts])
    vocab, position, counts = np.unique(np.concatenate(parts), return_inverse=True, return_counts=True)
    weight = token_weights(counts, m)
    on_new = np.zeros(len(vocab), dtype=bool)
    on_new[position[: sizes[0]]] = True
    is_number = (vocab & 1).astype(bool)

    owner = np.repeat(np.arange(m), sizes[1:])
    pos = position[sizes[0]:]
    shared = on_new[pos]

    def per_candidate(mask, values=None):
        return np.bincount(owner[mask], None if values is None else values[mask], minlength=m)

    w = weight[pos]
    both = per_candidate(shared)
    both_w = per_candidate(shared, w)
    old_w = per_candidate(np.ones(len(pos), bool), w)
    both_numbers = per_candidate(shared & is_number[pos])
    n_new, n_old = sizes[0], sizes[1:]
    new_w = weight[on_new].sum()
    numbers = int((on_new & is_number).sum())

    def ratio(a, b):
        return np.divide(a, b, out=np.zeros(m), where=np.asarray(b) > 0)

    f = {name: i for i, name in enumerate(FEATURES)}
    out[:, f["jaccard"]] = ratio(both, n_new + n_old - both)
    out[:, f["new_covered"]] = both / n_new if n_new else 0
    out[:, f["old_covered"]] = ratio(both, n_old)
    out[:, f["rare_jaccard"]] = ratio(both_w, new_w + old_w - both_w)
    out[:, f["rare_new_covered"]] = both_w / new_w if n_new else 0
    out[:, f["new_rare_mass"]] = np.log1p(np.maximum(new_w - both_w, 0))
    out[:, f["new_words"]] = np.log1p((n_new - numbers) - (both - both_numbers))
    out[:, f["new_numbers"]] = np.log1p(numbers - both_numbers)
    out[:, f["tokens_new"]] = np.log1p(n_new)
    out[:, f["tokens_old"]] = np.log1p(n_old)
    out[:, f["pool_size"]] = m
    for i, s in enumerate(pool):
        q = np.searchsorted(vocab, s.quotes)
        if len(q):
            visible, wq = on_new[q], weight[q]
            out[i, f["described_visible"]] = visible.mean()
            out[i, f["described_visible_rare"]] = wq[visible].sum() / wq.sum()
        out[i, f["described_quotes"]] = np.log1p(len(q))
        out[i, f["description_tokens"]] = np.log1p(s.description_tokens)
        out[i, f["refers_back"]] = np.log1p(s.back_references)
        out[i, f["same_title"]] = s.title == new.title
        if s.url and new.url:
            out[i, f["same_url"]] = s.url == new.url
        out[i, f["same_segment"]] = s.segment == new.segment
        out[i, f["log_seconds"]] = np.log1p(abs(new.created_ms - s.created_ms) / 1000)
        if events:
            for name, value in events[i].items():
                out[i, f[name]] = value
    return out
