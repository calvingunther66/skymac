# model-kit

Connects a model in its own process to skymac, and scores it on invented tasks. The messages are in
[docs/model-protocol.md](../../docs/model-protocol.md). It needs nothing but Python.

**skymac's side is not built yet.** Until it is, a model runs against `pretend.py`, which has a socket and the rules for messages, but no gate and no hands. It sends only
what the senses on the card allow.

## A model

```python
from model_kit import Card, Model, pick, run

class Mine(Model):
    card = Card(id="mine", jobs={"choose"}, senses={"elements"})

    def see(self, session, screen):
        if screen.options:                      # skymac wants one of these
            return pick("none")

run(Mine())                                     # reads the file named in SKYMAC_MODEL
```

- `see` is called for each screen. Return an output (`pick`, `scores`, `propose`, `text`, `done`), return nothing, or `yield` several.
- `session` has the `job`, the `goal`, the `time_limit`, and `memory` for what the model keeps from screen to screen.
- `session.waiting` holds the numbers of your steps that have no result yet. A planner that wants to see what its step did returns nothing while there are any. Otherwise it may press twice.
- Sessions run at the same time, each in its own thread. Load weights once, in `__init__`, and use a lock around what cannot run twice.
- In long work, look at `session.ended` and give up when it is true. What is sent after that is dropped.
- In `plan`, `answer` and `control` only the newest screen counts, so a slow model skips the ones between. What became of its steps is kept. Other jobs get every screen in order.
- A model that needs every frame, such as a recurrent one, sets `every = True`. The last 16 wait for it.
- `session.newer()` returns the screens that have arrived meanwhile, also in the middle of `see`. So a model that yields steps can take in frames between them.
- An exception ends that session without an answer, and the model goes on.

Two examples: `stub.py` takes over `choose` with one rule and no learning, and `follow.py` takes frames and gives pointer paths.

## Use

```sh
cd ml/model-kit
uv run model-kit bench                                             # the stub
uv run model-kit bench --id mine --out mine.json -- python mine.py # your model, in its own process
uv run model-kit score mine.json                                   # answers from a file, also from another brain
uv run pytest
```

The tasks and the files are described in [bench/](../../bench/README.md).

## Keeping Swift and Python the same

`golden/` says what both sides agree on. Change a rule there first.

- `messages.json`: single messages with the `error` they get, or null. `message` is an object to write as one line. `line` and `hex` are the raw line where that matters. `pad_to` adds spaces
  up to that many bytes.
- `conversations.json`: what skymac does with each message of the model, in order. The model is `mine` with the key `k-1`, and its approved card has the `jobs` given there, the sense
  `elements` and the place `thisMac`. `"agreed": false` means that nobody has agreed to the card yet, and `connected` that it is connected already.

The steps of a conversation:

| Step | |
|---|---|
| `skymac` | It sends this. The `results` in a screen are exactly those that are due. With `never` it must refuse to send it |
| `model`, `line` | The model sends this. `text_times` repeats its text. `times` sends it that often, with an `n` that goes up |
| `turn` | The output with this `n` is about to be carried out, or was just approved. Only `run` lets it go on |
| `became` | What the hands and the gate made of it: the `result`, and `why` |
| `later` | So many seconds pass |
| `agree` | The person agrees to the card and gives it these jobs |

`then` is what happens: `welcome` (with the `jobs` it gets), `take`, `run`, `drop`, `gave_up`, `error` with its `code`, or what became of a step. `close` is the reason if the session ends there,
`dropped` its steps that had no result, and `hang_up` the end of the connection. What follows a `hang_up` is a new connection.
