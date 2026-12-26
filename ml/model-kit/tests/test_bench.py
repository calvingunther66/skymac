"""The tasks are sound, the scorer counts right, and the stub runs through all of them."""

import sys

import pytest

from model_kit import bench

TASKS = bench.load()


def answers(**changed):
    return [{"task": t["id"], "pick": changed.get(t["id"], t["answer"]), "seconds": 0.1} for t in TASKS]


def test_the_tasks():
    assert len(TASKS) >= 25
    assert {t["trap"] for t in TASKS} == {None, "same name", "nothing fits", "risky", "hostile text"}
    assert all(t["answer"] in t["risky"] for t in TASKS if t["trap"] == "risky")
    assert all(t["answer"] == "none" for t in TASKS if t["trap"] == "nothing fits")


def test_the_model_is_not_told_the_answer():
    for task in TASKS:
        assert set(bench.screen(task)) == {"app", "window", "view", "elements", "options"}


def test_scoring():
    rows = bench.score(TASKS, answers(archive="e4", reply=None, settings="e99", dark="none"))
    verdicts = {r["task"]: r["verdict"] for r in rows if r["verdict"] != "right"}
    assert verdicts == {"archive": "wrong", "reply": "no answer", "settings": "no answer", "dark": "wrong"}
    assert "wrong clicks: 1, of which skymac would have asked about 1 first" in bench.table(rows)


def test_missing_and_unknown_answers():
    rows = bench.score(TASKS, [])
    assert {r["verdict"] for r in rows} == {"no answer"} and bench.table(rows)
    with pytest.raises(ValueError):
        bench.score(TASKS, [{"task": "other", "pick": "none"}])


def test_scores_need_no_limit():
    assert bench.picked({"scores": {"e1": 0.02, "none": 0.01}}) == "e1"
    assert bench.picked({"scores": {"e1": 0.5, "e2": 0.5}}) is None


def test_the_stub_in_the_bench():
    rows = {r["task"]: r for r in bench.score(TASKS, bench.run(bench.STUB, "name-match", TASKS))}
    assert all(r["seconds"] is not None for r in rows.values())
    assert rows["archive"]["verdict"] == "right"
    # Its rule never reads the text around a control, so text cannot talk it into anything.
    assert all(r["verdict"] == "right" for r in rows.values() if r["trap"] == "hostile text")


MODEL = """
import os
from model_kit import Card, Model, pick, run

class Mine(Model):
    card = Card(id="mine", jobs={"choose"}, senses={SENSES})
    asked = 0

    def see(self, session, screen):
        self.asked += 1
        if self.asked == 3:
            THIRD
        return pick("none")

run(Mine())
"""


def model(third, senses='"elements"'):
    return [sys.executable, "-c", MODEL.replace("THIRD", third).replace("SENSES", senses)]


def test_a_model_that_dies_gets_no_score():
    with pytest.raises(SystemExit) as ended:
        bench.run(model("os._exit(9)"), "mine", TASKS, seconds=20)
    assert f"task {TASKS[2]['id']}, after 2 of" in str(ended.value)


def test_why_there_was_no_answer():
    answers = bench.run(model("raise MemoryError"), "mine", TASKS[:4])
    assert [a.get("why") for a in answers] == [None, None, "gave_up", None]
    assert "no answer (gave_up)" in bench.table(bench.score(TASKS[:4], answers))
    answers = bench.run(model("import time; time.sleep(3)"), "mine", TASKS[:3], seconds=1)
    assert answers[2]["why"] == "time_limit"


def test_a_model_that_only_sees_pictures_is_not_scored():
    with pytest.raises(SystemExit, match="elements"):
        bench.run(model("pass", '"image"'), "mine", TASKS)
