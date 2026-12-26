"""The files in golden/ say what skymac and a model agree on. The Swift side will read the same ones."""

import json
from pathlib import Path

import pytest

from model_kit.messages import Bad, check, read, write
from model_kit.pretend import Choice, Desk

GOLDEN = Path(__file__).parent.parent / "golden"


def cases(name):
    return [pytest.param(c, id=c["name"]) for c in json.loads((GOLDEN / name).read_text(encoding="utf-8"))]


def as_line(case, field):
    if "hex" in case:
        return bytes.fromhex(case["hex"])
    if "line" in case:
        return case["line"].encode()
    return write(case[field])[:-1].ljust(case.get("pad_to", 0))


@pytest.mark.parametrize("case", cases("messages.json"))
def test_message(case):
    try:
        check(read(as_line(case, "message")), case["from"])
        error = None
    except Bad as bad:
        error = bad.code
    assert error == case["error"]


@pytest.mark.parametrize("case", cases("conversations.json"))
def test_conversation(case):
    now = 0.0
    card = {"id": "mine", "jobs": case["jobs"], "senses": ["elements"], "place": "thisMac"}
    chosen = {"mine": Choice("k-1", card, case["jobs"]) if case.get("agreed", True) else Choice("k-1")}
    connected = {"mine"} if case.get("connected") else set()
    desk = Desk(chosen, connected, clock=lambda: now)
    for step in case["steps"]:
        if "later" in step:
            now += step["later"]
        elif "agree" in step:
            chosen["mine"] = Choice("k-1", card, step["agree"])
        elif step.get("never"):
            check(step["skymac"], "skymac")     # its form is right, so it is the desk that refuses
            with pytest.raises(Bad):
                desk.sent(step["skymac"])
        elif "skymac" in step:
            check(step["skymac"], "skymac")
            if step["skymac"]["type"] == "observe":
                assert step["skymac"].get("results", []) == desk.sessions[step["skymac"]["session"]].owed
            ruling = desk.sent(step["skymac"])
            assert list(ruling.dropped if ruling else ()) == step.get("dropped", [])
        elif "turn" in step:
            compare(desk.turn(step["session"], step["turn"]), step)
        elif "became" in step:
            compare(desk.became(step["session"], step["became"], step["result"], step.get("why")), step)
        else:
            for line in lines(step):
                ruling = desk.take(line)
                compare(ruling, step)
            if "jobs" in step:
                assert desk.jobs == step["jobs"]
            if ruling.hang_up:
                desk = Desk(chosen, connected, clock=lambda: now)


def lines(step):
    """The line of a step, or several whose `n` goes up."""
    if "text_times" in step:
        step = step | {"model": step["model"] | {"text": step["model"]["text"] * step["text_times"]}}
    if "times" not in step:
        return [as_line(step, "model")]
    return [write(step["model"] | {"n": step["model"]["n"] + i})[:-1] for i in range(step["times"])]


def compare(ruling, step):
    expected = step["then"], step.get("code"), step.get("close"), step.get("dropped", []), step.get("hang_up", False)
    assert (ruling.what, ruling.code, ruling.close, list(ruling.dropped), ruling.hang_up) == expected, ruling.why


def test_the_examples_in_the_documentation():
    text = (GOLDEN.parents[2] / "docs/model-protocol.md").read_text(encoding="utf-8")
    examples = [line for block in text.split("```json\n")[1:] for line in block.split("```")[0].splitlines()]
    assert len(examples) >= 10
    for line in examples:
        message = read(line.encode())
        check(message, "model" if message["type"] in ("hello", "output", "error") else "skymac")


def test_deeply_nested():
    with pytest.raises(Bad):
        read(b"[" * 500_000)
