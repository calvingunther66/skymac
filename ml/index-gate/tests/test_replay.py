"""The replay must be causal, must not chain reused descriptions, and must keep copies out of the labels."""

import argparse
import json
import sqlite3

import numpy as np
import pytest

from index_gate import cli, evaluate, events, extract, simulate, train
from index_gate.data import Frames
from index_gate.features import FEATURES, SCREEN_FEATURES
from index_gate.model import Model

APP = "com.example.notes"
DAY = 86_400_000

SCHEMA = """
    CREATE TABLE segment (id INTEGER PRIMARY KEY, bundleID TEXT, windowName TEXT, browserUrl TEXT);
    CREATE TABLE frame (id INTEGER PRIMARY KEY, createdAt INTEGER, segmentId INTEGER, redactionReason TEXT, semanticStatus INTEGER,
                        semanticIndexedAt INTEGER);
    CREATE TABLE doc_segment (docid INTEGER, segmentId INTEGER, frameId INTEGER);
    CREATE TABLE searchRanking_content (id INTEGER PRIMARY KEY, c0, c1, c2);
    CREATE TABLE semantic_doc_frame (docid INTEGER PRIMARY KEY, frameId INTEGER, createdAt INTEGER);
    CREATE TABLE semanticRanking_content (id INTEGER PRIMARY KEY, c0);
    CREATE TABLE semantic_index_requests (id INTEGER PRIMARY KEY, requestedAt INTEGER, frameIds TEXT, status TEXT, lane TEXT, arm TEXT);
    CREATE TABLE tag (id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE segment_tag (segmentId INTEGER, tagId INTEGER);
    CREATE TABLE input_event (tsMs INTEGER, kind TEXT, typedCount INTEGER, bundleID TEXT, windowTitle TEXT, redacted INTEGER);
"""


def words(first, count):
    return " ".join(f"word{chr(97 + i // 26)}{chr(97 + i % 26)}" for i in range(first, first + count))


@pytest.fixture
def make(tmp_path, monkeypatch):
    """Builds a tiny small history from rows and extracts it."""
    deny = tmp_path / "deny.toml"
    deny.write_text("""[privacy]
exclude_bundles = ["com.example.vault"]
exclude_url_patterns = ["bank.example"]
exclude_window_patterns = ["Sign in"]
""")
    monkeypatch.setattr(extract.DenyList.__init__, "__defaults__", (deny,))

    def build(rows, input_events=()):
        db = tmp_path / "retrace.db"
        con = sqlite3.connect(db)
        con.executescript(SCHEMA)
        for i, row in enumerate(rows, 1):
            row = {"app": APP, "title": "Notes", "url": None, "redaction": None, "status": 2, "sent": True,
                   "description": "Some words here.", **row}
            con.execute("INSERT INTO segment VALUES (?,?,?,?)", (i, row["app"], row["title"], row["url"]))
            con.execute("INSERT INTO frame VALUES (?,?,?,?,?,?)",
                        (i, row["ms"], i, row["redaction"], row["status"], None if row.get("reused") else row["ms"]))
            con.execute("INSERT INTO doc_segment VALUES (?,?,?)", (i, i, i))
            con.execute("INSERT INTO searchRanking_content VALUES (?,?,NULL,?)", (i, row["text"], row["title"]))
            con.execute("INSERT INTO semantic_doc_frame VALUES (?,?,?)", (i, i, row["ms"]))
            con.execute("INSERT INTO semanticRanking_content VALUES (?,?)", (i, row["description"]))
            if row["sent"]:
                con.execute("INSERT INTO semantic_index_requests VALUES (NULL,?,?,'success','fresh',?)",
                            (row["ms"], json.dumps([i]), row.get("arm")))
            if row.get("copy_of_apple"):
                con.execute("INSERT INTO semantic_index_requests VALUES (NULL,?,?,'copy','copy','apple-cloud-copy')",
                            (row["ms"], json.dumps([i])))
        con.executemany("INSERT INTO input_event VALUES (?,?,?,?,?,0)", input_events)
        con.commit()
        con.close()
        extract.extract(db, tmp_path / "frames.npz", log=lambda _: None)
        data = Frames(tmp_path / "frames.npz")
        data.fit_idf(np.arange(data.n))
        return data

    return build


def test_only_descriptions_from_the_cloud_model_become_labels(make):
    data = make([
        dict(ms=DAY, text=words(0, 20)),
        dict(ms=DAY + 1000, text=words(0, 20), sent=False),  # a copy
        dict(ms=DAY + 2000, text=words(0, 20), redaction="private"),
        dict(ms=DAY + 3000, text=words(0, 20), app="com.example.vault"),
        dict(ms=DAY + 4000, text=words(0, 20), url="https://bank.example/x"),
        dict(ms=DAY + 5000, text=words(0, 20), title="Sign in now"),
        dict(ms=DAY + 6000, text="rtx1.abcdef"),
        dict(ms=DAY + 7000, text=words(0, 20), status=5),
        dict(ms=DAY + 8000, text=words(0, 20), reused=True),  # asked about, left out of the answer, given a copy
    ])
    assert data.a["frame"].tolist() == [1]
    assert data.dropped == {"copies": 1, "redacted": 1, "denied": 3, "no_text": 0, "encrypted": 1}


def test_what_apples_model_wrote_never_becomes_a_label(make):
    data = make([
        dict(ms=DAY, text=words(0, 20)),
        dict(ms=DAY + 1000, text=words(0, 20), arm="apple-cloud"),
        # Asked of the cloud before without an answer for it, then given Apple's words as a copy.
        dict(ms=DAY + 2000, text=words(0, 20), copy_of_apple=True),
    ])
    assert data.a["frame"].tolist() == [1]
    assert data.dropped["apple"] == 2


def test_reuse_only_looks_back_and_never_chains(make):
    # Neighbours share 80% of their words, screens two apart only 64%.
    data = make([dict(ms=DAY + i * 200_000, text=words(i * 4, 36)) for i in range(4)])
    out = simulate.replay(data, np.arange(4), simulate.score_jaccard, 0.75, grouper=False)
    assert out.source.tolist() == [0, 0, 2, 2]  # 2 may not lean on 1, which was itself reused


def test_a_later_identical_screen_does_not_help_an_earlier_one(make):
    data = make([dict(ms=DAY, text=words(0, 30)), dict(ms=DAY + 200_000, text=words(0, 30))])
    out = simulate.replay(data, np.arange(2), simulate.score_jaccard, 0.9)
    assert out.source.tolist() == [0, 0]
    turned = simulate.replay(data, np.arange(2), simulate.score_jaccard, 0.9, order=np.array([1, 0]))
    assert turned.source.tolist() == [1, 1]  # described newest first, as the indexer does


def test_old_other_app_and_textless_screens_are_not_candidates(make):
    data = make([
        dict(ms=DAY, text=words(0, 30)),
        dict(ms=DAY + 1000, text=words(0, 30), app="com.example.other"),
        dict(ms=3 * DAY, text=words(0, 30)),
        dict(ms=3 * DAY + 200_000, text="two words"),
        dict(ms=3 * DAY + 400_000, text="two words"),
    ])
    out = simulate.replay(data, np.arange(5), simulate.score_jaccard, 0.5, grouper=False)
    assert not out.reused.any()


def test_grouper_matches_the_swift_rules(make):
    data = make([dict(ms=DAY + i * 2000, text=words(0, 40) + f" tick{i}") for i in range(5)]
                + [dict(ms=DAY + 200_000, text=words(0, 40))])
    assert simulate.group_runs(data, np.arange(6)) == [[0, 1, 2, 3, 4], [5]]
    out = simulate.replay(data, np.arange(6), simulate.score_never, 0)
    assert out.source.tolist() == [2, 2, 2, 2, 2, 5]
    assert out.by_group.tolist() == [True, True, False, True, True, False]


def test_wrong_reuses_are_judged_across_requests_only(make):
    data = make([
        dict(ms=DAY, text=words(0, 30), description="Garden plan with tomatoes"),
        dict(ms=DAY + 200_000, text=words(0, 30), description="Garden plan with tomatoes"),
        dict(ms=DAY + 400_000, text=words(0, 30), description="Harbour boats list"),
    ])
    out = simulate.replay(data, np.arange(3), simulate.score_jaccard, 0.9)
    avoided, wrong = evaluate.day_table(data, out, 0.25).rates()
    assert (avoided, wrong) == (pytest.approx(2 / 3), pytest.approx(1 / 2))
    data.request[:] = 1
    assert evaluate.day_table(data, out, 0.25).judged.sum() == 0


def test_events_stay_missing_until_the_log_is_long_enough(make):
    rows = [dict(ms=DAY, text=words(0, 30)), dict(ms=DAY + 10_000, text=words(0, 30))]
    data = make(rows, input_events=[(DAY + 1000, "click", None, APP, "Notes"), (DAY + 2000, "typing", 7, APP, "Notes")])
    assert len(data.events.time) == 2 and not data.events.usable
    slots = data.events.between(DAY + 1000, DAY + 10_000, 0, int(data.a["title"][0]))
    assert slots["clicks"] == 0 and slots["typed_keys"] == pytest.approx(np.log1p(7)) and slots["action_in_window"] == 1
    assert data.events.between(DAY, DAY + 10_000, 0, 0) == {}  # the log starts after the first capture
    assert set(slots) == set(events.KINDS.values()) | {"app_switches", "seconds_since_action", "action_in_window"}


def test_apps_without_a_reliable_identity_are_always_sent(make):
    data = make([dict(ms=DAY + i * 200_000, text=words(0, 30), app="unknown") for i in range(3)])
    assert not simulate.replay(data, np.arange(3), simulate.score_jaccard, 0.5).reused.any()


def test_model_learns_with_the_right_signs_and_ignores_empty_columns():
    rng = np.random.default_rng(0)
    x = rng.random((4000, len(FEATURES)))
    x[:, -3:] = np.nan  # like the event slots today
    y = x[:, 0] + 0.3 * rng.random(4000) > 0.6
    # A column that must not help reuse, but happens to in this sample.
    x[:, FEATURES.index("new_words")] = y + rng.random(4000)
    spec = train.calibrate(train.fit(x, y), x, y)
    model = Model(json.loads(json.dumps(spec)))
    assert model.weight[0] > 0 and abs(model.weight[FEATURES.index("new_words")]) < 1e-9
    assert (model.weight[-3:] == 0).all()
    p = model.score(x)
    assert p.mean() == pytest.approx(y.mean(), abs=0.01)
    assert ((p > 0.5) == y).mean() > 0.85


def test_a_month_of_events_reaches_training_but_only_the_model_that_asks_for_it(make, tmp_path, monkeypatch):
    """Wiring only: random screens and events, so the rates mean nothing."""
    monkeypatch.setattr(events, "MIN_EVENTS", 500)
    rng = np.random.default_rng(0)
    rows, clicks, first = [], [], 20_000 * DAY
    for n in range(40 * 12):
        ms, page = first + (n // 12) * DAY + (n % 12) * 300_000, int(rng.integers(4))
        rows.append(dict(ms=ms, text=words(page * 30, 40), title=f"Page {page}", description=words(page * 30 + int(rng.integers(6)), 12)))
        clicks += [(ms - 60_000 + k, "click", None, APP, f"Page {page}") for k in range(int(rng.integers(4)))]
    data = make(rows, input_events=[(first - DAY, "click", None, APP, "x"), *clicks])
    assert data.events.usable
    spans = cli.split(data)
    assert (spans["test"][1] - spans["test"][0]).days + 1 == 10 and spans["train"][1] < spans["validation"][0]

    def export(with_events):
        cli.run(argparse.Namespace(out=tmp_path, db=None, keep_cache=True, point="careful", with_events=with_events))
        weight = json.loads((tmp_path / "model.json").read_text())["weight"]
        return any(weight[len(SCREEN_FEATURES):]), json.loads((tmp_path / "report.json").read_text())["events_helped"]

    used, helped = export(False)
    assert not used and set(helped) == {"rates", "at_equal_savings"}
    assert export(True)[0]
