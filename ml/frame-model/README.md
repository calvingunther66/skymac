# frame-model

A small model that reads the text of each recorded screen and answers, on this Mac and in about 15 ms:

- **Activity**, such as coding, email or messaging, or "unsure".
- **Sensitive screen**, such as a password or a bank page. It misses many, so it may only ever add protection.
- **Same task** as on the screen before.

The recorder runs it (`Recorder/Processing/FrameClassifier`) on screens it has read, on power or when the Mac is idle, and writes the answers to the table
`frame_label`. It is on trial: nothing else in skymac uses them yet. Whether a screen has to go to the cloud model is
decided by the much smaller model in [index-gate](../index-gate), which did just as well at that.

## Use

```sh
cd ml/frame-model
uv run frame-model sample    # choose varied screens from the history
uv run frame-model bundle    # pack their masked text for the notebook
                             # train.ipynb in Google Colab: Gemma 4 labels them, then training
uv run frame-model judge     # Claude labels 600 test screens, as an independent check
uv run frame-model export    # write the model that skymac loads
uv run pytest
```

Everything made from the owner's screens (text, labels, weights) stays in
`~/Library/Application Support/io.github.calvingunther66.skymac/`, in `frame-model/` and `frame-classifier/`, readable by the
owner only. None of it belongs in this repository. Without a model in `frame-classifier/`, the recorder does nothing new. To switch it off:

```sh
defaults write io.github.calvingunther66.skymac frameClassifierMode off
```

**What leaves the Mac:** the notebook and `judge` send screen text to Google Colab and to Claude, only when the owner runs them.
Mail and chats are reduced to the app's name first, and keys, addresses and numbers are masked. Labelling live screens sends nothing.

## The model

EmbeddingGemma 2, text half only, with one small answer layer per question. The rule, set before training, was to keep a
post-trained encoder only if it was at least 3 points of macro F1 better than anything simpler. It was 1.5 better, so the encoder
is Google's, unchanged, and only the answer layers were trained.

| Judged by Claude on 589 screens | Activity right | Macro F1 |
|---|---|---|
| Post-trained | 61% | 0.620 |
| **Unchanged encoder** | 62% | 0.605 |
| Word counts | 57% | 0.548 |
| Gemma 4 E4B, the teacher | 66% | 0.633 |

62% is not enough to rely on, and the errors are uneven. So only six activities are believed (`BELIEVED` in
`questions.py`), coding and system only when the model is quite sure. The model then answers for
36% of these screens and is right for 88% of those. That is slightly flattering, since the limits were chosen on the same screens: chosen
on one half and measured on the other, such limits gave 80 to 87%. The rest is "unsure", and always so for video, social feeds, writing, reading, searching, shopping and creating. That makes a label fit for "this is email", but not for adding up
how a day was spent.

8-bit weights halve the size (139 MB) and leave 99% of the activities the same. The word table (268 MB) stays on disk.

## Keeping Swift and Python the same

The app must build exactly the text that the model was trained on. `uv run frame-model fixture` writes invented screens for the Swift
tests. For real ones, which are private:

```sh
uv run frame-model parity
SKYMAC_FRAME_PARITY=~/Library/Application\ Support/io.github.calvingunther66.skymac/frame-model/parity.jsonl \
  swift test --filter testRealScreens    # prints numbers only
```

Delete `parity.jsonl` afterwards.
