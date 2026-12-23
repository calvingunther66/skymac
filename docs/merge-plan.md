# Merge plan

How to turn the five projects into one Mac app. The evidence behind these choices is in
[review.md](review.md).

## The short version

1. **Build on freefall's Swift client.** It already works in the background, has the cleanest module
   split, and builds as a local package without changes.
2. **Give the app the only key to the mouse and keyboard.** Every action, whoever asks for it, passes
   one risk check inside the app. None of the five does this fully today.
3. **Put skyfall in front of the big model.** Simple requests are answered by rules or a local model.
   Only the rest goes to the planner you choose.
4. **Add separate places to work.** Your own apps in the background, a hidden display (AutoCua), or a
   Linux VM (Agent-S).
5. **Port ideas, not whole apps.** Five apps in one bundle would mean five permission prompts, five
   overlays and five sets of rules.

## What "better than Skydive" means

Press reports describe Skydive as a cloud service that takes over the pointer in front of you, is
limited to certain plans and regions, and counts listening time against an allowance. I have not
used it. These are the goals that follow:

| Goal | How |
|---|---|
| You keep your pointer | Background control by default; hidden display for longer jobs |
| Nothing has to leave the Mac | On-device speech and decisions; a hosted planner is opt-in |
| Any model | freefall's providers, plus Claude Code and Codex as agents |
| Quick on simple requests | Rules first, local model second, planner last |
| One set of rules | One gate, one approval card, one log, one Stop |

## Design

```mermaid
flowchart TB
  subgraph Ask["Who can ask for an action"]
    V[Voice and text]
    B[Planner process<br/>freefall brain]
    M[MCP clients<br/>Claude Code, Codex]
    H[Hosted agents<br/>Agent-S adapters]
  end
  subgraph App["Skymac.app: the only process with Mac permissions"]
    F[Fast path<br/>skyfall rules + local model]
    K[Action broker<br/>resolve, gate, approve, log]
    X[Executor<br/>freefall]
    S[Screen reader<br/>freefall capture + skyfall accessibility]
    U[Bar, cards, cursor]
  end
  subgraph Where["Where the work happens"]
    W1[Your apps, in the background]
    W2[Your apps, in front]
    W3[Hidden display<br/>AutoCua helper]
    W4[Linux VM<br/>Agent-S]
  end
  V --> F
  F -->|known answer| K
  F -->|needs planning| B
  B --> K
  M --> K
  H --> K
  K <--> U
  K --> X
  X --> W1 & W2 & W3
  K --> W4
  S --> F & B & K
```

### Rules that must always hold

1. Only Skymac.app holds Accessibility, Screen Recording and Microphone permission.
2. Only the broker can call the executor. Planners, agents and MCP clients can only *propose*.
3. A click is judged by what is under it. For a click by position, look up the accessibility element at
   that point, then OCR. If neither says what it is, ask.
4. Allow and Confirm need a real hardware click. An agent can never approve itself.
5. Password fields are never read, sent or typed into without a yes. If focus cannot be read, do not type.
6. Text on the screen is data. It can add a question but never remove one.
7. Your input wins: touching the mouse or keyboard pauses work in front; Esc twice stops everything.
8. No code answers a macOS permission prompt, solves a captcha, or hides that it is automated.

Rules 2 and 3 close the two largest gaps in the review: freefall's client trusts its brain to have
checked, and deskdive does not judge clicks by position.

## What comes from where

| Part | Take from | How | Why this one |
|---|---|---|---|
| Input and background control | freefall `Executor`, `EventPoster`, `AX`, `KeyboardLayout` | Link | Only one that drives your own apps without your pointer |
| Capture and password masking | freefall `Capture`, `FrameGate`, `SecureFieldMask` | Link | Sends only changed frames; blacks out passwords |
| Reading the screen | skyfall `AXWalk`, `TreeFreshness`, `WebAccessibility`, `ScreenText`, `ClosedMenus` | Link after a small split | Deepest reader; covers web pages, menus and OCR |
| Fast path | skyfall `Grammar`, `Keymap`, `AppIndex`, rule stages of `Cascade` | Link, then trim | Answers common requests with no model |
| Local model | skyfall `SkyfallLiteRT`, `FfiModel` | Link, optional | Scores elements on the Neural Engine |
| Planner | freefall Python brain | Child process | Any model, streaming, works today |
| Risk check | skyfall `Safety`, `SystemPrompts`; freefall `gate.py` and Rust `gate` | Port to Swift | Combine skyfall's app rules with freefall's command rules |
| Approvals and takeover | skyfall `LiveInput`, `LiveControl`; deskdive `protected.rs`, `filter.rs` | Link and port | Hardware-click proof plus strict focus checks |
| Checked plans | Agent-S `gui_plan` | Port to Swift | Several steps per model call, each verified |
| Voice | skyfall `SkyfallVoice`, `MicSource`, `ReplyEcho` | Link | On-device, echo cancelling, early start |
| Live conversation | freefall live mode | Through the brain | Has duplex and barge-in |
| MCP server | skyfall `AgentLink`, `AgentRelay`, `AgentLimits` | Port | Per-app approval and stricter agent rules |
| MCP client | Agent-S `CustomMCP` | Port | Small, with tool allowlists |
| Coding agents | Agent-S `CodexAccount`, `DeepSeekTurn`, `ClaudeCommand` | Port | Working adapters for all three |
| Hidden display | AutoCua `Mac_CUA.rs` and its input code | Signed helper; input ported to Swift | Nothing else offers this |
| VM | Agent-S `VM/`, `Guest*.swift`, `SandboxNetworkRuntime/` | Port, late | Strongest isolation |
| Look | deskdive voice panel and HUD | Port | Already designed in this fork |

**Link** means using the submodule as a Swift package. **Port** means copying or rewriting into
skymac with the original notice.

## Where the projects collide

| Clash | Decision |
|---|---|
| ⌃Space is the default in skyfall and freefall, and reportedly in Skydive | Ask during setup; no silent default |
| Each tags its own input differently, so each sees the others as "the user" | One tag and one event tap, in the app |
| Element names: letters (skyfall), numbers (freefall), `e12` (skyfall MCP) | One element store with stable ids; each consumer gets its own short alias |
| Coordinates: frame pixels, 0 to 1, or 0 to 1000 | Global points inside the app; convert at the edge |
| Approval time: 3 to 10 s in the freefall app, 60 s in its brain, 10 s in deskdive | One timer, owned by the app. No answer means no |
| Three voice detectors, several speech engines | skyfall's pipeline; send the brain text, not audio, except in live mode |
| Port 8765 is used by freefall and deskdive's Dexter engine | Private Unix socket, or a random port with freefall's handshake |
| Keys in Keychain, `.env` and plain files | Keychain only |
| Update checks point to the original projects | Remove them all; add skymac's own later |
| Bundle ids, folders and sockets are named after each app | Rename before first launch, or skymac will mix with an installed original |

## Repository layout to grow into

```
skymac/
  Package.swift
  Sources/
    SkymacCore/       action, element and policy types; the gate (no AppKit)
    SkymacControl/    broker, approvals, takeover; wraps FreefallClient
    SkymacSenses/     element store, OCR, voice; wraps Skyfall modules
    SkymacAgents/     brain link, MCP server and client, agent adapters
    SkymacApp/        bar, cards, cursor, onboarding, settings
  helpers/screen/     hidden display helper (Rust, from AutoCua)
  brain/              launcher and settings for the freefall brain
  freefall/ skyfall/ Agent-S/ AutoCua/ deskdive/     submodules
```

**Changing a submodule.** Commit on a `skymac` branch of the fork, keep it small, and move the pin
here. Offer general fixes upstream. The first needed change is in skyfall: publish `SkyfallCore` as a
library, and move the model engine in `Model.swift` (`FfiModel`, `spawnModel`) behind the `Model`
protocol so the core works without the local model. Only that file needs `SkyfallLiteRT`: with the
import removed from the six other files that have it, the module still compiles.

**macOS version.** Start at macOS 27, which skyfall needs as shipped. The base supports macOS 14, so
this can be lowered later by making the local model and Apple speech optional.

## Build order

Each stage ends with something usable and a test that must pass.

### 1. One app, one identity
An app shell on `FreefallCore` and `FreefallClient`, with its own bundle id, a stable signing
identity and one permissions screen.
**Done when** a rebuild keeps its permissions and a dry run shows planned clicks without making any.

### 2. The broker and gate
Action types, the merged risk rules, the approval card, takeover, Stop and the log. No model yet.
**Done when**, against freefall's fixture app, a fake brain that asks to press "Delete" is stopped
whether it names the button, its number or its position, and no code path reaches the executor
without a decision from the gate.

### 3. The planner
Connect the freefall brain over protocol v1. Its own check stays on as a second opinion; the app decides.
**Done when** a typed multi-step task finishes in the background while you use the pointer elsewhere.

### 4. Voice and the fast path
Skyfall's voice, screen reader and rules. Then the optional local model.
**Done when** simple spoken requests work with the network off, and the time from end of speech to
action is measured and recorded.

### 5. Other agents
MCP server first, then the MCP client and the Claude Code and Codex adapters.
**Done when** an agent can finish a task through skymac and cannot approve its own risky step.

### 6. Hidden display
The AutoCua helper, prebuilt and signed, behind an experimental switch, with a viewer and a hand-back
button.
**Done when** a task finishes there without a window or focus change on your screen, and ending the
helper leaves nothing running.

### 7. Linux VM
Only if stages 5 and 6 leave a need for stronger isolation. It is the largest port and useful mainly
for untrusted code and web work.

### 8. Replace Python, if it is worth it
The brain adds a Python runtime to the app. freefall's Rust crates already cover command parsing and
part of the gate. Decide using start-up time, memory and download size from stage 3.

## Main risks

| Risk | Response |
|---|---|
| A macOS update breaks background input or the hidden display, which use undocumented behaviour | Test on each beta; fall back to working in front, and say so |
| Background input fails in some apps | Check the result after each action; keep a per-app list; offer to work in front |
| Merging two rule sets leaves a hole | Reuse freefall's parity cases, skyfall's safety tests and deskdive's control cases against the new gate |
| Upstreams move quickly | Pinned commits, thin wrappers, small fork branches |
| Skyfall uses nightly LiteRT builds and a fine-tuned model | Keep the local model optional and its files pinned by checksum |
| Scope | Stages 1 to 4 are the product. The rest is optional |

## Left out on purpose

AutoCua's permission auto-clicker, shell tool, captcha handling, stored logins and Electron UI.
Agent-S's research agents, cloud computers and inboxes. deskdive's Rust service as a linked library.
All Windows and Linux clients, websites and updaters.

## Decisions for you

1. **Licence for skymac.** Needed before anyone else uses it. A non-commercial licence can cover only
   the new code.
2. **Hosted models.** The plan makes them opt-in. Defaulting to one would be simpler and stronger, but
   sends screen images off the Mac.
3. **Signing.** An Apple Developer ID gives lasting permissions and notarised downloads. A local
   certificate is enough for one Mac.
