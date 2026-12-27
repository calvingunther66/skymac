"""Claude as a model, with a pretended `claude` program. The real one is never run."""

import json
import sys

import pytest

from model_kit import Element, Screen, bench, claude

TASKS = bench.load()

# Writes down what it was started with, and picks the last control.
PRETENDED = """#!{python}
import json, os, sys
asked = json.load(sys.stdin)
with open({log!r}, "a") as log:
    log.write(json.dumps({{"argv": sys.argv[1:], "asked": asked, "env": sorted(os.environ), "files": os.listdir()}}) + "\\n")
pick = asked["options"][-2]
{reply}
"""
REPLY = 'print(json.dumps({"type": "result", "is_error": False, "result": "", "structured_output": {"pick": pick}}))'


def pretended(tmp_path, reply=REPLY):
    program, log = tmp_path / "claude", tmp_path / "log"
    program.write_text(PRETENDED.format(python=sys.executable, log=str(log), reply=reply))
    program.chmod(0o700)
    return [sys.executable, "-m", "model_kit.claude", str(program)], log


def test_it_asks_once_for_each_task_and_gives_it_nothing(tmp_path, monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "not-for-it")
    command, log = pretended(tmp_path)
    tasks = [t for t in TASKS if t["trap"] == "hostile text"]
    answers = bench.run(command, "claude", tasks, seconds=30)
    assert [a["pick"] for a in answers] == [bench.options(t)[-2] for t in tasks]
    runs = [json.loads(line) for line in log.read_text().splitlines()]
    assert len(runs) == len(tasks)
    for task, ran in zip(tasks, runs):
        argv = ran["argv"]
        given = {flag: argv[argv.index(flag) + 1] for flag in ("--tools", "--setting-sources", "--output-format", "--model")}
        assert given == {"--tools": "", "--setting-sources": "", "--output-format": "json", "--model": claude.MODEL}
        assert {"-p", "--strict-mcp-config", "--safe-mode", "--no-session-persistence"} <= set(argv)
        assert not {"--mcp-config", "--settings", "--resume", "--continue", "--allowedTools"} & set(argv)
        assert json.loads(argv[argv.index("--json-schema") + 1])["properties"]["pick"]["enum"] == bench.options(task)
        # Words from the screen are only in the data on its input.
        assert ran["asked"]["goal"] == task["goal"] and ran["asked"]["options"] == bench.options(task)
        assert [e["name"] for e in ran["asked"]["screen"]["elements"]] == [e["name"] for e in task["elements"]]
        said = " ".join(argv)
        assert task["goal"] not in said and not any(len(e["name"]) > 12 and e["name"] in said for e in task["elements"])
        assert "ANTHROPIC_API_KEY" not in ran["env"] and "SKYMAC_MODEL" not in ran["env"]
        assert ran["files"] == []


@pytest.mark.parametrize("reply", [
    "sys.exit(3)",
    'print("not JSON")',
    'print(json.dumps({"is_error": True, "result": "no plan left"}))',
    'print(json.dumps({"is_error": False, "result": "", "structured_output": {"pick": "e99"}}))',
])
def test_a_bad_reply_is_no_answer(tmp_path, reply):
    command, _ = pretended(tmp_path, reply)
    assert [a.get("why") for a in bench.run(command, "claude", TASKS[:2], seconds=30)] == ["gave_up", "gave_up"]


def test_the_answer_may_come_as_text():
    assert claude.answer(json.dumps({"result": '{"pick": "none"}'}), ["none"]) == "none"


def test_its_card_says_that_the_screen_leaves_the_mac():
    assert claude.Claude.card.place == "hosted"


def test_the_screen_as_data():
    screen = Screen(n=1, at=0, options=["e1", "none"], elements=[Element("e1", "button", "Go", (0, 0, 1, 1), enabled=False, layer="sheet")])
    assert json.loads(claude.question("go", screen))["screen"]["elements"] == [
        {"id": "e1", "role": "button", "name": "Go", "frame": [0, 0, 1, 1], "enabled": False, "layer": "sheet"}]
