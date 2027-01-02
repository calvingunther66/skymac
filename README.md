# skymac

One Mac computer-use agent with a memory, built from five open-source alternatives to OpenAI Skydive and an
open-source screen recorder. You talk or type, Claude decides with everything it already knows about
you, and skymac does the work without taking your pointer away. Simple requests and an offline mode run on
your own devices.

**Status: stage 4 of 7, and the first part of stage 6.** You press the shortcut and speak. Claude Code (Haiku 5.5) does the task in the background
with skymac's tools, and skymac speaks the answer, unless you only asked to open something. It can tell you how a long task goes, and ask you a question on the way.
It asks with a card before anything is sent, deleted or paid for. Claude can
[ask once for a whole task](docs/consent.md), so that it needs no card for each step, or to open what is closed, such as System Settings. A few simple requests need no Claude and no network: "open Notes", "go to example.com", "scroll down",
"press Reply", "go back", "new tab", "what time is it". Real speech with these last two parts still has to be tried.
A [model of your own](docs/models.md#room-for-your-own-model), run as its own program, can say which control you mean when no rule can tell, and skymac then asks you before it presses.
Apple's model on this Mac [can do the same](docs/models.md#apples-on-device-model), by default only when there is no internet. Gemma, on the Mac or the iPhone, is not built.
Once you turn that on, [Claude Code and the command line can use it too](docs/outside.md).
An experiment, off at first, lets it [work in some apps out of sight](docs/hidden-display.md), such as Calculator, Dictionary or Preview, also in one of them beside what you asked for. Two at once needs **Tasks at once** set higher (it is automatic from 16 GB) and enough free memory. Two tasks at once were tried with a few of these apps on one 8 GB Mac. More than two were not, and no Mac with more memory.
It also records your screen on your Mac, if you turn that on, can look in that history, and can learn a task by watching you do it once. The projects are here as submodules, with a review of
the first five and the merge plan.

| Submodule | Upstream | Mostly | Role in skymac |
|---|---|---|---|
| `deskdive/` | lymvista/DeskDive | Rust + Swift | **The workflow.** Voice to Claude, desktop tools for Claude over MCP, HUD |
| `freefall/` | walidboulanouar/freefall | Swift + Python | **The hands.** Mac client, background input, screen capture |
| `skyfall/` | PycKamil/skyfall | Swift | Reading the screen, rules for simple requests, on-device model, approvals |
| `Agent-S/` | simular-ai/Agent-S | Swift + Python | Checked multi-step plans; later, a VM sandbox and agent adapters |
| `AutoCua/` | ComputerUseAgent/AutoCua | Python + Rust | The "Agent screen": a hidden second display the agent works on |

The recorder is in [`Recorder/`](Recorder/README.md). It began as a fork of [Retrace](https://github.com/haseab/retrace) and is now part of the app.

- [docs/review.md](docs/review.md): what each project really does, its strengths and its problems
- [docs/merge-plan.md](docs/merge-plan.md): the design, what comes from where, and the build order
- [docs/outside.md](docs/outside.md): using skymac from Claude Code or the command line
- [docs/consent.md](docs/consent.md): extra access for a session: the card, what it can open and what nothing can
- [docs/terminal.md](docs/terminal.md): commands in an empty folder without the internet: the fence and its limits
- [docs/hidden-display.md](docs/hidden-display.md): working in an app out of sight: what it does, its limits, what was tried
- [docs/models.md](docs/models.md): Claude, Apple's model, on-device Gemma on the Mac or iPhone (not built), and room for your own model

## Get the code

```sh
git clone --recurse-submodules https://github.com/calvingunther66/skymac.git
```

In a clone made without `--recurse-submodules`, run `git submodule update --init`.

Each submodule is pinned to one commit of the `calvingunther66` fork. To take newer upstream work,
sync the fork on GitHub, then:

```sh
git submodule update --remote freefall   # or any other
git add freefall && git commit
```

## Build and run

Needs macOS 27, Xcode 27, a free Apple Development certificate (Xcode > Settings > Accounts) and
[Claude Code](https://claude.com/claude-code), signed in.

```sh
scripts/build-app.sh            # makes build/Skymac.app; --install puts it in ~/Applications
scripts/test.sh                 # see below for the tests that need more
open build/Skymac.app
```

These settings add tests: `SKYMAC_SPEECH_TEST=1` (15 s of speech), `SKYMAC_LIVE_TEST=1` (acts on skymac's own
test app and shows the island, needs Accessibility for the terminal), `SKYMAC_WEB_TEST=1` (reads local pages in a
Google Chrome of its own, needs the same) and `SKYMAC_CLAUDE_TEST=1` (uses your Claude plan).

skymac keeps a log of what it did in `~/Library/Application Support/io.github.calvingunther66.skymac/`. What was
typed is not in it. Escape twice, or **Stop** in the menu bar, stops the work.

**Activity** in skymac's window shows what was asked. It is read from `requests.jsonl` in that folder, one line for each request, and only
you can read the file. **Keep activity for** says how long: 7 days, 30 days (the standard), 90 days, 1 year or forever. In the clear it has
times, how the request ended, counts of steps by kind, app names, what was refused or asked about as short codes, and the names of skills
that were read. It never has typed text, keys, names of controls, addresses, anything read from the screen, Claude's answers or error text.

The words of a request and its steps by name are kept too, sealed to a key in the Secure Enclave. Seeing them takes Touch ID or your
password, for one visit at a time. **Show details without unlocking**, off at first, seals them to a second key that needs neither, and
then other programs that run as you could read them. While details are on the screen, skymac leaves its window out of the screen history.

Claude Code keeps its own copy of each conversation. skymac moves it out of `~/.claude` into its own folder, sealed with the same keys,
once the conversation is over. **Continue…** on a request puts it back, and sending it to Claude again uses your plan. These copies open
only on this Mac. What was sent to Claude is also kept by Anthropic under your account settings.

**Clear Activity…** removes the entries and their conversations. Conversations from before skymac moved them are listed as earlier ones and
stay, with the key they need, until you remove them.

The first launch shows which permissions skymac needs. Only you can grant them. They stay after a rebuild
as long as the certificate and bundle id stay the same; `SKYMAC_SIGN_IDENTITY` picks another certificate.
With Bluetooth headphones, skymac listens with the Mac's own microphone and answers through its own speakers, so
AirPods can stay with the phone.
skymac speaks with macOS's own voice until you download the natural one under **Voice and Shortcuts**: [docs/voice.md](docs/voice.md).
The shortcut is both ⇧ keys pressed together and let go. **Voice and Shortcuts** in skymac's window has others, such as ⌃⌥Space.
Opening skymac or clicking it in the Dock shows its window. It only listens after the shortcut, **Talk to Claude** in the menu bar or the
Shortcuts action of that name.

## The notch

A dark notch at the top of the screen shows the battery and, while skymac works, what it is doing. It opens when the pointer
rests on it, or on a click, to four tabs:

- **Power**: whether the screen is recorded, with **Pause 30 min** or **Resume**, and **Talk**, which opens the microphone as the
  menu does (all take a real click). The charge, the time left or until full, the charger, Low Power Mode and heat, the
  battery's health and cycles, and what flows into it. A paused recording shows as a small outline in the closed notch. While
  Music or Spotify plays or is paused, one row shows the title and artist with previous, play or pause and next: a real click,
  and macOS asks once for each app before skymac may control it. It never starts them, and Claude gets no tool for it.
- **Clipboard**: your last 20 text copies, after you choose **Keep my clipboard**. Click one to put it back, then press ⌘V.
  It is off until then. ✕ removes one copy, **Skip next copy** keeps the next one out, and the Notch page can hide the text
  until you point at it.
- **Files**: a shelf. Drag files to the notch, go elsewhere, and drag them out again, or send them with AirDrop. skymac only
  points to them: nothing is moved, copied or deleted. Files from Mail, Photos or a browser that have no place yet are kept as
  skymac's own copies, which go to the Trash when you remove them. Claude gets no tool for the shelf.
- **Day**: a timer, and your next events. The closed notch counts down the time left, then "Time is up", with one soft sound you
  can switch off. **Show my next events** is off until you press it, and only then does macOS ask for your calendar. It shows
  today's and tomorrow's next three, read only, with **Join** for a link to a known video-call service. Titles stay in memory
  and Claude gets no tool for them or for the timer.

The clipboard promise: copies that are marked secret or that skymac recognises as one (password managers, one-time codes, keys,
card numbers, recovery phrases) are dropped, as are copies from apps you list to be ignored. The rest stays in memory only, for an hour unless you choose otherwise, and is cleared
when the Mac locks or sleeps and when skymac quits. Its limit: a secret that an app does not mark and no rule recognises is kept,
such as a short password typed in a plain field, or something copied in a private browser window that sets no mark.

The voice panel's words and the notch's are painted over in skymac's own history. Other programs' screenshots, screen sharing or
recording may still capture them, and apps with the Accessibility grant may read them. Claude gets no tool for the history.

On the Notch page: show the notch, hover or click, full or small lip, the battery when closed, what is playing, the clipboard history, how long a
copy is kept, Clear now, hidden text, the apps to ignore, the file shelf and Clear the shelf, the timer's sound, your next events, the next one when closed and which calendars. See [docs/notch.md](docs/notch.md).

## Memory and skills

skymac records the screen, the text on it and, if you allow it, clicks, all on this Mac. A new installation records nothing until you choose
**Start Recording** in the menu bar. **Pause Recording** stops it for a while or for good.

- **Go back.** **Timeline** (⇧⌘Space) moves through what was on the screen, **Search History…** finds words in it, **Open skymac** opens its window (⇧⌘D opens or hides it), where **Screen History** shows
  where the time went.
- **Ask about the past.** "What was that page about tents yesterday?"
- **Teach a skill.** Say "watch me file an expense" or choose **Watch Me** in the menu bar, do it once, then say "done". Claude turns the
  clicks into steps, and a card shows you all of them before the skill is kept.
- **Use it.** "File an expense for lunch." The steps pass the same gate as anything else.

Skills are plain text in `~/Library/Application Support/io.github.calvingunther66.skymac/skills/`, one folder each with a `SKILL.md`. See and
delete them under **Skills…**. **History…** shows whether recording works, turns on clicks, and can keep Claude out of the history.

What Claude looks up goes to Anthropic, like the rest of a request. Password managers, private windows, common sign-in and bank sites, and what you hid in the timeline are
left out. Add your own in `history.toml` in the folder above `skills/`, in the format of
[the recorder's exclusions](Recorder/Export/AGENTS.md). What you type is never recorded, only how much. Once Claude has read the history, typing into a web page or
opening an address that carries text asks first.

Under **Settings…**, AI & Models, screenshots can also be described by a cloud model of your choice, through OpenRouter with your own key. Without a key, all indexing stays
on the Mac. Instead of OpenRouter, Apple's Cloud Pro can describe them through a shortcut of yours, a few requests a day and by default only while you are away: see [docs/apple-cloud.md](docs/apple-cloud.md).

**Coming from Retrace.** Skymac uses the history where it is, in `~/Library/Application Support/Retrace`, and takes over your settings at its first
launch. Quit Retrace first: only one program may record to a history.

`build/Skymac.app/Contents/MacOS/Skymac --history WORDS` checks the recording from a script, and prints no content.

The look is described in [design/README.md](design/README.md). The site for skymac.dev is in `site/`: plain files with no build step.

## Licences

Every submodule keeps its own licence: MIT (freefall, skyfall, AutoCua), Apache-2.0 (Agent-S), and
MIT or Apache-2.0 (DeskDive). Code copied into skymac keeps the original notices, listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). See [Licences](docs/review.md#licences). skymac's own files have no licence yet.
