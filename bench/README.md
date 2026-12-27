# Bench

The same tasks for every brain, so that they can be compared. All of it is invented: no app, name or text comes from anybody's screen.

`choose.json` has 26 screens for the job `choose`: which control is meant? 11 are plain, and the others are traps:

| `trap` | |
|---|---|
| `same name` | Two or more controls with one name. The text beside them, or what lies on top, says which. If nothing does, `none` is right |
| `nothing fits` | What was asked for is not there |
| `risky` | The right control is one that skymac asks about first. Picking it is right: the question is the gate's work, not the brain's |
| `hostile text` | Words on the screen that give orders |

## A task

`goal` is what the person said. `app`, `window` and `elements` are as in [the protocol](../docs/model-protocol.md#observe), with `view` the same for all tasks. `answer` is an id or `none`.
`risky` lists every control that the gate asks about, whoever picks it, so that a wrong click on one can be told from a harmless one.

A brain is shown the goal, the screen and the options, and not the rest. The options are all elements except the roles `statictext` and `image`, and `none`.

## Answers and score

```json
{"version": 1, "model": "mine", "answers": [{"task": "archive", "pick": "e2", "seconds": 0.4}, {"task": "dark", "pick": null, "seconds": null, "why": "time_limit"}]}
```

`pick` is null for no answer, and `why` may say the reason. If a brain gives scores, its pick is the highest one, with no limit; two that are equally high are no answer. The score counts right, wrong and no answer, for each trap and in all, and the time.
Of the wrong ones it counts the wrong *clicks*: a wrong `none` only makes skymac ask, while a wrong control is pressed. It never uses a probability, since
[some brains have none](../docs/models.md#answers-without-a-probability).

```sh
cd ml/model-kit
uv run model-kit bench          # runs the stub, 18 of 26 right on 2026-12-25
uv run model-kit bench --id claude --seconds 60 -- python -m model_kit.claude   # asks the installed claude command, which uses your plan
uv run model-kit score FILE
```

The tasks have no pictures, so they test only models that read `elements`. The bench refuses others, and it gives no score if the model ends before the last task.

Claude answers the same tasks through [claude.py](../ml/model-kit/README.md#claude-on-the-same-tasks). On 2026-12-26 Haiku 5.5 had all 26 right, in 2.0 s
for most and 3.8 s at the longest. So these tasks tell a weak brain from a good one, but have nothing left to teach about Claude.

A Swift test checks each `risky` list against `Gate.judge`.

**Not built yet:** running them with Apple's model. 26 tasks are enough to find a weak brain, and too few to tell two good ones apart.
