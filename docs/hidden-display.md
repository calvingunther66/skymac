# Working out of sight

skymac can work in an app while you do something else, so that no window comes over what you do.
It is experimental and off at first: **Settings → Safety → Let skymac work in apps out of sight**. Turning it on takes a real click.
**Reset All** turns it off. It is a stored setting, so another program that runs as you could set it too. That gives such a program no way
into skymac by itself.

The rules are tested against a pretended Mac, and the whole against the real one with `SKYMAC_DISPLAY_TEST=1 scripts/test.sh --filter
DisplayLiveTests`. Run that only while you are at the Mac. What it showed is at the end.

## Two ways

- **On a hidden display**, for Calculator and TextEdit: a display of its own that nobody sees. The app is shown there.
- **Never shown**, for other apps: the app is started hidden and skymac never unhides it. It has no display and nothing is moved.

The second way exists because an app that has been shown once puts its new windows on your screen, even while it is hidden again. An app
that has never been unhidden puts none there. So the hidden display takes apps whose windows can all be kept on it, and every other app
is never shown at all.

## Which apps

- Calculator and TextEdit, on the hidden display.
- Never shown: Dictionary, Chess, Font Book, Grapher, ColorSync Utility, Numbers, Pages, Keynote, Preview, Clock, Stocks, Tips, Reminders,
  Calendar, Contacts, Freeform, Books, Music, Weather, Maps and Console.
- Any other app only with a second switch, **Also try apps that skymac has not checked**, off at first and on only by a real click.
- Never, also with that switch: web browsers, password managers, terminals and editors with one, Shortcuts, Automator, Script Editor,
  System Settings, Finder, Disk Utility, Migration Assistant, Activity Monitor, FaceTime, Phone, Photo Booth, Voice Memos, iPhone Mirroring,
  Magnifier, QuickTime Player, Siri, Screen Sharing, Home, Folder Actions Setup, AppleScript Utility, Directory Utility, and an app that
  asks for the camera or the microphone.

What is off limits or asks first in sight does so out of sight too.

## Never shown

- Only an app that is not running, or one that skymac itself started this way since it last started, the same process, still hidden and with
  nothing shown. Once you turned to it or brought it here, it is yours.
- It starts with `-ApplePersistenceIgnoreState YES`, so it does not reopen your windows, and what macOS saved of them stays.
- While skymac works there it looks every 0.03 s, and before and after every step, whether any window of the app is on screen and whether
  it is still hidden. If not all is so, it stays in sight only if you turned to it: a click or Command-Tab after the latest step, the app in
  front, and two seconds since that step. Otherwise it is hidden at once and the work ends. That version of that app is then not used again,
  unless you may have asked for it: it came forward after such a click, with no step under way. Settings lists these, with a button that
  clears the list. The log says when and why.
- New, Open and Settings work, and are judged like any step. Not done: Print and Page Setup, minimising, zooming, full screen, Hide, Show All, Bring All to Front,
  the Help menu, pressing a link to another app, clicking by place, scrolling and dragging.
- No menu is opened, also not a pop-up button, a menu button, the list of a combo box or a colour well, since it is not measured that such
  a menu stays off the screen. A command in the menu bar can only be run by its shortcut.
- For macOS none of its windows is open. So an app that quits after its last window closes, such as Dictionary, quits when it opens a sheet,
  and the work ends. A dialog in a window of its own did not do that, nor did a sheet in an app without that habit.
- The Fonts and Colors panels stay out of sight too, but the list of controls does not have them, so nothing can be chosen there.
- If another app comes forward right after a step and you did not do it, the work ends.
- There is often no picture, since the window has never been on a screen. The list of controls is what there is, and a card says that there
  is no picture and why. A picture is only of the window that accessibility has as main, or for a card, of the window of the step.
- Not noticed: a button that opens something in an app that is already in front, such as a new tab in your browser, and an app that takes
  more than two seconds to come forward.
- At the end the app stays open and hidden. **Bring it here** unhides it. After a crash there is nothing to move back.

## What happens on the hidden display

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
- Only two tasks can have a hidden display with an app, as there are two such apps. The others are never shown.

## Limits

- Only apps that are not open yet, or that skymac started itself.
- Never shown: often no picture, and no clicking by place. A window of an app that was not checked can show for a moment before skymac
  hides it. Catalyst apps rewrite their own list of open windows, as at any start. Sound can be heard.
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

On 2026-12-28 both live tests passed: 9.1 s at once and 13.1 s one after the other, and one task went on when the other ended.

Not tried: more than two at once with apps. **No Mac with more than 8 GB was tried**,
so the numbers for those are a rule and not a measurement. On this Mac a task beside a request that is at work may often be refused.

**Never shown.** On 2026-12-28, on macOS 27.4, with the window server as the witness:

- Started hidden and never unhidden, no window of an app was ever on screen, for orderFront, makeKeyAndOrderFront, orderFrontRegardless,
  sheets, New, Settings and the Open panel: 0 sightings, looked at every 4 ms, in 28 real apps.
- Unhidden once and hidden again (by accessibility, `NSRunningApplication.hide`, `[NSApp hide:]`, twice), new windows were on screen though the
  app counted as hidden. There is no way back.
- Where a new window opens cannot be chosen: autosave arguments are refitted to the real screen.
- In an app that was never shown, reading and pressing by accessibility worked, a value could be set, and keys posted to its process worked.
  Setting a window as the main one did nothing. `AXRaise` did it, with 0 sightings, looked at every 3 ms. The front app stayed in front. Some windows had a picture (`CGWindowListCreateImage`), many had none.
- `-ApplePersistenceIgnoreState YES` stopped an AppKit app from reopening your windows and left what macOS saved alone.

Later that day with the code above (`SKYMAC_DISPLAY_TEST=1 scripts/test.sh --filter NeverShownLiveTests`, only while you are at the Mac): a word was
looked up in Dictionary, Chess and Grapher got a new window, and Calculator worked on its hidden display beside Dictionary. Nothing of theirs
was on the real screen. It showed three things that the pretended Mac had not, all mended: hidden, macOS says of every window that it is a dialog;
an empty field without a name was not listed; and Dictionary starts with two windows, of which only one could be typed into. Chess gave no picture with a second game open.

Then every app on the list was opened, read and ended once: 0 sightings, and a picture from all but Preview, which had nothing open. Music was
not found by its name at first, as that is also a folder.

In the installed app two requests from outside ran at once, each with a Claude of its own: a word in Dictionary took 17 s and a look at the board in
Chess 14 s. Nothing of theirs was on the real screen in 541 looks, and the memory level went from 42 to 37.

One app that is not on the list was tried on 2026-12-28, Digital Color Meter. It was refused until the second switch was on, then opened and read,
and it did not come into sight. That says little about any other app. Not tried: longer work in most of those that are on the list.

Print, Fonts and Colors on 2026-12-28, in a small app of our own and in Dictionary, looking every 3 ms at every window that was new on the real
screen, whoever owned it:

- Print as a sheet and as a dialog, Page Setup, Fonts, Colors, an alert and a plain sheet: no window of the app came into sight. Page Setup was
  only tried in an app that does not quit after its last window.
- Print looks for printers on the network. For the test app macOS then asked, on the real screen, whether it may find devices there. For
  Dictionary it did not ask.
- Dictionary quit as its Print sheet came up. The test app did the same with a plain sheet, but only if it was made to quit after its last window.
- Escape, sent to the hidden app, did not close a sheet there. Pressing its button did.
- Nothing was printed. Since then Print and Page Setup are refused in an app that is never shown (`printIsRefusedAndTheAppGoesOn`).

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
