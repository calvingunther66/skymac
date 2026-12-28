# Claude Code and the command line

Claude Code, or a script of yours, can use skymac. It is **off until you turn it on**: Settings → Claude,
**Let Claude Code and the command line use skymac**. Turning it on takes a real mouse click. Turning it off takes any click,
and so does **Reset All**. While it is off there is no socket for it.

**It is off again when skymac next starts, unless you keep it on.** Any program that runs as you can write an app's settings, so skymac
does not trust a stored "on": it only reminds you, on the Now page and beside the switch, and one click turns it on again.

**Keep It On**, also a real click, ends that. macOS asks for your password once, and skymac never sees it. It makes an empty file that
belongs to root, `/Library/Application Support/skymac/outside-<your user number>`. No program that runs as you can make or replace that
file, only delete it. While it is there, outside use is on again after a restart or an update. Turning the switch off, or **Reset All**,
deletes it, and then keeping it on asks for the password again. A Stop goes on holding outside use back over a restart.
That is for Claude Code and the like, and no lock: a program that wants to can write that setting, too.

While it is on, **any program that runs as you** can ask skymac to work, not only Claude Code: read the windows of your apps and press
ordinary buttons, with skymac's permissions. It still asks you before risky steps. Turn it off when you do not need it.

The socket that skymac has for its own Claude answers only programs that skymac started.

## Add it to Claude Code

The page shows the line, with the path of your copy, and **Copy**:

```sh
claude mcp add skymac -- /Applications/Skymac.app/Contents/MacOS/skymac-cli mcp
```

skymac changes no settings of Claude Code itself. The tools are `look`, `act`, `consent`, `ask`, `status` and `stop`. The screen history, skills,
the microphone and the voice are not offered.

## The command

`skymac-cli` is in `Skymac.app/Contents/MacOS`. It holds no permission and only talks to the running app.

| | |
|---|---|
| `ask "TEXT"` | Hands a request to skymac as if you typed it, without speech, waits and prints the answer. `--continue ID` goes on with a conversation, `--json` prints answer, ending, seconds, steps and the conversation's id |
| `status` | Whether something runs, whether recording is on, and the version |
| `stop` | Stop |
| `activity` | Today's general summaries, as Activity shows them without unlocking. Never the words of a request |
| `mcp` | A Model Context Protocol server on standard input and output |
| `help` | How it is used |

Exit codes: 0 done, 1 not done, 2 wrong use, 3 skymac is not running, 4 not switched on.

## Rules

- The gate, the approval card, Stop and Escape twice hold as for skymac's own Claude. The card says who wants it: "Claude Code, from
  outside skymac". Nothing outside can answer a card, change a setting, unlock details or see skymac's own window.
- One request at a time, and you come first. While something of yours runs, outside is told that skymac is busy. A new request of yours
  replaces what runs from outside. `look` and `act` belong to their connection, and end when it closes or after 60 s without a call.
- After a Stop, nothing from outside begins until you say so: a request of your own, or **Let it go on** on the Now page.
- A request from outside may not use Shortcuts, Automator, Script Editor, Spotlight or Siri: through them it could start skymac's own
  actions as if you had. It can ask you for them with `consent`, on a card with Touch ID after it ([consent.md](consent.md)).
  What you allow belongs to that connection. Shortcuts and `skymac:` links then start nothing for the 30 minutes, also if
  you end it sooner.
- Cancelling an `ask` in Claude Code, or its `mcp` program going away, ends it.
- Eight programs can be connected at once. Beyond that, `stop` and `status` still get through.
- Turning the switch off or quitting skymac ends what runs and closes the connections. A waiting command then says that it got no answer.
- Conversations are kept apart. An ask from outside never goes on with yours, and yours never goes on with one from outside.
- A conversation from outside can be continued by its id. Its files stay usable for an hour after their last use, then they are sealed
  like the others, and continuing needs you to unlock on the Mac. Quitting skymac seals them at once.
- Activity shows these as "From Claude Code".

## Tested

With a pretended brain and temporary folders, and in `SKYMAC_LIVE_TEST` against skymac's own test app through the real command.
Not tried yet: a real Claude Code session, on either side.
