# Extra access for a session

Claude can ask to open something that is otherwise closed, or to take a step without its own card each time. You tick what
it may do. It can do that and nothing more, for at most 30 minutes.

## The card

"Let Claude do this until 10:15?" Claude's reason is shown apart, marked as its words. The list is in skymac's words, with
each app's own name and icon. Every box starts off, and **Allow** counts the ticked ones. Only a real mouse or trackpad
click counts, on the boxes too. No answer in 180 seconds is no. For Shortcuts and other automation, System Settings,
a terminal, password managers and files or unusual addresses to open, Touch ID or your password follows.

## What can be asked for

- **Use an app** that is closed: look, press, type, scroll and plain keys in it. Steps that delete, send, pay, run or take
  sign-in details still have their own card. A terminal is not closed, so there is nothing to use there: what is typed
  asks, or is an exact step.
- **One exact step**: the app, press, keys, type or open, the exact name or text, and 1 to 20 times. It is matched by what
  skymac reads just before the step. A changed name, dialog or text asks as always. In System Settings, Shortcuts,
  Automator, Script Editor, Spotlight and Siri the step also names the window (the pane, or the shortcut), and a window
  with another title, or with none, does not match. A counted step is used up only when it is really made.

This can open Shortcuts, Automator, Script Editor, Spotlight and Siri for Claude Code from outside, System Settings, a
terminal, password managers (no field that holds a secret is read or typed into), and any step that would ask.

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

In System Settings every change is a step of its own. In Privacy & Security, and in panes that skymac does not know by name
(also Bluetooth and Focus, which are names in both places), only exact steps are taken. The pane names are English. Running a shortcut or a script is always a step of its own.

## How long it lasts

It is kept in memory only, and belongs to one conversation or connection, to one who asked, and to the app as it is signed
(an app without a team or Apple signature cannot be allowed). It ends with that conversation or connection, **Stop**,
Escape twice, a locked screen, sleep, the screen saver, another user, quitting skymac, **End**, 30 minutes, or when its
switch goes off. Another conversation never gets it, also not by going on with an older one.

After a no, or no answer, the same item is not asked again in that session. There are three cards a session at most. From
outside, a no holds for 30 minutes for every connection.

Once a program outside is allowed something that takes Touch ID, shortcuts and `skymac:` links start nothing until those 30
minutes are over, since one that it runs would count as you. Using it up, **End** and closing the connection do not make
that sooner.

## What you see

The island and the Now page say "Extra access: Shortcuts, 24 min" with **End**. Activity and `actions.log` say what was
asked, ticked, refused and used, and when it ended. In the clear they have app names and kinds only; the names of controls
and texts are sealed like the other details, and only for what happened while the request ran.

## The switch

Settings, Claude, **Let it ask for more**. It is on at first. Claude Code from outside can ask only while
[outside use](outside.md) is also on. Turning it off ends what is open, and **Reset All** does not turn it back on. Reset All
ends what is open too.

## Not tried

No card, Touch ID question or grant has been tried on a real screen with a real app.
