# Review of the five projects

Reviewed 23 December 2026, at the commits pinned in this repository.

**How.** The code was read, not run: one full pass per project, then a second look at the claims
that matter most for the merge. Line counts are approximate and test counts come from searching for
test declarations. No project's test suite was run and no app was launched. Two build experiments
were run; see [What was tested](#what-was-tested). Benchmark numbers are the authors' own.

## At a glance

| | freefall | skyfall | Agent-S (Mac app) | AutoCua | deskdive |
|---|---|---|---|---|---|
| Form | Swift app + Python "brain" | One Swift app | Swift chat app running other agents | Electron + Python + Rust | One Rust binary + small Swift voice app |
| Minimum macOS | 14 | 27 | 14 | not stated (Electron needs 13) | 11 (voice app: 26) |
| Reads the screen with | Live capture + accessibility | Accessibility first, then OCR and vision | Accessibility, front window | Accessibility + OCR | Screenshots only |
| Works without your pointer | **Yes** (background mode) | No | No | **Yes** (Agent screen) | No |
| Planner | Any model, streamed line by line | Local Gemma only | Claude Code, Codex, DeepSeek | 12 providers | Any model in five swappable roles, or the Claude app over MCP |
| Fully on-device option | Yes, with Ollama and similar | **Always** | Yes, with Ollama | Yes, with Ollama | Yes, with Ollama and similar |
| Voice | Push to talk, live duplex | Hands-free, wake phrase, push to talk | None | None | Wake phrase, hotkey, live |
| Risk check before acting | Yes, but in the Python side | **Yes, in the app** | Yes, but approves whole shell commands | **None in code** | Yes, with a gap for clicks by position |
| MCP | Server | Server | Client | None | Server, with setup for the Claude app and Claude Code |
| Test declarations | ~1,040 Swift and Rust, plus pytest | ~800 | ~610 | None automated | ~1,700 |

## freefall: the best base

A Swift menu-bar app streams changed screen frames and audio to a local Python process over a
documented WebSocket protocol. The planner writes one command per line, and each line is
safety-checked and run as it arrives.

**Worth taking**
- **Background control.** `Executor.swift` and `EventPoster.swift` try accessibility actions first,
  then post events straight to the target app, so your pointer stays put.
- **A clean split.** `FreefallCore` (about 9,000 lines) is plain logic. `FreefallClient` holds
  capture, input and overlays. Neither needs the Python side.
- **A real protocol.** `protocol/freefall-protocol.v1.json` is a schema checked by tests in Swift,
  Python and Rust. Unknown fields are rejected.
- **Password care.** The focused password field is blacked out before a frame leaves the Mac.
- **Stale-target checks.** A command based on an old frame is dropped if that area has changed.

**Problems**
- The risk check lives in Python (`src/freefall/safety/gate.py`). The Swift side checks mode, stale
  targets and password fields, but never checks that a risk check happened. A different brain without
  one could press Send or Pay.
- No OCR, wake word or echo cancellation found.
- Speech-to-text goes to OpenAI by default. On-device options exist.
- Default builds are ad-hoc signed, so macOS permissions are lost on every rebuild.

## skyfall: the best judgement and voice

One Swift process. Requests go through a cascade: instant rules, a router, then a fine-tuned local
Gemma model that scores each on-screen element, then OCR and vision. No hosted model is ever used.

**Worth taking**
- **Fast local decisions.** Common requests need no model at all.
- **Accessibility reading.** Time-limited tree walks, a cache cleared by app notifications, closed-menu
  commands, and support for Chromium and Electron pages.
- **The strongest confirmation rules.** Allow and Confirm need a real, recent click from physical
  hardware. It refuses to act while macOS shows a password or permission prompt. Agents connected by
  MCP get stricter rules that cannot be switched off.
- **On-device voice.** Parakeet or Apple speech, voice detection, echo cancellation, and planning that
  starts before you finish the sentence.

**Problems**
- Foreground only: the target app must be in front, and your own requests move the real pointer.
- The planner contract expects calibrated probabilities, which most chat APIs do not provide.
- `RealSession.swift` is 4,709 lines and mixes everything. Take its rules, not the file.
- The action log is plain text, on by default, and kept until you limit it.
- Bug: `HFTokenStore.delete()` in `ModelsLock.swift` calls `security remove-generic-password` and
  ignores the error. macOS has no such command (it is `delete-generic-password`), so a saved Hugging
  Face token stays in the Keychain. Worth reporting upstream.

## Agent-S: the best sandbox and agent host

The repository is mostly research code (`gui_agents`, `agent_s4`). The useful part here is
`app/macos`: a chat app that runs Claude Code, Codex or DeepSeek on your Mac, in a Linux VM, or on a
cloud computer.

**Worth taking**
- **Linux VM sandbox** on Apple's Virtualization framework: checksum-pinned Debian image, save and
  restore, VPN-aware networking.
- **Coding-agent adapters** for Claude Code, Codex and DeepSeek.
- **`gui_plan`** (in `MacAgent.swift`): 1 to 8 steps against exactly named controls, each with an
  expected result, stopping at the first mismatch. About 120 lines and the best small idea in the set.
- **MCP client** with a per-agent tool allowlist (`CustomMCP.swift`).

**Problems**
- No voice and no input or capture engine of its own. Mac control uses a separately installed npm
  package, simulang (MIT).
- What you approve is an arbitrary shell command. "Approve for this task" waves through all later ones.
- The research agent `gui_agents/s3` runs model-written Python with `exec` and no prompt. Do not use it.
- Two very large files, `AppModel.swift` (3,409 lines) and `AgentSession.swift` (2,592), hold it together.

## AutoCua: one outstanding part

Electron and Flask around a Python and Rust agent. Most of its 106,000 lines of Rust are ports of the
Python that still depend on Python objects.

**Worth taking**
- **The Agent screen** (`AutoCua/agent_screen/mac/Mac_CUA.rs`, 4,748 lines): a hidden virtual display
  where the agent opens its own copies of apps. It uses only the Rust standard library and system
  frameworks, and talks over a simple pipe.
- **Its matching background input** in `AutoCua/mac/controller/service.py`.
- **Overlap checks and OCR merging** in `AutoCua/mac/tree/`, as algorithms to port.

**Do not take**
- **Permission auto-clicker** (`mac/controller/tool/shell.rs`): presses Allow on macOS permission
  prompts for you while a script runs.
- **Unapproved shell**: the only guard is a short list of blocked path fragments.
- **Captcha and bot-check evasion** in the browser agent.
- **Secrets in plain text**: API keys in `.env`, saved logins in `credentials.json`, and typed text in
  the logs.

**Problems with the good part**
- It uses private macOS interfaces that any update can break, and that I would expect to rule out the
  Mac App Store.
- It refuses Electron apps, and Chromium browsers start with a separate, signed-out profile.
- It is compiled on the user's Mac at run time. skymac must ship it prebuilt and signed.

## deskdive: the best workflow with Claude

A Rust program that is command line, background service, MCP server and overlay in one. This fork has
substantial macOS work on top, and it is the only one of the five that already works end to end with the
Claude app:

- **Speech in.** `DeskDive.app` transcribes on the Mac and opens your words in a Claude chat or a Claude
  Code session. `deskdive listen` feeds a running Claude Code session after "hey Claude".
- **Desktop control out.** `deskdive connect claude-desktop` gives Claude chats and Cowork six desktop tools
  over MCP. `--shared` lets several Claude sessions use one desktop session.
- **Learned from use.** Refusals tell the model what to do next, unchanged pictures are skipped, a Stop
  survives restarts, and only a person can lift it.

**Worth taking**
- **That whole workflow**: the voice panel and shortcuts (`macos/DeskDive/`, SwiftUI), the MCP behaviour
  (`src/mcp.rs`), and `connect`, which edits Claude's settings and keeps a backup.
- **The HUD look**: `src/overlay/macos/stage.m`.
- **Protected-input rules** (`src/desktop/macos/protected.rs`): typing is blocked when a password field
  has focus or focus cannot be read, and is re-checked for every character.
- **Takeover rules**: tells your input, its own and other programs' apart.
- **Its test cases** for control, as a specification for skymac's own tests.

**Problems**
- **Clicks by position are not judged by meaning.** In standard mode, `control/gate.rs` reviews click
  labels only when the target is described in words. For a point, the local check only asks whether it
  is on the screen and the frame is not blank. A click on "Send" or "Delete" can run without asking.
- Always moves the real pointer. No accessibility tree, so no element targets.
- Secrets are in a plain-text file, readable only by you.
- Offers no C interface, so linking it into a Swift app is significant work.

## What was tested

On macOS 27.4 (Apple silicon) with Swift 6.4:

1. **Skyfall and Freefall link together.** Copies of `SkyfallLiteRT`, `SkyfallCore`, `SkyfallVoice`,
   `SkyfallSession`, `FreefallCore` and `FreefallClient` built into one program, which started. This
   shows that they compile and link side by side, not that they work together.
2. **Freefall works as a local package in place.** A test package depending on `freefall/app` built and
   ran with no change to the submodule.
3. **What needs macOS 27.** `SkyfallCore` compiles for macOS 15. `SkyfallVoice` fails for 26 on one
   type, `AnalyzerInputConverter`. Skyfall's build settings say its bundled Neural Engine library also
   needs 27; that was not tested.

## Licences

All five allow modification and redistribution, for commercial use or not.

| Project | Licence | Keep when copying code |
|---|---|---|
| freefall | MIT | `LICENSE` |
| skyfall | MIT | `LICENSE`, `THIRD_PARTY_NOTICES.md` |
| AutoCua | MIT | `LICENSE`, and the relevant parts of its third-party files |
| Agent-S | Apache-2.0 | `LICENSE`, a note of what you changed, `ThirdPartyNotices.txt` |
| deskdive | MIT or Apache-2.0 | `LICENSE-MIT` or `LICENSE-APACHE`, `NOTICE`, `THIRD_PARTY_LICENSES/` |

skymac can carry a non-commercial licence for its own code. The parts taken from these projects stay
under their original terms.

**Watch for**
- Parakeet speech weights are CC-BY-4.0: credit is required.
- `UnifiedVoiceSession.swift` in skyfall is adapted from AuralKit (MIT), which its notices omit. Add it.
- Agent-S's DeepSeek bundle includes LGPL-3.0 libvips.
- AutoCua installs a GPL build of ffmpeg and, for iPhone control, the GPL-3.0 `pymobiledevice3`. The
  plan uses neither.
- This was a reading of licence files and notices, not a full audit of every dependency.
