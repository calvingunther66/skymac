# Models in skymac

skymac separates the *hands* (reading the screen, acting, asking permission) from the *brain* (deciding
what to do). Brains are interchangeable. Claude is built. Apple's model and your own can do one job each so far, saying which control you mean.
Gemma, on the Mac or on the iPhone, is not built.

| Brain | Runs on | Used for | Knows you? |
|---|---|---|---|
| **Claude** (main) | Anthropic's servers, through Claude Code, which skymac runs in the background | Almost everything | Partly: your Agent Hub, your screen history and your skills, when it looks |
| **Apple's on-device model** | This Mac | Picking a control, without internet or when you choose | No |
| **Gemma 4 E2B on the Mac** | Neural Engine | Offline mode, for what Apple's model cannot do | No |
| **Gemma 4 on the iPhone** | iPhone GPU, over USB | Offline mode without using the Mac's memory | No |
| **Your own model** | Wherever it fits | Any job you train it for | Up to you |

Simple requests ("scroll down", "open Notes") will be matched by rules and need no model. Until stage 4 of
[merge-plan.md](merge-plan.md) they go to Claude as well.

## Claude

skymac starts Claude Code for each request, out of sight, and speaks its answer, unless you only asked to open
something. The code is in `Sources/SkymacApp/ClaudeCode.swift`.

```mermaid
sequenceDiagram
  participant You
  participant S as skymac
  participant C as Claude Code
  You->>S: speak
  S->>C: start claude -p with your words
  C->>S: look (MCP)
  C->>S: act: up to 8 checked steps (MCP)
  S->>You: approval card, if a step is risky
  S-->>C: result and what changed
  C-->>S: one or two sentences
  S-->>You: spoken answer
```

**Why Claude Code and not the Claude app.** The app needs its window, a press on Send and a new chat for every
request. With Claude Code you speak and hear the answer, and nothing else. The loss is the app's memory. Claude
Code can read the Agent Hub instead, where you plan to keep a live copy of your memories.

| | How it is now |
|---|---|
| Model | Claude Haiku 5.5, to spare your plan |
| Sign-in | Your own, in Claude Code. skymac has no key for it |
| Tools | skymac's own (`look`, `act`, `say`, `listen`, `recall`, `learn`, `skill`), web search, and reading the Agent Hub. No shell and no file tools. Anything else is refused, since nobody is there to be asked |
| Permissions | None of skymac's. It is a separate program, and what it does to the Mac goes through the gate |
| Instructions | skymac's own, plus the name and one-line description of each of your skills. No project's settings or instructions are read |
| Size of a request | About 4,000 tokens at the start. With all of your claude.ai connectors it was 270,000, so only the Agent Hub's loads |
| Conversation | A request within 10 minutes of the last one goes on with it |

Each call to Claude is a full round trip, so fewer and better calls matter more than faster clicks. That is why
`look` returns named controls as text and a picture only when asked, and why `act` takes several steps.

**Limits.** It needs the network and uses your Claude plan. The words of your request, and what Claude looks at, go to
Anthropic. Approvals stay on the Mac: a risky step waits for a real click on the card, and no answer means no.

## Apple's on-device model

macOS has a language model of its own, which apps reach through the `FoundationModels` framework. It is free, works
without a network and is not another download for skymac to manage. skymac uses it for one job: when you ask to press
something and no rule can tell which control you mean, it can say. The code is in `Sources/SkymacModel/AppleChooser.swift`.

- **When.** Settings → Models has Off, **Only without internet** (the standard) and Use. "Without internet" is what macOS's network monitor says. While it does not know yet, skymac counts the Mac as online.
- **Your own model comes first.** If one is set to Use, Apple's is not asked, also while yours is not connected.
- **Not for names.** If any control has exactly the name you said, it is not asked. It was poor at telling two of the same name apart: 1 of 4 on [the bench](../bench/README.md).
- **It only picks.** skymac **always asks you** before it presses what it picked, and presses only if the control is still as it was. It plans nothing, types nothing and answers no questions.
- **No answer goes to Claude.** An error, a refusal, more than 5 seconds, a list too long for its context or no model at all: the request goes to Claude as if there were no model. The list is never cut.
- **It keeps nothing.** One new session for each question, and no model work at rest or at launch.
- It is only there when Apple Intelligence is on and its model has been downloaded. If not, the page says why.
- It returns an answer and not a score for each control. See [answers without a probability](#answers-without-a-probability).

Without internet Claude cannot work, so what Apple's model cannot pick is not done. It has not been tried with the app in daily use, or with the network off.

The recorder also uses this model, for questions about your history: to improve the search, and to answer when its cloud model is not set up or fails
(`Recorder/Search/OnDevice/OnDeviceLanguageModel.swift`).

Apple also offers a larger model on its own servers, Private Cloud Compute. That is not on-device and is not part of offline mode.

## On-device Gemma

Like Apple's model, this is for privacy, for no network, or for no usage limits. It is much less capable than
Claude: good at "click Archive", poor at long tasks. skymac should say so, and offer to hand over to
Claude when it gets stuck, never doing that by itself.

### Which device

The development Mac has an A18 Pro and 8 GB of memory, shared with Claude Code, the recorder and everything else.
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
| `route` | Simple step, bigger task, or not for me? | Rules, then Apple's model, then Gemma |
| `choose` | Which element is meant? | Apple's model, then Gemma |
| `ground` | Where is this on the picture? | Claude |
| `plan` | What are the next steps? | Claude |
| `judge` | Did it work? Does this look risky? | Rules, then Apple's model, then Gemma |
| `answer` | What does the screen say? | Claude |
| `control` | Watch frames and steer continuously | **None yet: left open for yours** |

Settings pick a model per job, so yours can take over `ground` while Claude still plans.

```swift
struct ModelCard: Sendable {
    var id: String                 // "claude", "apple-on-device", "gemma-e2b-mac", "gemma-e2b-iphone", "mine"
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
    case scores([String: Double])      // a probability for each option, for route, choose and judge
    case pick(String)                  // one option and no probability, for the same jobs
    case propose(ProposedAction)       // one step, as in `act`, or a short pointer path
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

**What there is so far.** The messages for the second way are in [model-protocol.md](model-protocol.md), and a Python kit with two example models is in
[ml/model-kit](../ml/model-kit). skymac's side of the second way is built for two jobs, in `Sources/SkymacModel`: the socket, Settings → Models and
shadow mode. Your model can take over `choose`, and then you are always asked before the press. `plan` is only compared with Claude.
[What this version does](model-protocol.md#what-skymac-does-in-this-version). Not built: acting on proposed steps, pictures and frames, the other jobs, Swift code
in the app as a model, and a model on the iPhone. Apple's model is built beside this, for `choose` only and not over the socket ([above](#apples-on-device-model)).

### Answers without a probability

The Python kit, the bench and skymac work this way.

Skyfall's Gemma scores every option, so skymac can compare the best score with a limit. Claude and Apple's model only
name one option. So a `choose` or `route` answer **may come without a probability**, and nothing may depend on having one:

- A missing probability means "not known". It is never filled in with 1, or with a number the model made up in words.
- The options always include "none of these". An answer that is not one of the options counts as no answer.
- Without a probability there is no "sure enough" limit to pass. Rules can still check the answer, such as whether the name matches
  what you said. If nothing confirms it, skymac asks you.
- The gate never looks at a probability. A risky step asks, however sure the model is.
- Scores from a model in its own process are [treated like a pick](model-protocol.md#output) until the bench has set a limit for exactly that model.
- The bench compares such brains by right and wrong picks, since there is no limit to tune.

### Testing and training data

- **Bench.** Every brain runs the same tasks on simulated screens, and the bench reports success, time and wrong clicks. Compare yours
  with the others before giving it a job. The tasks for `choose` are in [bench/](../bench/README.md), and a model in Python can run them now, Claude
  too, and so can Apple's model. Longer tasks could extend Skyfall's `SkyfallTaskBench` (simulated apps).
- **Shadow mode.** Your model sees the same screens and its proposals are never run. skymac keeps only the kind of each step, and whether it was the
  same as what was actually done.
- **Recorder.** Off by default, local only, with password fields blanked and a list of excluded apps. It
  saves screen, elements, request, action and result, plus **who chose the action**.

That last field matters. Before training on steps Claude chose, check Anthropic's terms, which limit using
Claude's output to build competing models. Steps you did yourself do not have that problem.
