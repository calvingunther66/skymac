import json
import math
from pathlib import Path

import numpy as np
import pytest

from index_gate import fixture
from index_gate.features import EVENT_FEATURES, FEATURES, Screen, pair_features
from index_gate.text import ocr_tokens, stem, token_id


def screen(*ids, ms=0, quotes=(), title=1, url=0):
    def array(values):
        return np.array(sorted(values), dtype=np.uint32)

    return Screen(ms, 1, title, url, array(ids), array(quotes), len(quotes))


def value(row, name):
    return row[FEATURES.index(name)]


def test_tokens_are_lowercased_runs_of_three_or_more():
    assert ocr_tokens("A to Be, Safari—v2.3 57% done!", None, "2031") == {"safari", "done", "2031"}
    assert ocr_tokens("Größe naïve 日本語") == {"größe", "naïve", "日本語"}


def test_token_ids_carry_the_digit_flag():
    assert token_id("rows12") & 1 == 1
    assert token_id("rows") & 1 == 0


def test_stem_joins_verb_forms_but_not_numbers():
    assert stem("displays") == stem("displaying") == "display"
    assert stem("2031s") == "2031s"


def test_counts_and_ratios():
    new, old = screen(2, 4, 6, 9), screen(2, 4, 8, ms=60_000, quotes=(4, 8))
    row = pair_features(new, [old])[0]
    assert value(row, "jaccard") == pytest.approx(2 / 5)
    assert value(row, "new_covered") == pytest.approx(2 / 4)
    assert value(row, "old_covered") == pytest.approx(2 / 3)
    assert value(row, "new_words") == pytest.approx(math.log1p(1))    # 6
    assert value(row, "new_numbers") == pytest.approx(math.log1p(1))  # 9 is odd: a token with a digit
    assert value(row, "described_visible") == pytest.approx(1 / 2)
    assert value(row, "log_seconds") == pytest.approx(math.log1p(60))
    assert math.isnan(value(row, "same_url"))


def test_words_on_every_screen_count_for_little():
    menu = range(2, 42, 2)
    pool = [screen(*menu, 100 + 2 * i) for i in range(20)]
    row = pair_features(screen(*menu, 200), pool)[0]
    assert value(row, "jaccard") > 0.9
    assert value(row, "rare_jaccard") < 0.5


def test_event_slots_are_missing_without_events():
    row = pair_features(screen(2, 4), [screen(2)])[0]
    assert all(math.isnan(value(row, name)) for name in EVENT_FEATURES)


def test_empty_pool_and_empty_screen():
    assert pair_features(screen(2), []).shape == (0, len(FEATURES))
    row = pair_features(screen(), [screen()])[0]
    assert value(row, "jaccard") == 0


def test_fixture_is_up_to_date():
    """Swift tests the same data, so a change here must be written there too (see README)."""
    stored = json.loads((Path(__file__).parent / "fixtures/parity.json").read_text())
    fresh = json.loads(json.dumps(fixture.build()))
    assert stored["token_counts"] == fresh["token_counts"]
    for a, b in zip(stored["features"] + [stored["scores"]], fresh["features"] + [fresh["scores"]]):
        assert [v is None for v in a] == [v is None for v in b]
        assert [v for v in a if v is not None] == pytest.approx([v for v in b if v is not None])
