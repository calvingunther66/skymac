# skymac

A plan, and the source material, for one Mac computer-use agent built from five open-source
alternatives to OpenAI Skydive. You talk or type; it reads the screen and does the work, on models
you choose, without taking your pointer away unless you ask it to.

**Status: planning.** This repository holds the five projects as submodules, a review of each, and
the merge plan. There is no skymac app yet.

| Submodule | Upstream | Mostly | Role in skymac |
|---|---|---|---|
| `freefall/` | walidboulanouar/freefall | Swift + Python | **The base.** Mac client, background input, wire protocol, any-model planner |
| `skyfall/` | PycKamil/skyfall | Swift | On-device decisions, voice, accessibility reading, confirmation rules |
| `Agent-S/` | simular-ai/Agent-S | Swift + Python | Linux VM sandbox, coding-agent adapters, MCP client, checked multi-step plans |
| `AutoCua/` | ComputerUseAgent/AutoCua | Python + Rust | The "Agent screen": a hidden second display the agent works on |
| `deskdive/` | lymvista/DeskDive | Rust | Voice panel and HUD look, protected-input rules, control test cases |

- [docs/review.md](docs/review.md): what each project really does, its strengths and its problems
- [docs/merge-plan.md](docs/merge-plan.md): the design, what comes from where, and the build order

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

## Licences

Every submodule keeps its own licence: MIT (freefall, skyfall, AutoCua), Apache-2.0 (Agent-S), and
MIT or Apache-2.0 (DeskDive). Code copied into skymac must keep the original notices. See
[Licences](docs/review.md#licences). skymac's own files have no licence yet.
