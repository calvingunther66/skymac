"""`uv run model-kit bench` runs a model on the invented tasks; `uv run model-kit score FILE` scores answers from elsewhere."""

import argparse
import json
from pathlib import Path

from . import bench


def main():
    parser = argparse.ArgumentParser(prog="model-kit", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    b = commands.add_parser("bench", help="start a model, ask it every task and score it")
    b.add_argument("--id", default="name-match", help="the id on the model's card (default: the stub's)")
    b.add_argument("--out", type=Path, help="also write the answers to this file")
    b.add_argument("--seconds", type=float, default=bench.SECONDS, help="time for each task")
    b.add_argument("program", nargs="*", help="after --: what starts the model (default: the stub)")
    s = commands.add_parser("score", help="score a file of answers")
    s.add_argument("answers", type=Path)
    for p in (b, s):
        p.add_argument("--tasks", type=Path, default=bench.TASKS)
    args = parser.parse_args()

    tasks = bench.load(args.tasks)
    if args.command == "bench":
        file = {"version": 1, "model": args.id, "answers": bench.run(args.program or bench.STUB, args.id, tasks, args.seconds)}
        if args.out:
            args.out.write_text(json.dumps(file, indent=1) + "\n", encoding="utf-8")
    else:
        file = json.loads(args.answers.read_text(encoding="utf-8"))
    print(file["model"])
    print(bench.table(bench.score(tasks, file["answers"])))
