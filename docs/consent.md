# Extra access for a task

Claude can ask to be let do a task: to work in an app without a card for each step, to open something that is otherwise
closed, or to take one exact step. One card says all of it. You can leave items out. What you allow holds for at most 30
minutes.

## The card

"Let Claude do this task?" First comes what Claude wants to do, in its own words and marked as its words. Then one row for
each item, in skymac's words, with each app's own name and icon, and until when. Every box starts ticked, so one click on
**Allow** is enough. With one unticked the button says, for example, **Allow 2 of 3**. Only a real mouse or trackpad click
counts, on the boxes too, and not in the first 0.6 seconds. If the list is longer than the card, **Allow** is off until it has
been scrolled to its end. No answer in 180 seconds is no. For Shortcuts and other
automation, System Settings, a terminal, password managers and files or unusual addresses to open, Touch ID or your password
follows. No brain sees the card: it is left out of pictures of the screen.

Claude is told to ask once, before the first step, when a task will need a closed app or steps that ask.

## Work in an app

A row such as "Work in Shortcuts without asking for each step" covers every press, click, typed text, key and scroll in that
app, if all that the step may do is covered. Under it, the row says what else is covered. Every question of the gate is of one
or more of these kinds, and all that apply must be covered:

| Kind | What it is | On the card |
|---|---|---|
| `delete` | Delete or remove something | delete things |
| `send` | Send or publish something | send or publish things |
| `agree` | Agree to or allow something, sign in or out | agree, allow, sign in or out |
| `change` | Install, quit, restart, change this Mac or an app | install, quit or change things |
| `run` | Run a shortcut or a script | run shortcuts and scripts |
| `settings` | A change in System Settings | change settings |
| `file` | Open a file, folder or unusual address | open the app itself by its path |
| `unclear` | skymac cannot tell what it does | always covered |
| `spend`, `secret`, `terminal`, `history` | Money; payment or sign-in details; a terminal; passing your screen history on | never covered |

**Buttons that skymac cannot identify are covered.** `unclear` is a control without a name, a shortcut that skymac does not
know or one of a single letter, a place without a control, a dialog that warns but names nothing else, and in Shortcuts and
the like anything that only might run something (a row, a picture, a button such as Edit, Return in a name field). A button
like that can do anything, so allow an app only for a task that you would let it do there. What is drawn on an unnamed
control is read first, if a picture can be read, and counts by its kind. A password manager is the exception: there a step that
skymac cannot identify is always asked about, since it may copy or show a secret, and so are Command-C, X, P and R, and a press,
Return or Space on what says copy, show, reveal, fill or the like, by its name or by what is drawn on it. In an app for messages, a Command shortcut that is
not known also counts as `send`.

**Typing that may run in a terminal inside an app counts as `terminal`** when skymac asks about it: where what has the focus says
it is a terminal, and in editors such as Visual Studio Code, Cursor, Zed and Xcode also Return, a line break and Control
shortcuts. An editor's terminal that does not say what it is can still get single keys and text without a line break.

`run` is what speaks of running: a name, identifier or dialog, Command-R, Return or a line break there, and anything in
Spotlight, Siri or the script menu.

For an app that is open to Claude already, such as Mail or Finder, this only spares the questions. A terminal cannot be asked
for this way. `file` covers only opening the app itself by its path: opening a file or folder still asks.

## Allow for This Task

The card for a single step has a third button, **Allow for This Task**, with a line that says what it covers, such as "Also
other steps in Shortcuts that may run a shortcut or a script, and ones skymac cannot identify, until 7:20 PM". It lets that
step through and allows the app for the kinds of that step, until the usual end. If the app takes Touch ID and nothing open
for it took it yet, Touch ID follows; refused, the step is not made either, and the journal has the question as declined. In an
app that is closed to the one who asks, the button is there only when a use of that app is already open: an exact step does not
grow into the use of all of it. The button is not there for a step with a kind
that nothing covers, out of sight, after a doubt of another model, for a terminal, or when asking is off.

## One exact step

The app, press, keys, type or open, the exact name or text, and 1 to 20 times. It is matched by what skymac reads just before
the step. A changed name, dialog or text asks as always. In System Settings, Shortcuts, Automator, Script Editor, Spotlight and
Siri the step also names the window (the pane, or the shortcut), and a window with another title, or with none, does not
match. A counted step is used up only when it is really made. Terminals take only these.

All this can open Shortcuts, Automator, Script Editor, Spotlight and Siri for Claude Code from outside, System Settings, a
terminal, password managers (no field that holds a secret is read or typed into, and taking a secret out is always asked),
and any step that would ask.

## What nothing can open

skymac's and Claude's own windows, macOS's permission and password prompts, the login window and password fields. A
program that could press Allow could say yes for itself. Force Quit, locking and logging out, and text that can damage the
Mac stay refused. What is refused out of sight ([hidden-display.md](hidden-display.md)) stays refused there, and nothing
allowed here counts there.

A program that runs in a terminal can ask a question that typing answers, and a window's title need not say what runs
there. So in a terminal what you allowed counts only while it is sure that no Claude can get what is typed:

- No Claude runs in any terminal on this Mac, nor `ssh`, `sudo`, `docker` or the like, which hide what they run. Or
- the window is one of macOS's Terminal, it is the one that gets the keys, a shell alone is in front in it, and none of the
  above runs in it, also not in the background. No `tmux`, `screen` or the like runs on this Mac, since a line typed in one
  window can send keys to theirs.

Otherwise, or while what runs cannot be told, each step asks as always. For the second, skymac asks Terminal which terminal a window
shows. macOS asks you once whether skymac may control Terminal, right after you first allow something in it while a Claude runs in a
terminal. Without that only the first holds. skymac asks Terminal for nothing else.

What a line does that you allowed is yours to judge: it is on the card as it will be typed. In a terminal each line is an item of
its own, so that the first one cannot start something that gets the next.

In System Settings, `settings` covers changes in the panes that skymac knows by name, and without it each change asks. In
Privacy & Security, and in other panes (also Bluetooth and Focus, which are names in both places), only exact steps are
taken. The pane names are English.

## How long it lasts

It is kept in memory only, and belongs to one conversation or connection, to one who asked, and to the app as it is signed
(an app without a team or Apple signature cannot be allowed). It ends with that conversation or connection, **Stop**,
Escape twice, a locked screen, sleep, the screen saver, another user, quitting skymac, **End**, 30 minutes, or when its
switch goes off. Another conversation never gets it, also not by going on with an older one.

After a no, or no answer, the same item is not asked again in that session, nor the same app with the same or more kinds.
Fewer kinds can still be asked for. Two grants for one app add up. There are three cards a session at most. From
outside, a no holds for 30 minutes for every connection.

Once a program outside is allowed something that takes Touch ID, shortcuts and `skymac:` links start nothing until those 30
minutes are over, since one that it runs would count as you. Using it up, **End** and closing the connection do not make
that sooner.

## What you see

The island and the Now page say "Extra access: Shortcuts, 24 min" with **End**. Activity and `actions.log` say what was
asked, ticked, refused and used, also by Allow for This Task, and when it ended. In the clear they have app names and kinds only; the names of controls
and texts are sealed like the other details, and only for what happened while the request ran.

## The switch

Settings, Claude, **Let it ask for more**. It is on at first. Claude Code from outside can ask only while
[outside use](outside.md) is also on. Turning it off ends what is open, and **Reset All** does not turn it back on. Reset All
ends what is open too.

## What was tried

On 27 December 2026, on a real screen with Shortcuts: the card and Touch ID after it, look, press, type and keys, one exact
Run that worked once and then asked again as it should, and access gone when the connection closed. Each step still asked
(Edit, Return in a name field, Return on a search result, Run), although Shortcuts had been allowed. That led to the kinds,
"Work in an app" as above and Allow for This Task.

None of those three has been tried on a real screen yet. They are tested with a pretended card, Touch ID and apps, and the
two cards were drawn off screen.
