# index-gate

With AI indexing on, skymac's recorder sends screenshots to a cloud vision model, which describes
them for search. Many of those screens were already described minutes earlier. This project trains a small model that
decides, from the text on screen, when an earlier description can be reused and the screenshot need not be sent.

Everything runs on this Mac. The model file holds one weight per feature and a few settings: no words, titles or hashes.

## Use

```sh
cd ml/index-gate
uv run index-gate run       # read the database, train, evaluate, write model.json and report.json
uv run index-gate shadow    # compare what the recorder logged in shadow mode with what the cloud model then said
uv run pytest
```

Output goes to `~/Library/Application Support/io.github.calvingunther66.skymac/index-gate/` (owner-only), or to the folder
in `INDEX_GATE_DIR`. The database is opened read-only; `--db` names another one. `--point balanced` or `--point bold`
writes a less cautious model.

The recorder reads `model.json` from that folder (`SemanticIndexGate.swift`). The key `semanticIndexGateMode` in its
defaults (`io.github.calvingunther66.skymac`) sets the mode:

| Mode | Effect |
|---|---|
| `off` | As if this project did not exist. Also the case without a model file, or with one that fails validation. |
| `shadow` | Sends the same frames as before and records what it would have done. The default once a valid model exists. |
| `on` | Reuses descriptions. Never chosen automatically. |

## What it predicts

For a new screen and an earlier described screen of the same app: the probability that the cloud model would say
essentially the same about both. Candidates are the 40 described screens nearest in time, within 24 hours. The best one is
reused if its probability reaches the threshold in the model file. The recorder's own grouper, which merges nearly
identical neighbours, runs first.

The model is a logistic regression on 20 numbers, such as the share of shared words, equal window title and time between
the captures. The strongest by far is how much of what the old description quotes from its screen is still visible.
Weights cannot contradict common sense: more new text can never make reuse more likely.

### What is never reused

- Screens with fewer than 8 words.
- The Claude desktop app, which the grouper also leaves out: equal text there does not mean an equal screen.
- Frames whose app the recorder could not name ("unknown").
- Terminals and everything on the owner's deny-list. They are not in the training data, so nothing is known about them.

## Data and label

Only frames that the cloud model described itself count. Frames on the owner's deny-list and copies are left out. A copy is recognised by having
no `frame.semanticIndexedAt` and by its absence from `semantic_index_requests` (copies written before 30 December 2026 only by the
latter). Reuse leaves the same trace, so a reused description is never mistaken for a real one, and no database change was needed.

Descriptions by Apple's Cloud Pro are never used, as a label or to compare with: macOS's license does not let what Apple's model
writes train another model. The app marks their requests, and the frames that got a copy, in `semantic_index_requests.arm`.

Two descriptions count as "essentially the same" when their word overlap, weighted towards rare words, is at least 0.25. It is a
rough label: it means the same page or task, not the same details. The cloud model also contradicts itself on screens that did not change, so the
report measures that first and compares with it.

Screens sent in one request are described together and resemble each other more. Such pairs are left out of training and
out of the wrong rate.

## Evaluation

Training, validation and test are separate stretches of time, in that order. The test replays the frames as they were captured: only
screens already described at that moment can be reused, and a reused description is never passed on again. Intervals are 95%,
from resampling whole days. The model is compared with the grouper alone, with text overlap and with "same window title, recently".

The numbers come from one person's screen, so they are not published. `report.json` and `RESULTS.md` in the output folder hold them.

## Limits

- One person, one Mac. Results differ from app to app.
- The gate sees text only. A changed picture, video or chart under the same text looks unchanged to it.
- Batch sizes, retries and daily limits of the real indexer are not simulated. Fewer frames sent means fewer requests only
  if batches stay full.
- With the gate on, reused frames get no cloud description, so later training sees fewer easy cases and `shadow` has
  nothing to compare. Go back to shadow for a week or two before retraining.

## The mode

`semanticIndexGateMode` in the app's defaults. A stored value wins.

| Mode | What the recorder does | Used when nothing is stored |
|---|---|---|
| `off` | Sends as if there were no gate | There is no valid model file |
| `shadow` | Sends the same, and records what it would have reused | OpenRouter describes |
| `on` | Reuses, before a request and in a sweep that sends nothing | Apple describes |

With Apple the gate reuses Apple's descriptions; every copy keeps its mark, so all of it stays out of the training data. A shadow run on Apple's
descriptions must not be used to choose a number either. What it saves or gets wrong there is not measured.

On 30 December 2026 it was tried whether a picture signature (grey grids, Vision's feature print) helps: as a veto, on validation and test weeks, it
was no better than a higher threshold. A rule for screens the gate never judges was tried on validation weeks only, in effect only for Claude's desktop
app, and stayed above the cloud's own noise (0.27 against 0.23 wrong at best). So the recorder compares no picture.

## Input events

Clicks, typing and scrolling between two captures should help where text fails: "nothing was touched" supports reuse,
"clicked in this window" argues against it. **This is an expectation: too few
events were recorded so far to train or test on them.**

Seven slots are ready and empty: clicks, typed keys (a count, never the keys), scrolls, shortcuts, app switches, seconds
since the last action, and whether that action was in the same window. Once the log holds 5,000 events over 28 days:

1. `uv run index-gate run` leaves about half of the days with events for training, trains a second model with them and
   compares both on the same test days (`events_helped` in `report.json`). It still exports the model without events.
2. If events lower the wrong rate at equal savings, with the whole interval below zero, add the seven slots to
   `SemanticIndexGate.swift`. Until then the recorder refuses a model that uses them.
3. Export with `uv run index-gate run --with-events`, and run it in shadow first.

## When to retrain

- After the cloud model or its prompt changes. Old descriptions are then no longer a valid label.
- When `shadow` shows a wrong rate clearly above 25%, or a new app takes up much of the day.
- When there are enough input events. Otherwise every month or two.

Retraining moves the test weeks to the newest days, so the numbers change.

## Changing a feature

Python and Swift must compute the same numbers. Change `index_gate/features.py` and `SemanticIndexGate.swift` together,
then regenerate the synthetic data that tests both:

```sh
uv run index-gate fixture --swift path/to/SemanticIndexGateFixture.swift
```
