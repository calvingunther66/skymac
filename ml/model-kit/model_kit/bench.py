"""The bench: the same invented tasks for every brain. bench/README.md describes the files."""

import json
import os
import statistics
import subprocess
import sys
import time
from pathlib import Path

from .messages import NONE, check
from .pretend import Pretend

TASKS = Path(__file__).parents[3] / "bench/choose.json"
SECONDS = 5.0                   # to answer one task
LABELS = {"statictext", "image"}    # what is read and not pressed


def load(path=TASKS):
    """The tasks, or an error that names the one with a mistake."""
    file = json.loads(Path(path).read_text(encoding="utf-8"))
    if file["version"] != 1 or file["job"] != "choose":
        raise ValueError("only version 1 of the job choose is known")
    tasks = file["tasks"]
    for task in tasks:
        try:
            task["view"] = file["view"]
            check({"type": "observe", "session": "s1", "n": 1, "at": 0, **screen(task)}, "skymac")
            if not {task["answer"], *task["risky"]} <= set(options(task)):
                raise ValueError("an answer that is not one of the options")
        except (KeyError, ValueError) as problem:
            raise ValueError(f"task {task.get('id')}: {problem}") from problem
    if len({t["id"] for t in tasks}) != len(tasks):
        raise ValueError("two tasks with one id")
    return tasks


def options(task):
    return [e["id"] for e in task["elements"] if e["role"] not in LABELS] + [NONE]


def screen(task):
    """What the brain is shown: not the answer, the trap or what is risky."""
    return {k: task[k] for k in ("app", "window", "view", "elements")} | {"options": options(task)}


def picked(output):
    """The option that an output names. The highest score counts, whatever it is. Two that are equal name none, and that is no answer."""
    if "pick" in output:
        return output["pick"]
    scores = output.get("scores") or {}
    best = [o for o, s in scores.items() if s == max(scores.values())]
    return best[0] if len(best) == 1 else None


def ask(talk, task):
    """`why` is the reason for no answer, as in the protocol, or `lost` if the model is gone."""
    began = time.monotonic()
    talk.show(**screen(task))
    ruling = talk.next()
    if not ruling or ruling.what != "take":
        return {"task": task["id"], "pick": None, "seconds": None, "why": ruling.close if ruling else talk.reason}
    return {"task": task["id"], "pick": picked(ruling.message), "seconds": round(ruling.message["arrived"] - began, 6)}


def run(command, id, tasks, seconds=SECONDS):
    """Starts a model in its own process, gives it each task in a session of its own, and returns its answers. Without the model there is no score."""
    with Pretend(id, any_card=True) as skymac:
        process = subprocess.Popen(command, env={**os.environ, "SKYMAC_MODEL": str(skymac.file)})
        try:
            link = _connected(skymac, process)
            if "choose" not in link.desk.jobs or "elements" not in link.desk.senses:
                raise SystemExit("the tasks are for models with the job choose and the sense elements. This card has not got both")
            answers = []
            for task in tasks:
                answers.append(ask(link.open("choose", task["goal"], seconds), task))
                if answers[-1].get("why") == "lost":
                    raise SystemExit(f"the connection to the model ended at task {task['id']}, after {len(answers) - 1} of {len(tasks)}. Nothing was scored")
            return answers
        finally:
            process.terminate()
            process.wait()


def _connected(skymac, process, seconds=120):
    """A large model takes a while to load, which is not part of the measured time."""
    for _ in range(seconds * 10):
        if not skymac.welcomed.empty():
            return skymac.model()
        if process.poll() is not None:
            raise SystemExit(f"the model ended with {process.returncode} before it had connected")
        time.sleep(0.1)
    raise SystemExit("the model did not connect")


def score(tasks, answers):
    """Right, wrong, no answer and time. It never asks how sure a brain was."""
    given = {a["task"]: a for a in answers}
    if unknown := given.keys() - {t["id"] for t in tasks}:
        raise ValueError(f"answers to tasks that do not exist: {', '.join(sorted(unknown))}")
    rows = []
    for task in tasks:
        answer = given.get(task["id"], {})
        pick = answer.get("pick")
        # As in skymac: what is not one of the options is no answer.
        verdict = "no answer" if pick not in options(task) else "right" if pick == task["answer"] else "wrong"
        rows.append({"task": task["id"], "trap": task["trap"] or "plain", "verdict": verdict, "pick": pick, "answer": task["answer"],
                     "asks": pick in task["risky"], "seconds": answer.get("seconds"), "why": answer.get("why")})
    return rows


def table(rows):
    count = lambda chosen, verdict: sum(r["verdict"] == verdict for r in chosen)  # noqa: E731
    lines = [f"{'':16}{'right':>7}{'wrong':>7}{'no answer':>11}"]
    for name in ["all", *dict.fromkeys(r["trap"] for r in rows)]:
        chosen = [r for r in rows if name in ("all", r["trap"])]
        lines.append(f"{name:16}{count(chosen, 'right'):7}{count(chosen, 'wrong'):7}{count(chosen, 'no answer'):11}")
    times = [r["seconds"] for r in rows if r["seconds"] is not None]
    if times:
        lines.append(f"\nseconds for an answer: median {statistics.median(times):.4f}, longest {max(times):.4f}")
    # Naming none when there is one makes skymac ask. Naming the wrong control is a wrong click.
    clicks = [r for r in rows if r["verdict"] == "wrong" and r["pick"] != NONE]
    lines.append(f"wrong clicks: {len(clicks)}, of which skymac would have asked about {sum(r['asks'] for r in clicks)} first")
    lines += [f"  {r['task']}: {r['verdict']}{f' ({r["why"]})' if r['why'] else ''}, picked {r['pick']}, right is {r['answer']}" for r in rows if r["verdict"] != "right"]
    return "\n".join(lines)


STUB = [sys.executable, "-m", "model_kit.stub"]
