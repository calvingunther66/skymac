# skymac

A plan, and the source material, for one Mac computer-use agent built from five open-source
alternatives to OpenAI Skydive. You talk or type, Claude decides with everything it already knows about
you, and skymac does the work without taking your pointer away. Simple requests and an offline mode run on
your own devices.

**Status: stage 3 of 7.** You press the shortcut and speak. Claude Code (Haiku 5.5) does the task in the background
with skymac's tools, and skymac speaks the answer, unless you only asked to open something. It asks with a card before anything is sent, deleted or paid
for. The five projects are here as submodules, with a review of each and the merge plan.

| Submodule | Upstream | Mostly | Role in skymac |
|---|---|---|---|
| `deskdive/` | lymvista/DeskDive | Rust + Swift | **The workflow.** Voice to Claude, desktop tools for Claude over MCP, HUD |
| `freefall/` | walidboulanouar/freefall | Swift + Python | **The hands.** Mac client, background input, screen capture |
| `skyfall/` | PycKamil/skyfall | Swift | Reading the screen, rules for simple requests, on-device model, approvals |
| `Agent-S/` | simular-ai/Agent-S | Swift + Python | Checked multi-step plans; later, a VM sandbox and agent adapters |
| `AutoCua/` | ComputerUseAgent/AutoCua | Python + Rust | The "Agent screen": a hidden second display the agent works on |

- [docs/review.md](docs/review.md): what each project really does, its strengths and its problems
- [docs/merge-plan.md](docs/merge-plan.md): the design, what comes from where, and the build order
- [docs/models.md](docs/models.md): Claude, on-device Gemma on the Mac or iPhone, and room for your own model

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
test app, needs Accessibility for the terminal) and `SKYMAC_CLAUDE_TEST=1` (uses your Claude plan).

skymac keeps a log of what it did in `~/Library/Application Support/io.github.calvingunther66.skymac/`. What was
typed is not in it. Escape twice, or **Stop** in the menu bar, stops the work.

The first launch shows which permissions skymac needs. Only you can grant them. They stay after a rebuild
as long as the certificate and bundle id stay the same; `SKYMAC_SIGN_IDENTITY` picks another certificate.
With Bluetooth headphones, skymac listens with the Mac's own microphone and answers through its own speakers, so
AirPods can stay with the phone.
The shortcut is ⌥⇧Space, or ⌃⇧Space while DeskDive is installed, since DeskDive uses the first.

## Licences

Every submodule keeps its own licence: MIT (freefall, skyfall, AutoCua), Apache-2.0 (Agent-S), and
MIT or Apache-2.0 (DeskDive). Code copied into skymac keeps the original notices, listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). See [Licences](docs/review.md#licences). skymac's own files have no licence yet.
