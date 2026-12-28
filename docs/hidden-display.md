# Working out of sight

skymac can work in Calculator or TextEdit on a display of its own that nobody sees, so that no window comes over what you do.
It is experimental and off at first: **Settings → Safety → Let skymac work in small apps out of sight**. Turning it on takes a real click.
**Reset All** turns it off. It is a stored setting, so another program that runs as you could set it too. That gives such a program no way
into skymac by itself.

The rules are tested against a pretended Mac, and the whole against the real one with `SKYMAC_DISPLAY_TEST=1 scripts/test.sh --filter
DisplayLiveTests`. Run that only while you are at the Mac. What it showed is at the end.

## What happens

- Claude, or Claude Code from outside, opens the app with `hidden: true`. It is judged and logged like any step. Rules, Apple's model and your own
  model cannot ask for it.
- A small program, `skymac-display`, makes one display of 1280 x 800 at the bottom right corner of the main one, and ends with skymac.
- The app starts hidden. It is shown only once its windows are confirmed to be on that display.
- The island and the Now page say "Working out of sight in Calculator", with **Bring it here**. A card opens on your screen, says that the
  window is on the hidden display and shows a picture of it with secrets covered.
- At the end the app is hidden, its windows go back to the main display, then the display goes. The app stays open and hidden. skymac never quits it.
  If you turn to the app yourself, with a click or Command-Tab, its windows come to you in sight. If skymac cannot tell that it was you,
  or a step of its own just ran, the work ends and the app stays hidden.
- It stays in the window that is open. macOS opens a new window on your screen, even for an app that is hidden, so New, Open, Fonts, Colors and
  every other shortcut or menu item that is not known to stay in the window is refused. So are minimising, zooming and full screen.
- A sheet left open at the end is still drawn by macOS. The display then stays until the sheet is gone, the app has quit or you turn to it.
- If TextEdit begins with a document or a draft of yours, it is left alone and nothing is done.

It ends with the request or task, **Stop**, Escape twice, a locked screen, sleep, another user, a changed screen setup, critically short memory and quitting skymac.
The recorder leaves the display out.

## Several at once

One request is in the front, as ever. Beside it up to four tasks can work out of sight, each with a display of its own, an app of its own and
its own Claude Code process. No two share an app, and what one task sees or says is not given to another. A task cannot start tasks.

- **Who starts them.** You, in words ("do these at the same time"): Claude then has the tools `task` and `tasks`. From outside, an `ask` that
  would have been refused as busy runs beside, if there is a place. Both only while working out of sight is switched on. Apple's and your own
  model do not run tasks beside.
- **How many.** **Settings → Safety → Tasks at once**. Automatic is 1 under 16 GB of memory, 2 from 16 GB, 3 from 24 GB and 4 from 32 GB.
  You can choose 1 to 4. It counts every hidden display in use, also the one of the request in the front.
- **Memory.** A task starts only while macOS reports normal pressure and `kern.memorystatus_level` is at least 25 plus 10 for every task that
  is up. When memory is critically short the newest ends first, and the next only if it is still short a few seconds later.
- **One step at a time.** Tasks think and look beside each other, but presses and typing go through one queue, the request in the front first.
- **Cards** come one at a time and say which task asks, such as "Task 2, Calculator". A card's time counts from when it is shown. The card of a
  task that ended while it waited is never shown.
- **What you see.** The island has one line per task with its own **End**, and it is never larger than its largest form without tasks. The Now page
  lists them with **End** and **Bring it here**. Each has its own entry under Activity. **Stop**, Escape twice, a locked screen and sleep end all.
- **Clipboard.** A task beside never copies or pastes, since the clipboard is yours. It reads what is there and types it.
- Only Calculator and TextEdit are on the list, so two tasks at once is the real case today.

## Limits

- Only Calculator and TextEdit, and only when the app is not open yet.
- One app for the request in the front, and one for each task beside it. It does not start while macOS warns that memory is short, which a Mac with 8 GB does often.
- TextEdit keeps an untitled text as `Untitled.rtf` in its iCloud folder, as it always does.
- A button that opens a window of its own could still show it for a moment before it is moved. None is known in these two apps.
- Sound and the clipboard are shared with what you do.
- It uses `CGVirtualDisplay`, a part of macOS that Apple does not document. An update of macOS can break it. After two failed checks in a row
  skymac turns it off and says why.
- If skymac crashes or is force quit, the helper hides the app before the display goes. At its next start skymac puts the window back where it was
  first. If the helper itself is killed, the window shows until skymac has hidden it: between 0.01 and 0.2 seconds when it was tried.

## What was tried

**Several at once.** On 2026-12-27, on a MacBook with A18 Pro and 8 GB, with scratch code and empty displays, no app on them: 2, 3 and 4 at once
worked, one helper process each. Each took 1 to 2 s to come and 0.2 to 1.2 s to go. The main display, the front app and all windows stayed as
they were. `kern.memorystatus_level` moved by a few points (28 to 36 in all runs). When one display goes, macOS moves those that are left, so a
window belongs to its display by its id and not by its place.

Later that day, on the same Mac, with the code above and Calculator and TextEdit, watching the real screen all the time:

- Two tasks at once through the installed app, each with a Claude of its own: a sum in Calculator took 15 s and a line in TextEdit 24 s. No window
  of theirs was on the real screen in 647 looks. The memory level went from 42 to 35.
- The same steps without Claude (`ParallelLiveTests`) took 9.0 s at once and 13.3 s one after the other. The level was 18 after the first, so a
  third task would have been refused.
- In one run Calculator was refused, since macOS moved its display while it was being shown, as the other one went. It was hidden at once and not seen.
  Now it is hidden and placed once more, at most twice. That is tested against the pretended Mac only.

Not tried: that one task goes on when the other ends, with real apps, and more than two at once with apps. **No Mac with more than 8 GB was tried**,
so the numbers for those are a rule and not a measurement. On this Mac a task beside a request that is at work may often be refused.

**One display.**

On 2026-12-26, on macOS 27.4, with throwaway programs and not with the code above:

- Making the display left the main display, your windows, the front app and the pointer as they were.
- With a small helper making it, it was gone 0.14 s after skymac was killed.
- Calculator, started hidden, moved there and then shown, was on the real screen in 0 of 3,963 looks.
- Pressing, clicking by place, typing, keys, scrolling, a sheet and a picture of the window worked there, in a test app and in Calculator.

On 2026-12-27, with the code above on the same Mac, watching the real screen all the time: the test app, Calculator and TextEdit were opened, used and
ended without a window of theirs in sight. Pressing, clicking by place, typing, keys, scrolling, a sheet and pictures worked. Stop, a sheet
left open and the end of skymac without warning showed nothing. Your windows, the front app and the pointer stayed as they were.

Not tried: Spaces, the lid, lock, sleep, a second real display, and what it costs in memory.
