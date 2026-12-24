# Models in skymac

skymac separates the *hands* (reading the screen, acting, asking permission) from the *brain* (deciding
what to do). Brains are interchangeable. Four are planned:

| Brain | Runs on | Used for | Knows you? |
|---|---|---|---|
| **Claude** (main) | Claude app, over MCP | Almost everything | Yes: your chats, memory and connected tools stay in the Claude app |
| **Gemma 4 E2B on the Mac** | Neural Engine | Quick single steps, offline mode | No |
| **Gemma 4 on the iPhone** | iPhone GPU, over USB | Offline mode without using the Mac's memory | No |
| **Your own model** | Wherever it fits | Any job you train it for | Up to you |

Simple requests ("scroll down", "open Notes") are matched by rules and need no model.

## Claude

This is what the DeskDive fork already does, and skymac keeps its shape:

```mermaid
sequenceDiagram
  participant You
  participant S as skymac
  participant C as Claude app
  You->>S: speak
  S->>S: rules: simple command?
  S->>C: otherwise, open a chat with your words
  C->>S: look (MCP)
  C->>S: act: up to 8 checked steps (MCP)
  S->>You: approval card, if a step is risky
  S-->>C: result and what changed
```

**Why the Claude app and not the API.** Your memory and connected tools live in the app. A separate API
or Claude Code session would not have the app's memory.

**What skymac adds to DeskDive's version**

| Today in DeskDive | In skymac |
|---|---|
| Claude gets pictures and clicks at a position | Claude also gets named controls with ids, so text is enough for most screens |
| One action per call | Up to 8 steps per call, each checked, stopping at the first surprise |
| Moves your pointer | Works in the background by default |
| Each spoken request opens a new chat; you press Return | Same, plus `listen` and `say` tools so an open chat can continue by voice |

Each call to Claude is a full round trip, so fewer and better calls matter more than faster clicks.

**Changed.** skymac now runs Claude Code in the background instead. See stage 1 in [merge-plan.md](merge-plan.md).

**Limits of the Claude app.** Sending the first message needs Return there: the link only fills in the text.
Approvals stay on the Mac, so a chat started from a phone cannot approve a risky step.

## On-device Gemma

This is the mode for privacy, for no network, or for no usage limits. It is much less capable than
Claude: good at "click Archive", poor at long tasks. skymac should say so, and offer to hand over to
Claude when it gets stuck, never doing that by itself.

### Which device

The development Mac has an A18 Pro and 8 GB of memory, shared with the Claude app and everything else.
The iPhone 17 Pro has 12 GB and, in the opencode test, let its app use over 5 GB.

| | On the Mac | On the iPhone |
|---|---|---|
| Model file | 3.2 GB, Skyfall's fine-tune | 2.5 GB (E2B) or 3.5 GB (E4B), Google's |
| Context | 4,000 tokens | 32,000 and up |
| Speed | 0.29 s per choice, by Skyfall's author on an unnamed Mac | E2B writes 80 to 125 tokens/s, measured in the opencode fork |
| Cost | Memory pressure on an 8 GB Mac | Phone must be plugged in, unlocked, app on screen; it gets hot |

**Default:** use the iPhone when it is attached and ready, otherwise the Mac. On the Mac, load the model on first
use and unload it when idle or when memory runs low. Use Apple's speech model rather than Parakeet
there, since Skyfall measured about 1.1 GB for Parakeet alone.

### The iPhone link

`packages/iphone` in the opencode fork (branch `iphone-models`) already solves the hard part. iOS has no
serial port for apps, so it opens a TCP connection over the cable through macOS's `usbmuxd`. The phone
answers on its own loopback at port 41434 with an OpenAI-style chat API and a `/status` page.

| Piece | Reuse |
|---|---|
| `PhoneKit` (server, chat protocol, conversation reuse) | As it is: a Swift package with no dependencies |
| `usbmux.ts` (114 lines) | Port to Swift |
| The iPhone app | Extend it and use **one app for both** opencode and skymac, since iOS only runs the app on screen |

What has to be added:
1. **Scoring.** Skyfall's logic asks "how likely is each element?", not "write an answer". The app's
   pinned LiteRT-LM version, 0.21.0, has a public call for this (`Session.runTextScoring`). Expose it as
   `POST /v1/score`. Untested on the phone.
2. **A second session.** `Generator` keeps one conversation open, and a score request must not close it.
   Whether two fit in memory needs measuring.
3. **Pictures.** The app loads text only today. Gemma can read images, so this is optional and later.
   Screen elements as text come first.
4. **A fair test of the model.** Skyfall's thresholds were tuned for its own fine-tune, which is published only
   in a Mac Neural Engine format. Google's Gemma on the phone needs its own thresholds.

Screen contents sent to the phone stay on your two devices and the cable. skymac should still label it "iPhone".

## Room for your own model

skymac should not assume your model looks like a chat model. It may take video, output a pointer path
instead of clicks, or do one job very well. So the contract is about *jobs*, and a model declares which
it can do:

| Job | Question it answers | First provider |
|---|---|---|
| `route` | Simple step, bigger task, or not for me? | Rules, then Gemma |
| `choose` | Which element is meant? | Gemma |
| `ground` | Where is this on the picture? | Claude |
| `plan` | What are the next steps? | Claude |
| `judge` | Did it work? Does this look risky? | Rules, then Gemma |
| `answer` | What does the screen say? | Claude |
| `control` | Watch frames and steer continuously | **None yet: left open for yours** |

Settings pick a model per job, so yours can take over `ground` while Claude still plans.

```swift
struct ModelCard: Sendable {
    var id: String                 // "claude", "gemma-e2b-mac", "gemma-e2b-iphone", "mine"
    var jobs: Set<ModelJob>        // what it can do; skymac only asks for these
    var senses: Set<ModelSense>    // what it wants to be shown
    var place: ModelPlace          // decides the privacy label and memory check
}
enum ModelJob: Sendable { case route, choose, ground, plan, judge, answer, control }
enum ModelSense: Sendable { case elements, image, frames, audio, pointer }
enum ModelPlace: Sendable { case thisMac, iPhone, hosted }

protocol SkymacModel: Sendable {
    var card: ModelCard { get }
    /// Opens a session. It may be one question or a long, stateful run.
    func open(_ job: ModelJob, goal: String) async throws -> any ModelSession
}
protocol ModelSession: Sendable {
    func observe(_ screen: Observation) async throws      // call again as the screen changes
    var output: AsyncThrowingStream<ModelOutput, Error> { get }
    func close() async
}
enum ModelOutput: Sendable {
    case scores([ElementID: Double])   // probabilities, for route, choose and judge
    case propose(ProposedAction)       // element, point, or a short pointer path
    case text(String)
    case done(String)
}
```

This is a sketch, not final code. Three things in it matter:

- **Sessions keep state.** Screens can keep arriving while the model runs, so a streaming or recurrent model
  fits as well as a question-and-answer one.
- **Models only propose.** Every output goes through the same gate as Claude's. An experimental model cannot
  click anything the rules would stop.
- **Two ways in.** Swift code in the app, or a separate local process speaking the same messages as JSON over a
  private socket. The second lets you run it from Python while it changes daily.

### Testing and training data

- **Bench.** Extend Skyfall's `SkyfallTaskBench` (simulated apps) so every brain runs the same tasks and
  reports success, time and wrong clicks. Compare yours with Gemma and Claude before giving it a job.
- **Shadow mode.** Your model sees the same screens and its proposals are logged but never run, next to
  what was actually done.
- **Recorder.** Off by default, local only, with password fields blanked and a list of excluded apps. It
  saves screen, elements, request, action and result, plus **who chose the action**.

That last field matters. Before training on steps Claude chose, check Anthropic's terms, which limit using
Claude's output to build competing models. Steps you did yourself do not have that problem.
