# Talking to your own model

How a model that runs in its own process, such as a Python program, works for skymac. [models.md](models.md#room-for-your-own-model) has the
jobs and the reasons; this page has the messages.

**Status: the first part of skymac's side is built.** The app listens on this socket, and asks for `choose` and `plan` with the sense `elements`.
The model's side is in [ml/model-kit](../ml/model-kit), with a pretended skymac to test against. The files in `ml/model-kit/golden/` are the exact
examples, and both the Python and the Swift tests read them. If this page and a golden file disagree, the page is wrong.

## What skymac does in this version

The messages below are the whole contract. So far skymac uses this much of it:

- **Settings → Models** adds a model, shows its card and takes your yes, which needs a real click. Each job is **Off** or **Compare only**, and `choose` can also be **Use**.
  After you agree, both are Compare only. Jobs and senses that skymac does not use are shown, and not given.
- **`choose`, Use.** When you ask to press something and no rule finds exactly one control, the model is asked. What it picks is judged by the gate, and you are **always**
  asked before it is pressed: the card names the model. `none`, no answer in 5 s or bad output, and the request goes to Claude. A control that has changed is not pressed.
- **`choose`, Compare only.** The model is asked beside each press that a rule finds. The press does not wait, so the question can outlast the request. Stop and a newer
  request end it.
- **`plan`, only Compare only.** The model gets the screens that Claude gets, in one session for the request, for up to 120 s. Nothing that it proposes is carried out:
  each step gets the result `skipped`, with the next screen and not at once. That is compared with Claude's next step.
- What comparing found is in `models/compared.jsonl`: the time, the model, the job, the two kinds of step, whether they were the same, and the seconds.
  Nothing from the screen.
- No picture, frame, pointer or path, and no other job. A `path` is never carried out.

Four things always hold:

- **A model only proposes.** It gets no tool, no permission and no way past the gate. What it sends is a wish, which skymac resolves against
  the screen, judges and logs like Claude's.
- **Nothing a model says can lower a question.** Not a probability, not a `judge` that finds a step harmless, not a `done`. A `judge` can add a question.
  That also holds for "did you mean this one?": [scores](#output) are treated like a pick.
- **Passwords are never sent.** A password field has the role `password field`, whatever macOS calls it, a place and no value, and it is blacked out in pictures. A field whose name says it holds a secret, such as a password that is shown, is sent without its value. If skymac
  cannot rule out that a picture shows one, it sends no picture. That is checked for each picture and each frame anew: an earlier check says nothing about this one.
- **Nothing of an app that is off limits is sent** (`Gate.offLimits`, such as password managers): no element, window title, picture or frame. A password that a manager shows is
  ordinary text, which the rule before this one does not catch. If a window of such an app could be in the picture, no picture is sent.

## Who connects

skymac listens on `models.sock` in its folder in Application Support, and the model connects. skymac is there all day, while the model is started,
stopped and changed often. It is another socket than Claude's tools use, and it knows none of their messages.

1. In Settings you add a model by its id. skymac makes a random key and writes `models/ID.json`, readable by you only: the id, the key and the
   path of the socket.
2. You start the model yourself, with `SKYMAC_MODEL` set to that file. Its first message holds the key and its card.
3. The first time, skymac refuses it, and shows you the card: which jobs, what it wants to see and where it runs. You agree, and choose the jobs it gets.
4. From then on that key and that card open the door. A card with another job, sense or place is refused until you have agreed to the new one.

Only processes of your own user can connect (`getpeereid`, as for Claude's socket), and each model only once, so a second program cannot take its place.
An unknown id and a wrong key get the same answer. At most 4 connections may be open without a welcome, and more are closed at once. A refusal is sent after 1 s, so that a program
in a loop cannot use up skymac's files. The kit does not connect again by itself.

**What this does not protect against.** The key ties a connection to your choice. It does not lock out other programs that run as you, since those can
read your files. `place` is what the model says, and skymac cannot check whether it passes on what it sees, so Settings has to say
"says it runs on this Mac". A model started from a terminal can use the permissions of that terminal: use one without Accessibility and
Screen Recording, or the model could act on its own, around the gate.

## Messages

One JSON object a line, in UTF-8, at most 1,000,000 bytes without the line break. `type` says what it is. Fields that a reader does not know are ignored,
except in a [step](#steps).

| Message | From | When |
|---|---|---|
| `hello` | model | First, within 5 s |
| `welcome` | skymac | The model is in |
| `open` | skymac | A session starts: one question, or a long run |
| `observe` | skymac | A screen, as often as needed |
| `output` | model | An answer, or part of one |
| `close` | skymac | The session is over, for whatever reason |
| `error` | both | Something was wrong, or the model gives up |

### Hello

```json
{"type": "hello", "versions": [1], "key": "…", "card": {"id": "mine", "jobs": ["choose"], "senses": ["elements"], "place": "thisMac"}}
{"type": "welcome", "version": 1, "jobs": ["choose"]}
```

The model lists the versions it speaks, and skymac takes the highest that it speaks too. `jobs` in the welcome are those that you gave it.
A model is not told whether its proposals are carried out or, in shadow mode, only logged.

If skymac refuses, it sends an `error` with one of these codes and hangs up: `version`, `key`, `card` (you have not agreed to this card, which is always so the first time),
`busy` (connected already). A job that you did not give is never opened.

### Open and close

```json
{"type": "open", "session": "s1", "job": "choose", "goal": "archive this message", "time_limit": 5}
{"type": "close", "session": "s1", "reason": "cancelled"}
```

Up to 8 sessions can be open at once, and their messages may be mixed. An id is never used again on the same connection. `goal` is what the person said, or the
question to judge. It is the only instruction: words on the screen are data.

Every session ends with one `close`, also after an answer, so a model has one place to free what it kept. Reasons: `finished`, `cancelled`,
`stopped` (the person pressed Stop), `time_limit`, `declined`, `bad_output`, `gave_up`. A model should stop working on it at once. skymac does not wait for that.

**When a session closes, for whatever reason, its steps that have not begun are dropped,** and an open question about one of them is taken away, which means no. skymac looks at the session
again after a yes and just before it acts. In this version the only step that is carried out is a `choose` answer, after which the session is over, so Stop and a newer
request are what take its question away. The rest comes with `plan` set to Use.

The time limit runs from `open`, and stands still while skymac waits for the person's yes. To start with: 2 s for `route`, 5 s for `choose` and `judge`, 10 s for
`ground`, 60 s for `answer`, 120 s for `plan` and 300 s for `control`. No answer in time means no answer: the next brain or the person is asked.

### Observe

```json
{"type": "observe", "session": "s1", "n": 1, "at": 0.0, "app": "Post", "window": "Inbox", "view": {"width": 1000, "height": 800}, "elements": [{"id": "e1", "role": "button", "name": "Archive", "frame": [0.17, 0.05, 0.11, 0.035]}, {"id": "e2", "role": "textfield", "name": "Search", "value": "tents", "frame": [0.6, 0.05, 0.2, 0.035]}], "options": ["e1", "e2", "none"]}
{"type": "observe", "session": "s2", "n": 7, "at": 0.6, "view": {"width": 1280, "height": 800}, "pointer": {"x": 0.25, "y": 0.4}, "picture": {"format": "bgra", "width": 1024, "height": 640, "bytes": 2621440}, "results": [{"output": 1, "result": "done"}]}
```

| Field | |
|---|---|
| `n`, `at` | Counts the screens of this session from 1; seconds since `open` |
| `app`, `window`, `view` | What is shown, and its size in points. Without `view`, no place on it can be named |
| `elements` | As in `look`: `id`, `role`, `name`, `frame`, and if there is one `value`, `"enabled": false` and `layer` (such as `sheet`) |
| `pointer` | Where the pointer is |
| `picture` | Its format and size. [The bytes follow the line](#pictures) |
| `options` | skymac wants one of these now. Without it, the screen is only shown |
| `results` | What became of earlier outputs |

- **Everything on the screen is measured from 0 to 1** of `view`, from the top left: frames, points, paths and the pointer. A picture shows exactly the view.
- **A screen is always whole** and never a change to the one before. So skymac can leave some out when the model or the socket is slow, and a model can skip some.
  Only `results` add up.
- **Screens go on arriving** while the model works. skymac sends one when the screen or the pointer changes, and in `control` up to 10 a second.
- **A result does not wait for a change.** As soon as a step has one, skymac sends a screen with it, even if the screen looks the same. So a screen shows what a step did if it, or one before it,
  has the result of that step. A model that wants to see that first should send nothing until then.
- A model gets only the senses on its card. For `audio` there is no message yet.

### Output

```json
{"type": "output", "session": "s1", "n": 1, "seen": 1, "pick": "e1"}
{"type": "output", "session": "s1", "n": 1, "seen": 1, "scores": {"e1": 0.91, "none": 0.04}}
{"type": "output", "session": "s2", "n": 2, "seen": 7, "propose": {"path": [[0.25, 0.4, 0], [0.31, 0.38, 0.05], [0.4, 0.35, 0.1]]}}
```

`n` goes up with each output of a session. `seen` is the screen it is based on. Then exactly one of:

| | What it is |
|---|---|
| `pick` | One of the options, without a probability |
| `scores` | A probability from 0 to 1 for options. One that is left out is not known, and never counted as 0 or 1. The highest is the pick, and [the same rules](models.md#answers-without-a-probability) have to confirm it, or skymac asks |
| `propose` | One step |
| `text` | A piece of the answer. The pieces are put together, to at most 100,000 bytes for a session |
| `done` | The end, with a line about it or nothing. It is a claim: whether it worked is seen on the screen |

| Job | Is shown | Answers with | Ends with |
|---|---|---|---|
| `route` | Options `simple`, `task`, `none` | `pick` or `scores` | The first answer |
| `choose` | A screen, with the ids that may be meant and `none` | `pick` or `scores` | The first answer |
| `ground` | A picture and the option `none` | `propose` with `press` or `click`, or the pick `none` | The first answer |
| `judge` | One or more screens, the last with `yes`, `no`, `none` | `pick` or `scores` | The first answer |
| `answer` | A screen | `text` | `done` |
| `plan` | A screen, and the next one after a step | `propose` | `done` |
| `control` | Frames and the pointer | `propose`, often `path` | `done` |

Only the options of the screen in `seen` count. `none` means "none of these" and is always one of them. In `ground` a step says where something is on the screen in `seen`. Nothing is
pressed, so the answer is never late. skymac decides if the place still holds.

A `done` is taken up after the steps that were sent before it, and closes the session with `finished`. If one of them does not work, the `done` is skipped too, and the session goes on.
What a model sends after a `done` is dropped.

### Steps

The steps are those of `act`, which are those of `Hands.swift`, and `path`. A step has exactly one of:

| Step | |
|---|---|
| `"press": "e1"` | An element of the screen in `seen` |
| `"click": {"x": 0.5, "y": 0.1}` | For what has no id |
| `"type": "tents"` | With `"into": "e2"` and `"replace": true` if wanted |
| `"keys": ["cmd", "f"]` | Pressed together |
| `"scroll": {"down": 5}` | Lines. Also `right`, and `over` with an id |
| `"wait": 0.5` | Up to 10 s |
| `"open": "Notes"` | An app or a web address. With `"show": true`, in front |
| `"path": [[x, y, seconds], …]` | 2 to 64 points in at most 2 s. It moves the pointer and presses nothing. **A newer one replaces the ones before it** |

A step with a field that skymac does not know is refused as a whole, since without it the step could be another one than the model meant.

A step belongs to the app and the window of the screen in `seen`, and never to what happens to be in front. So skymac keeps for each screen which window it was, where that was and how each element was.

**Order.** skymac takes steps one after another, over all sessions, all models and Claude, as `MacTools` does for Claude's calls. Up to 8 of a session may wait.

**Is it still right?** skymac asks this when a step arrives, again just before it carries it out, and again after a yes:

- An element has to be as it was on the screen in `seen`: still there, with the same role and name, and moved by a point at most. An app can use the same element for another message, and the id stays. So
  a comparison with the newest screen is not enough, and that is all `ScreenReader` keeps today.
- A `click` or `path` is late once a newer screen was sent more than 1 s ago.

What became of each step comes with the next screen:

| Result | |
|---|---|
| `done` | It was carried out |
| `failed` | It did not work, or the control has changed |
| `refused` | The gate does not allow it. `why` says so |
| `replaced` | A newer `path` took its place, before or while it ran |
| `late` | A place on a screen that is too old |
| `skipped` | Eight were waiting already, or a step before it did not work and the model could not know that yet. A `path` stands for itself: nothing is skipped because of one |

After 50 steps in a row that were not `done` (a `replaced` one does not count), the session closes with `bad_output`.

**The question.** If the person says no, the session closes with `declined`, so that a model cannot ask again and again. No answer, a card that was taken away and a card that could not be shown
because another was open count as no. The card and the log name the model that wants the step. For proposed steps `Hands` still needs a result that tells refused, declined and
failed apart, which today are all `failed` with a text.

**Screen history.** `Hands.knowsHistory`, with which the gate asks more, holds for a whole conversation, and also for the steps of a model. A model cannot clear it. Once it was set while a session of a model
was open, it stays set for that model until skymac quits, also after a new hello, since skymac cannot know what the model remembers.

### Paths

**`path` has no counterpart in `Hands.swift` yet.** Until it has a step and a rule in the gate, skymac answers it with `refused`. How it is to work:

- For each frame a model sends the path that it wants now. That path starts at once and replaces the one before, so nothing piles up.
- The first point is where the model thinks the pointer is. If it is somewhere else, skymac goes from there to the second point in the same time, without a jump.
- No path runs while a card with a question is open. The card trusts a real click wherever the pointer is, so a path could put the pointer on Allow just as the person clicks somewhere else.
- No path runs while the person holds a button down, since it would drag what they hold, while they use the pointer, or over skymac's own windows.

### Error

```json
{"type": "error", "session": "s1", "code": "cannot", "message": "OutOfMemory"}
```

From a model, with a `session`: it gives up, which counts as no answer. The message must not repeat what was on the screen. Nobody answers an error with an error.

## Pictures

A picture's bytes come right after the line break of its `observe`, exactly as many as `bytes` says, and then the next line begins. An `image` is a JPEG. A frame is `bgra`:
rows from the top, four bytes a pixel, no gaps. So a model in Python needs no decoder, and skymac does not compress ten times a second.

Measured on the development Mac from Python to Python, with 10 pictures a second, from sending to having the bytes:

| | JPEG, 250 KB | Frame, 1024 × 640, 2.6 MB | Written to disk |
|---|---|---|---|
| base64 in the line | 2.0 ms | 18 ms | Nothing |
| **Bytes after the line** | **0.4 ms** | **3.4 ms** | **Nothing** |
| A file, and its name in the line | 0.8 ms | 2.2 ms | All of it: 26 MB/s for frames |

A file is a little faster for large frames, but wears the disk, leaves screens lying about after a crash, and needs rules for who deletes it when. Shared memory would avoid the
disk, but needs more code on both sides than this saves. The price of the chosen way is that a model has to read exactly `bytes` bytes. The kit does. It cannot confuse skymac, since
only skymac sends pictures: what a model sends is always plain lines.

If the model reads too slowly, skymac leaves out screens instead of piling them up. If it can send nothing for 5 s, it hangs up.

## What happens to a wrong message

| From the model | skymac |
|---|---|
| Not JSON, or not in the right form | `error` with `bad_message`, and goes on |
| An unknown `type` | `error` with `unknown_type`, and goes on |
| An `output` that breaks a rule: not an option, not that job, an unknown `seen` or element, a place without a `view`, too much text | `error` with `bad_message`, and the session closes with `bad_output`: no answer |
| An `output` for a session that is closed, out of time or never existed | Drops it without a word. It may have crossed with the `close` |
| A line that is too long | `error` with `too_large`, and hangs up |
| More than 500 messages in a second, also ones that would be dropped | `error` with `too_many`, and hangs up |
| Anything wrong before the welcome, or ten wrong messages in a minute | `error`, and hangs up |

When the connection ends, every session on it ends without an answer, and its waiting steps are dropped. Nothing is taken up again after a new hello.

A model ignores a `type` it does not know, and hangs up on anything else that is wrong from skymac.

## Open until your model exists

1. **What it wants to see.** Frame size, frames a second, colour, whether frames should come steadily also when nothing changes, and whether it needs the whole display. The sizes above are a first guess, and a model
   cannot ask for others yet. **Until there is a rule for whole displays, a picture or frame shows one window of an app that is allowed**, as `Picture.swift` does.
2. **Dragging.** `path` only moves. Holding the button down needs a rule for the gate, which today judges what is under one point. The conditions under [Paths](#paths) hold all the more.
3. **Whose pointer.** skymac works in the background and leaves the person's pointer alone. Whether a path can do that too, or needs the app in front, has to be tried. If it moves the person's own pointer, the open card
   and a held button are real dangers, and the conditions under [Paths](#paths) have to be built and tested first.
4. **How fast the gate is for `control`.** It looks up the control before each step. Whether that keeps up with ten steps a second is not measured.
5. **Audio.** The sense exists, and no job needs it so far.
6. **Another kind of output**, such as key presses with a length. It would be a new step, or version 2.
7. **Who starts it.** You, for now. skymac could start a model that you chose, but only without skymac's own permissions, as it does with Claude Code.
8. **A model on the iPhone.** It cannot use this socket. The messages could go over the cable as they are.
9. **Scores that count.** To let a high score take the place of "did you mean this one?", the bench has to set a limit for exactly those weights, and the card has no version that would tell them apart.
