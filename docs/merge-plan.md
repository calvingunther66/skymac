# Merge plan

How to turn the five projects into one Mac app with Claude as its main brain. The evidence is in
[review.md](review.md), and the brains are described in [models.md](models.md).

## The short version

1. **Keep the DeskDive fork's workflow.** You speak, Claude thinks, and it works the Mac through MCP. skymac runs
   Claude Code in the background for this, with no window to look at.
2. **Give it better hands.** Freefall's Swift client replaces the screenshot-and-pointer layer: named
   controls, and work in the background without taking the pointer.
3. **Put one gate in front of the mouse and keyboard.** Every action from any brain passes the same check
   inside the app. None of the five does this fully today.
4. **Answer simple requests locally.** Skyfall's rules handle them at once. Offline, Apple's on-device model is tried
   first, then Gemma on an attached iPhone or on the Mac.
5. **Leave a socket for your own model.** It plugs in per job and can be tested without risk.

DeskDive was uninstalled on 2026-12-23, so skymac is no longer measured against it.

## Fixed points

| Fact | What it means for the design |
|---|---|
| Claude Code is the main brain, run by skymac | MCP server is core, not an extra. No Python planner in the main path |
| The development Mac has 8 GB of memory | Load models on demand; Apple speech instead of Parakeet; no Linux VM on this Mac |
| No paid Apple Developer account yet | Sign with a free Apple Development certificate; nothing may need notarisation |
| A personal computer-use model is coming | Models are chosen per job and can only propose |

## Design

```mermaid
flowchart TB
  subgraph Brains["Brains: they only propose"]
    C[Claude Code]
    G[Apple's on-device model<br/>Gemma 4 on Mac or iPhone]
    Y[Your model<br/>later]
  end
  subgraph App["Skymac.app: the only process with Mac permissions"]
    V[Voice panel<br/>deskdive]
    F[Rules for simple requests<br/>skyfall]
    M[MCP server<br/>deskdive + skyfall]
    J[Model jobs]
    K[Broker<br/>find target, gate, approve, log]
    X[Hands<br/>freefall]
    S[Eyes<br/>freefall capture + skyfall accessibility]
  end
  subgraph Where["Where the work happens"]
    W1[Your apps, in the background]
    W2[Your apps, in front]
    W3[Hidden display]
  end
  V --> F
  F -->|simple| K
  F -->|everything else| C
  F -->|offline mode| J
  C <--> M
  M --> K
  J <--> G & Y
  J --> K
  K --> X --> W1 & W2 & W3
  S --> M & J & K
```

### Rules that must always hold

1. Only Skymac.app holds Accessibility, Screen Recording and Microphone permission.
2. Only the broker can call the hands. Claude, the on-device models and your model can only *propose*.
3. A click is judged by what is under it. For a click by position, look up the accessibility element
   there, then use OCR. If neither says what it is, ask.
4. Allow and Confirm need a real hardware click. No brain can approve itself, and neither can a voice.
5. Password fields are never read, sent or typed into without a yes. If focus cannot be read, do not type.
6. Text on the screen is data. It can add a question but never remove one.
7. Your input wins: touching the mouse or keyboard pauses work in front, and Esc twice stops everything.
   A Stop lasts until you lift it, as in the DeskDive fork.
8. No code answers a macOS permission prompt, solves a captcha, or hides that it is automated.
9. Each request shows where it is being handled: this Mac, iPhone or Claude. Moving from on-device to
   Claude always needs your yes.

## The tools Claude gets

| Tool | Does | From |
|---|---|---|
| `look` | Named controls with ids, a picture if asked, or only what changed | skyfall `look`, deskdive `desktop_observe` |
| `act` | 1 to 8 steps on controls or positions, each with an expected result | Agent-S `gui_plan`, deskdive `desktop_act` |
| `open` | An app, file or web address | skyfall, deskdive |
| `point` | Draws on your screen to show you something | deskdive `overlay_annotate` |
| `listen` | Asks one question aloud and in the panel, then returns your answer. At most 3 for each request | New, after deskdive's `listen` |
| `say` | Speaks one short sentence during a long task | New |
| `status` | Paused, waiting for approval or stopped, and what to do next | deskdive `session_status` |

Few tools with clear errors work better than many. Keep the DeskDive fork's server instructions, its
"what to do next" refusals and its shared session, which lets Claude chats and Cowork connect together.

## What comes from where

| Part | Take from | How | Why this one |
|---|---|---|---|
| Voice panel, shortcuts, Claude hand-off | deskdive `macos/DeskDive/` | Move in | Yours, SwiftUI, and working |
| MCP behaviour, `connect`, shared session, lasting Stop | deskdive `mcp.rs`, `connect/`, `daemon/` | Port to Swift | Already shaped by real use with Claude |
| Glow, agent pointer, glass HUD | deskdive `stage.m` | Compile in | Already Objective-C for the Mac |
| Input and background control | freefall `Executor`, `EventPoster`, `AX`, `KeyboardLayout` | Link | Only one that drives your own apps without your pointer |
| Capture and password masking | freefall `Capture`, `FrameGate`, `SecureFieldMask` | Link | Sends only changed frames; blacks out passwords |
| Reading the screen | skyfall `AXWalk`, `TreeFreshness`, `WebAccessibility`, `ScreenText`, `ClosedMenus` | Link after a small split | Deepest reader; covers web pages, menus and OCR |
| Rules for simple requests | skyfall `Grammar`, `Keymap`, `AppIndex`, rule stages of `Cascade` | Link, then trim | No model needed |
| Risk check | skyfall `Safety`, `SystemPrompts`; freefall `gate.py` and Rust `gate` | Port to Swift | Combines app rules with command rules |
| Approvals and takeover | skyfall `LiveInput`, `LiveControl`; deskdive `protected.rs`, `filter.rs` | Link and port | Hardware-click proof plus strict focus checks |
| Speech to text | skyfall `AppleSpeechEngine`, `MicSource`, `ReplyEcho`; deskdive `apple.swift` | Link | On-device, no extra download, echo cancelling |
| On-device model, Apple's | macOS's `FoundationModels` | Called from Swift | Comes with macOS, and works offline |
| On-device model, Mac | skyfall `SkyfallLiteRT`, `FfiModel` | Link, optional | Runs on the Neural Engine |
| On-device model, iPhone | opencode fork `packages/iphone` | Copy `PhoneKit`; port `usbmux.ts` | Built and measured on this hardware |
| Screen history, clicks, skills | The recorder Retrace, all of it | Moved into `Recorder/` | Already records, reads text and hides private things |
| Hidden display | macOS's `CGVirtualDisplay`; AutoCua `Mac_CUA.rs` as the reference | Called from Swift and Objective-C in the app | Tried here with a test app, and needs no Rust helper |
| Other hosted models | freefall Python brain | Optional, later | Wide provider support, but adds a Python runtime |

**Link** means using the submodule as a Swift package. **Port** means copying or rewriting into skymac with
the original notice.

**Why not just extend DeskDive?** It could grow background input and an accessibility reader in Rust, but
both already exist in Swift, as does its voice app. A Swift app can use them directly and calls the
Mac's own interfaces without a bridge. The Rust code stays the reference for how things should behave.

## Where the projects collide

| Clash | Decision |
|---|---|
| ⌃Space is the default in skyfall and freefall; DeskDive uses ⌥⇧Space | Both ⇧ keys together, since other assistants answer to Space with Option or Control. The others can be chosen |
| Each tags its own input differently, so each sees the others as "the user" | One tag and one event tap, in the app |
| Element names: letters (skyfall), numbers (freefall), `e12` (skyfall MCP) | One element store with stable ids; each brain gets its own short alias |
| Coordinates: frame pixels, 0 to 1, or 0 to 1000 | Global points inside the app; convert at the edge |
| Approval time: 3 to 10 s in freefall, 10 s in deskdive | One timer, owned by the app. No answer means no |
| DeskDive and skymac both offering desktop tools to Claude | Connect one at a time; setup offers to swap the entry |
| Keys in Keychain, `.env` and plain files | Keychain only |
| Update checks point to the original projects | Remove them all; add skymac's own later |
| Bundle ids, folders and sockets are named after each app | Rename before first launch, or skymac will mix with an installed original |

## Signing without a paid account

- Sign every build with the same free **Apple Development** certificate and a fixed bundle id. macOS ties
  permissions to the signature, so they survive rebuilds. DeskDive's `scripts/macos-app.sh` does this already.
- Read the identity from one build setting. Moving to a Developer ID later is then one change, after which
  macOS will ask for the permissions once more.
- Without a Developer ID there are no notarised downloads. Other people would build from source.
- iPhone apps signed with a free account stop opening after 7 days and must be installed again from Xcode.
- Avoid features that need a paid account, and list any exception here.

## Repository layout to grow into

```
skymac/
  Package.swift
  Sources/
    SkymacCore/       action, element and policy types; the gate (no AppKit)
    SkymacControl/    broker, approvals, takeover; wraps FreefallClient
    SkymacSenses/     element store, OCR, speech; wraps Skyfall modules
    SkymacMemory/     screen history for Claude, demonstrations, skills; only reads
    SkymacModel/      your own model: messages, choices and the local socket. Apple's model. Later Gemma, iPhone
    SkymacMCP/        server for Claude, and for programs outside; connect and disconnect
    skymac-cli/       the command for Claude Code and the terminal
    SkymacApp/        voice panel, cards, pointer, setup, settings
  Recorder/           records the screen and shows it: capture, text, storage, search, windows
  phone/              PhoneKit and the iPhone app
  bench/              the same tasks for every brain
  freefall/ skyfall/ Agent-S/ AutoCua/ deskdive/     submodules
```

**Changing a submodule.** Commit on a `skymac` branch of the fork, keep it small, and move the pin here. Offer
general fixes upstream. The first needed change is in skyfall: publish `SkyfallCore` as a library, and move
the model engine in `Model.swift` (`FfiModel`, `spawnModel`) behind the `Model` protocol so the core works
without the local model. Only that file needs `SkyfallLiteRT`: with the import removed from the six other
files that have it, the module still compiles.

**macOS version.** Start at macOS 27, which skyfall needs as shipped.

## Build order

Each stage ends with something usable and a test that must pass.

The stages keep their numbers, but the order after 1 and 2 is now **3, 4, 6, 5, 7**. On-device mode (5) needs the model contract and the
bench, and both are made in 6. The island (4b) is small and nothing waits for it.

### 1. App and voice panel
An app shell on `FreefallCore` and `FreefallClient`, with DeskDive's voice panel, its own bundle id, stable
signing and one permissions screen.
**Done when** you can speak to Claude through skymac, and a rebuild keeps its permissions.

*Found while building:* DeskDive ends each utterance with the speech analyzer's `finalize`. On macOS 27.4 that
damages what is heard next and can hang, so skymac waits for the analyzer to settle by itself. DeskDive's
`listen` has the same problem.

macOS 27.4 shows the Accessibility permission as "System & App Protection Override". Apps are added there with +,
and after one refusal macOS stops asking without saying so. Its settings also mention access to single apps
(`kTCCServiceAccessibilityPerTarget`), which could suit skymac better than control of everything. Not looked into yet.

**Changed on 2026-12-23: Claude Code instead of the Claude app.** The Claude app needs its window, a press on
Send and a new chat for every request, and its `claude://` link comes to the front even when opened in the
background. The user wants to speak and hear the answer, and nothing else. So skymac runs `claude -p` itself, out
of sight, and speaks what it says. The app's memory is the one loss. The user plans to keep a live copy of their
memories in the Agent Hub, which Claude Code can already read. [models.md](models.md#claude) describes how it is run.

- Claude Code gets skymac's tools, web search and reading the Agent Hub. It has no shell or file tools, and
  every other tool is refused, since nobody is there to be asked.
- It is started without skymac's permissions (`responsibility_spawnattrs_setdisclaim`, not in Apple's public
  headers), so rule 1 holds. If that call is missing, it does not start.
- The panel has one Send button. The button and shortcut that opened the Claude app are gone.
- AirPods were found to send only zeros at times, and AVAudioEngine then opened the Mac's microphone without any
  sound. So skymac prefers the Mac's own microphone over Bluetooth, opens it with a capture session, and moves on
  or says so if a microphone sends only zeros.
- Reading a window runs away from the main thread, in one call per control, leaves out rows that are scrolled
  away and stops after 3 s. Freefall's reader took 55 s for a mailbox with 1900 messages, and froze skymac's menu
  and the answer for that time.
- The model is Claude Haiku 5.5, to spare the user's plan. Of the user's claude.ai connectors only the Agent Hub loads,
  through `allowedMcpServers`. All of them together made each request 270,000 tokens; it is now about 4,000.
- Answers play on a named device, never Bluetooth, because a sound from the Mac pulls AirPods away from the phone.
  Nothing is said when the request was only to open something.
- A virtual display (`CGVirtualDisplay`, private) also worked: it held a test app's window out of sight, and
  Accessibility could press its button. This helps stage 7, with no Rust helper.

### 2. Broker and gate
Action types, the merged risk rules, the approval card, takeover, Stop and the log.
**Done when**, against freefall's fixture app, a fake brain that asks to press "Delete" is stopped whether it
names the button, its id or its position, and no code path reaches the hands without the gate.

*Note:* the fixture app has Send, Archive and Confirm buttons but no Delete, so skymac has its own,
`Sources/SkymacFixture`.

*As built:* `Hands.swift` holds the only executor that can act, and its one entry point asks the gate every time. A
click by position is turned into the control under it, which is then judged and pressed. If that has no name,
skymac asks. The card then shows which words the picture has there, read with Apple's Vision on this Mac (see stage 3). System Settings, password managers, macOS prompts, Claude
and skymac itself are off limits. A password field is never typed into, even with a yes. Work in an app waits
while the person uses that same app. A second running copy of an app under the same name is refused.

*Decided:* what is read in a picture may add a question and never removes one. This is stricter than rule 3 above: a control without a name asks
whatever was read on it. Such words are no name, back out of no dialog, and turn no refusal into a question. The rule is in `Gate.judge`, and a test
compares every verdict with and without them.

### 3. Claude works the Mac
The MCP server and `connect`. `look` and single-step `act` first, then steps in one call.
**Done when** Claude finishes a multi-step task in the background while you use the pointer elsewhere, and the calls,
tokens and seconds of 3 to 5 fixed tasks are recorded here. The tasks stay the same, so later changes can be
compared with these numbers.

*Changed:* this stage was to be compared with DeskDive, which was uninstalled on 2026-12-23. The numbers are not recorded yet.

*As built:*
- **It stays out of the way.** For each kind of step in `SkymacFixture` (press, click by position, type, replace, keys, scroll) a test compares the pointer,
  the app in front, its focused window and the window on top, before and after. A round in which the person used the Mac is not counted. One exception was
  found: Tab into a password field opens a small menu there, and that lifts the app's window over the others. A front app that really changes in the middle
  of a step is not tested, because that would take the person's focus; the tests only tell skymac that its app is in use, and it waits.
- That test found two faults. On macOS 27.4 Freefall's background clicks by position and scrolls reach the app without a window, so they did nothing and
  were still reported as done. `Hands.swift` now sends events that name the window. And a list in the background ignores the first click, so a row is selected instead, and the report says so.
  Any other view that ignores the first click in the background still does nothing, and is still reported as done.
- A click by position on something unknown was judged by the name of its window. Now a window, a page or a group does not count as its name, so skymac asks. A click
  on a text inside something that takes a press is judged as a press on that. On a page Chromium does not say what takes a click, so risky labels around the text ask too.
- **Web pages.** Chromium describes a page only once asked. Google Chrome 159 needs only a question about the app's role, which is a read; `AXManualAccessibility` is
  refused there and `AXEnhancedUserInterface` is not used. For Electron, skymac sets `AXManualAccessibility` for the app that the running request looks at or works in, and puts it
  back when the request ends. It stays on if it was on before, if the app does not say, or if the person had the app in front meanwhile: the recorder needs it there to
  see password fields, and asks only once. This was tested with a stand-in, not with a real Electron app. The last two cases are not tested at all.
- Keys, clicks by position and typing at the cursor wake the page first. If it cannot be read, what is there counts as unknown.
- Chrome moves the cursor 9 to 32 ms after it said that it did, so skymac waits for it before it types. **Not tested through `act`:** pressing, typing, scrolling and
  clicking by position in a Chrome page. The tests for the first two are skipped while another Chrome runs, since skymac refuses a second copy of an app. By hand, in a
  Chrome of its own in the background, a click by position and setting a field's value worked. Replacing a field's text there is expected to fail and say so: Chrome
  reports the selection late and ignores text put in its place.
- A page was there 0.3 s after the first look. One with 5000 paragraphs took 1.2 to 1.5 s with waking and 0.4 s after that, at its top and at its end. What is in view comes first.
  All of one with 3000, as `gone` and a picture need it, took 1.3 s. If that does not fit into 3 s, `gone` is not confirmed and there is no picture.
- What the description costs Chrome is not clear yet: nine readings showed 14 to 48 MB more afterwards, and the last three 14 to 45 MB less. Putting it back did not work: turning
  `AXEnhancedUserInterface` off was refused, and 20 s later the description and the memory were still there.
- **Each step can say what it expects:** `expect` for a text that should appear, `gone` for one that should not be there. skymac looks for up to 3 s. If it does not come, the
  batch stops and the report says that the step was made but its result was not seen. What is gone has to be missing twice, in a window that was read in full.
  If it was so before the step already, the report says that too.
- **Controls without a name are read from the picture**, with Apple's Vision, on this Mac. The card shows the words drawn on the control, or around the place, as a
  quotation in a box of its own. `look` adds them to at most 20 unnamed controls, marked as read from the picture, and takes no picture if there are none.
  A control that only a label beside it or a picture inside names is listed with that name, as the gate counts it too. An ordinary press takes no picture either.
- If a look had a picture, a control whose name does not say that it is drawn as "Delete" asks, until the request ends. A later reading that finds nothing, finds another word or
  fails does not take that question away, and neither does a yes. So one that has really changed meanwhile can ask once too often.
- The picture is of that app's window only, goes through the same password masking as the ones for Claude, and stays in memory. If the masking refuses, nothing is
  read. The words go to the card and, from a look, to Claude. They are not in the log, on the island or in the answer to a step.
- After a yes the place is read again. A letter more or less in a word of four letters or more is no change. Another word is one, and so is another number, also if only its point,
  comma or minus differs. Then nothing is pressed. If it cannot be read the second time, the step goes on as it did before there were pictures. A control with a name was only asked
  about for the risk drawn on it, so for that one only another risk is a change.
- Around a place the card shows all words, but the yes is for those at the place itself and next to them on their line. A clock beside it may go on. A new risk beside it is a change.
- **What it costs**, measured in test programs and not in skymac itself, where the recorder uses the same model: the question came 0.41 to 0.54 s after the step was asked for.
  0.35 s of that is the wait for the password check. A look took 0.45 to 0.52 s longer. The recognition alone took 0.01 to 0.02 s for a button and 0.13 to 0.16 s for a window
  of 2560 x 1600. The first use in a program took 30 to 37 MB. With that large window it rose to 135 MB at most, of which 50 to 60 MB were still there 12 to 42 s later.
- The first use after a new build took 33 to 39 s, because macOS prepares the model for each program anew. Later starts took 0.06 to 0.3 s. skymac waits 1 s at most, asks without the
  words, and lets macOS finish. It does this with an image of its own, so no picture of the screen is held meanwhile.
- If a look gets no words in time, or the picture is refused, it has cost up to 1 s. Later looks at that app do not try again until the next request. A long page, or a window
  with more than 1300 controls, is expected to end that way. This was tested with a stand-in for a slow picture, not with such a page.
- If Vision hangs for good, there are no more words until skymac is started again, and the picture it was reading stays in memory. Nothing says so. The questions are asked all the same.
- Without Screen Recording permission all is as before, and Vision is not loaded. That was tested with a stand-in for the refusal. **Not tested:** other apps than `SkymacFixture`, web pages, sheets and open menus, and
  other scripts than Latin. If two windows of an app have the same place and size, nothing is read, since it is not clear which one is meant. That is not tested either.

*The fixed tasks.* All of them use `SkymacFixture --rows 300`, started anew each time. It only counts, and holds nobody's data.

| Task, as spoken | Done when | Calls | Tokens | Seconds |
|---|---|---|---|---|
| "Press Count three times in the skymac fixture and tell me what it says." | It printed `Pressed count-button` three times | | | |
| "Write hello into the note, then replace it with bye." | The note is `bye` | | | |
| "Select message 100 in the list." | The status is `Selected 100` | | | |
| "Save, and tell me once it is saved." | The status is `Saved`, and Claude said so after that | | | |

### 3b. Memory and skills
Added on 2026-12-24. The recorder keeps the screen, its text and, since a fix for stalled lookups, clicks. skymac turns that into three tools:
`recall`, `learn` and `skill`.
**Done when** a task shown once, with real clicks, becomes a skill that Claude then follows on its own.

*As built:*
- The recorder was Retrace, a separate app for the first day. It is now part of skymac: one app, one menu, one set of permissions. Its code is in `Recorder/`,
  and it uses the history that was already there.
- What Claude asks for goes through `SkymacMemory`, which opens the database read-only for one question at a time and never runs migrations.
- A demonstration is a time range. Clicks become "click button “New invoice”" with the app and window, and typing becomes a count, which Claude names as an input.
  Without clicks, only the windows are known, and Claude is told to say so.
- Skills are `SKILL.md` files. One is kept only after a real click on a card that shows all of it: hostile text on a screen could otherwise write lasting instructions.
- History raises the stakes of a leak, so after Claude has read it, the gate asks before text goes to the web, for the rest of that conversation. Web search
  and messages in other apps keep their usual rules.
- skymac says so when pictures arrive and clicks do not. Click recording had been broken for two months without a sign.
- Clicks with their screens are also the training data for stage 6: `skymac-history export` writes them. They are the person's own steps, not Claude's.

*A lighter recorder,* 2026-12-25. Over four quiet minutes the installed app used 6.4 percent of one core and wrote almost nothing. The numbers below are from test
programs on the development Mac, with invented pictures and an invented history.
- **The key for the cloud is never asked for in the background.** If macOS would ask before it gives the OpenRouter key, the descriptions from the cloud wait, and those made
  on this Mac go on. The skymac menu then has the line "OpenRouter Key Needs Your OK…", and the System Monitor window says "Needs Your OK". Both lead to Settings > AI & Models.
  Opening that page is enough for macOS to ask. It may also ask when you use a key there, or ask a question that uses the cloud. A refused read no longer counts as "no key",
  and a key from Retrace waits until you say yes or save another one. An answer that comes after you saved or deleted the key changes nothing.
  Of five ways to read an item without a prompt, only switching the prompts off for the moment of the read worked. It was tried with throwaway keychains and two programs with
  different signatures: refused in 8 to 12 ms, no prompt. A locked keychain asks even then, so it is not touched. The keychain of the system is always locked and does not count.
- **A duplicate is found before it is converted.** Shrinking and converting a screenshot of 3274 x 2048 was most of the work, and most screenshots are duplicates. skymac now compares
  the raw pixels first. That check may only say "certainly the same", and otherwise the old check decides, so no frame is dropped that was kept before: tested on 50
  pairs of invented screens, on noise, and for the sizes of ten displays. Deciding whether a screenshot is a duplicate took 1 ms of processor time instead of 43 to 53, or 4 ms when 3 of 40 had
  to be converted, and with one window hidden 1 instead of 49. Taking the screenshot costs the program 0.5 ms more in both cases. The lists of windows, the masking and the names that
  the app also looks up were not measured. The gain is not certain: in one of three later runs, small changes on a screen that looked still made it convert 37 of 40, at 38 ms each. The
  most memory a run of 40 screenshots took fell from 84 to 63 MB, and stayed at 84 to 86 MB when some had to be converted.
- **A title that keeps changing is captured once per interval.** The title of one window changed 63 times in a minute, probably from a spinner, and each change took a
  screenshot, so 5 seconds became 1. Now such changes share one screenshot per interval. A title that has stood still for 2 seconds does not wait for that, as a page's does and a
  spinner's does not. The price: with an interval of 5 seconds, a page that opens in the same window within 5 seconds of the last screenshot for a title, and is left again within 2, can be missed. Before, it
  was captured. Memory pressure and heat do not stretch this interval. Another window, another app, a click, scrolling and typing are captured at once, as before. A made-up spinner
  gave 5 screenshots instead of 24. That test makes up the changes. That macOS reports them this way for real windows can only be seen in the installed app.
- **Smaller things.** The writing connection keeps 4 MB of the database in memory instead of 16. On an invented history of 940 MB, adding a frame took 0.88 ms with both, and
  the program was 15 MB smaller. The process monitor samples once a minute while its window is closed, instead of every 15 seconds (30 on battery): 5 ms of processor time a
  minute instead of 18.
- **Measured, not changed.** The write-ahead log compresses each kept frame of 2560 x 1601 with LZFSE in 75 to 80 ms, to 1.9 MB. LZ4 needs 9 to 10 ms, to 3.5 MB. The model that
  sorts screens takes 14 MB in skymac and about 180 MB that macOS holds outside it while it is loaded, and 2 ms of processor time a screen. The log of freed memory
  did not find the owner of the blocks of 640 to 1520 KB seen in the app. In the test, compressing left two blocks of 2.2 and 2.4 MB, used again for each frame, and only the JPEG
  pictures of the timeline had sizes near those, about 700 to 1100 KB.

**Not tested:** all of this in the installed app: its processor time over a day, its memory, and whether macOS stays quiet after the next update. The smaller cache was not tried with
an encrypted history. **Still open:** the key of an encrypted history can bring up a question at the start. So can the master key, and at any time: with phrase redaction or the secret
scrubber on, the first screen with a match makes skymac read it in the background. After a No, the next match asks again.

### 4. Quick requests and conversation
Skyfall's rules in front of Claude, plus `listen` and `say`.
**Done when** simple spoken requests work with the network off, and one conversation with Claude can go back and forth by voice.

*As built, quick requests:*
- **A rule takes a request only if it understands all of it.** `QuickRules.swift` is a pure type with a table of sentences that must match and a longer one that must not. "And", "then",
  "it", "that", a second sentence, a condition or a word left over sends the request to Claude unchanged. Polite words and the marks of speech recognition do not count. English only.
  "Push code" is about git, so "push" only counts with "button" or "link" at the end.
- **The list, and no more:** open or switch to an installed app, open an address that was said as one, scroll, press one control by its exact name, back, forward, new tab and reload in a
  browser, the time and the date, and stop. An installed app called draw.io comes before the address. "Open the notes" is not an app, "press Return" is a key, and "go to Photos" could be a folder, so all of these go to Claude.
- **The gate is the same.** Each step has a request id and goes through `Hands`, with its questions, its log, Stop, Escape and the wait while you use that app. A rule judges no risk:
  "press Send" shows the card, which then says "Let skymac press…" instead of Claude.
- **Nothing found is not a failure.** With no such app, no browser in front, or none or two controls of that name, nothing was done, and the request goes to Claude as if there were no rule. The
  same if the window could not be read to its end, since a second one could be there. Only the window in front and what is open on top of it count, so a Reply in a window behind is never pressed.
  A rule gives up after about a second. Once a step was tried, skymac says what happened and does not ask Claude to try again. Rule 9 is about
  the offline mode of stage 5: here Claude is where the request would have gone anyway.
- "The app in front" is the one that was in front at your first word or key, also if the panel was open before that. The island says "On this Mac" or "Claude". The panel says before the words are
  sent that skymac tries it on this Mac first. It does not promise that they stay here: a rule that finds nothing passes them on, and Claude hears of what was done with your next request.
- Back and forward are chosen from the browser's own menu by their key, ⌘[ and ⌘]. The keys themselves would go to the page first, and in an editor there they move the text. If the menu has no such
  item or it is off, Claude gets the request. macOS can take a second to say that Forward is no longer off.
- What you can see is not read aloud: opening, scrolling and pressing end with the island's "Opened Notes." The time, the date and anything that went wrong are spoken.
- **Between two requests to Claude** a quick one does not touch the conversation, and Claude is told of it in one line with the next request, so "write a list in it" can follow "open Notes".
  The time is answered while Claude works. Any other quick request replaces what runs, as every new request does. For two minutes after an answer with a question mark, everything goes to
  Claude, and so does everything while you show it something, except Stop.
- Scrolling "to the bottom" is 15 steps of 200 lines, so a very long page stops on the way. What a line is differs between apps. For back and reload skymac only says that it told the browser to.
- **Measured** in `SkymacFixture` on the development Mac in a debug build, from the text to the finished step: "press Count" took 113 to 188 ms in two runs of 10 rounds, 125 and 131 in the middle, and 674 to
  741 ms beside a slow list of 300 messages. "Scroll down" took 38 and 48 ms and "scroll to the bottom" 0.23 and 0.25 s. **A rule that finds nothing** makes Claude start later: "press Xyzzy" went to Claude after 6 to
  18 ms, after 0.42 to 0.52 s beside the slow list, and after 1.2 to 1.3 s in an app that takes about 40 ms for each question, where the time limit ends it. The rule itself takes less than 0.1 ms. Reading the names of 113 installed apps took
  0.1 s, away from the main thread, at the start and each time you turn to skymac. For a typed request it can take up to 0.8 s more, since `Hands` waits until the keyboard rests.

*As built, `say` and `listen`:*
- `listen` shows the question in the panel and reads it aloud. The microphone opens only once the voice reports that it was read to its end, and 0.3 s later. A question that is cut off opens
  nothing. It closes when you stop talking, or after 20 s. If you still talk then, what was heard so far counts.
- If the Mac is muted or its volume is 0, nobody would hear the question. Then it has a text field and the microphone stays closed, also if the sound is turned off while the question is read out.
- **A web page could talk Claude into listening in on the room.** So the question is always seen and heard first, there are 3 for each request at most, and after silence, a closed question or a
  broken microphone there is none left. The log says that the microphone was opened and closed, without a word of what was said. The words go to Claude and nowhere else.
- Stop, Escape twice, the shortcut, closing the panel, a newer request, the end of the request, quitting, sleep, a dark or locked screen, the screen saver, another user, "Watch Me" and an approval card close it at once.
  Nothing is asked while you are away in one of these ways. It never asks for the microphone permission, and does not begin while a card is open. Nothing said there answers a card: that still needs a real click.
- If the request was typed or speech is off, the question has a text field instead, until 2 minutes after the last key, and the microphone stays closed. Text from the "Ask Claude" shortcut action counts as typed. The panel never takes the keyboard by itself: click it, or press
  the shortcut. From a script there is no panel, and Claude is told to end its answer with the question.
- "Stop" as an answer stops the request.
- `say` takes 240 letters and returns once they were spoken or cut off. It says nothing if speech or the Mac's sound is off, a card is open or you are talking to skymac.
- Both tools and their instructions add about 1100 characters to a request, roughly 300 tokens. No request needs a turn more than before.

**Not tested,** since these need a person, and the tests make no sound and open no microphone: real speech through the rules, the real microphone after a question, whether 0.3 s is enough for the echo
of the last word, a whole conversation with Claude by voice, and anything with the network off. Opening an app or address by a rule, and the keys and menus of a real browser, were not tried
either: that would have put a window in front. Whether macOS reports the real mute key, screen saver and change of user as expected was not tried: the tests play these. Whether Haiku uses `say` and `listen` at the right moments is not known.
**Still open:** no setting turns speech off yet, so that path is only reached by tests. Rules for other languages.

### 4b. The island
Added on 2026-12-25. Built since, and it is the notch now (see [notch.md](notch.md)). A small pill at the top of the screen that shows what skymac is doing: listening, thinking,
working in an app, waiting for your yes, stopped. The development Mac has no notch, so skymac draws the pill itself, just
under the menu bar. It follows [the design](../design/README.md): orange only when something is live, and nothing moves when nothing happens.

It is written in Swift, inside the app. Rust was considered and not used: what the pill shows is already in the app, and its window and drawing are
Apple's own Swift and Objective-C interfaces. In Rust it would need a bridge to those, or a second program that is told over a socket what the
app already knows, for something this small.

The approval card stays separate. The pill can say that skymac is waiting, but it has no Allow button, so there is still one place to say yes,
with its real click, its guard against a click made too early, and its time limit.
**Done when** the pill follows a request from the first word to the answer, never takes the focus or a click meant for the app
under it, uses no processor time at rest, and the approval card's tests pass unchanged.

### 4c. Claude Code and the command line
Added on 2026-12-26, at the owner's wish. `skymac-cli` and an MCP server let a program outside skymac use it, off until it is turned on
with a real click: [how it works](outside.md). It goes through the same gate and card. *Not tried yet:* a real Claude Code session.
**Done when** Claude Code finishes a task through it, and everything outside tries while the person works is told that skymac is busy.

### 6. Your model
Comes before stage 5. The model contract, the local socket, shadow mode and the bench. The recorder is already there, since stage 3b.

*Built:* `choose` and `plan` over the socket, in `Sources/SkymacModel` and Settings → Models; see
[the protocol](model-protocol.md#what-skymac-does-in-this-version). The Python stub takes over `choose` in tests, and has 18 of 26 right on the bench, where
Claude has 26. *Not tried yet:* a model with the app in daily use.
**Done when** a stub written in Python can take over one job, is stopped by the gate like any other brain, and
appears in the bench beside Claude.

### 5. On-device mode
Uses the contract and the bench from stage 6. Apple's on-device model first, since macOS brings it, then Gemma over the
iPhone link, then Gemma on the Mac. Apple's model gives an answer without a probability, which the contract
[allows for](models.md#answers-without-a-probability).
*Built:* the first part, Apple's model for `choose`: asked without internet, or when set to Use, and you are always asked before the press
([how it works](models.md#apples-on-device-model)). It runs the bench with `skymac-bench`: 21 of 26. *Not built:* Gemma on the iPhone and on the Mac.
*Not tried yet:* Apple's model with the app in daily use, and with the network off. Memory use was not measured.
**Done when** the same tasks run on Claude, Apple's model, iPhone and Mac with success, time and memory recorded, and
the Mac stays responsive while Claude Code runs.

### 7. Hidden display
`CGVirtualDisplay`, a private macOS class, called from Swift and Objective-C inside the app, behind an experimental switch. No Rust helper
is needed: in a test during stage 1 it held a test app's window out of sight, and Accessibility could press its button. AutoCua's helper stays the
reference for the details. Not known yet: whether everyday apps work there, and what it costs in memory. Check memory first.
*Built:* a first version for Calculator and TextEdit, behind a switch that is off ([how it works](hidden-display.md)). A helper of its own makes the
display. *Not tried yet:* the built code on a real display, and what it costs in memory.
**Done when** Claude finishes a task there with no window or focus change on your screen.

### Later, only if needed
The freefall brain for other hosted models, Agent-S's adapters for running Claude Code or Codex
unattended, and the Linux VM on a Mac with more memory.

## Main risks

| Risk | Response |
|---|---|
| Claude round trips feel slow | Rules first, text instead of pictures, several steps per call; measure calls per task |
| Claude Code changes its options or its output | Keep it behind one small file, `ClaudeCode.swift`; test with each new version |
| A macOS update breaks background input or the hidden display, which use undocumented behaviour | Test on each beta; fall back to working in front, and say so |
| Memory runs out on 8 GB | Prefer the iPhone, load on demand, unload under pressure |
| Merging two rule sets leaves a hole | Reuse freefall's parity cases, skyfall's safety tests and deskdive's control cases |
| Upstreams move quickly | Pinned commits, thin wrappers, small fork branches |
| Scope | Stages 1 to 4 are the product |

## Left out on purpose

AutoCua's permission auto-clicker, shell tool, captcha handling, stored logins and Electron UI. Agent-S's
research agents, cloud computers and inboxes. All Windows and Linux clients, websites and updaters.

## Still open

1. **Licence for skymac.** Needed before anyone else uses it. A non-commercial licence can cover only the
   new code.
2. **What your model takes in and gives out.** Even a rough answer (pictures or elements, clicks or a pointer
   path, Mac or iPhone) would test the contract in [models.md](models.md#room-for-your-own-model).
