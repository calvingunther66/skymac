# The notch

A dark notch that hangs from the middle of the top edge of the main screen, for as long as skymac runs. It is drawn: this Mac
has none of its own. It is the pill and more, in one window, one view and one model (`Island`).

## States

| State | Size in points | When |
|---|---|---|
| At rest | 192 x the menu bar's height | Nothing happens: the cursor, a blue cell while the screen is recorded (only its outline while recording is paused), the battery |
| Lip | 64 x 6 | The menus of the app in front reach under it, the menu bar is hidden, or "Small lip" is chosen |
| Activity | 200 to 360 x the menu bar's height | skymac does something, or extra access lasts |
| Open | 360, at most 300 high | The pointer rests on it for 0.35 s, a click, which pins it, or files dragged over it (see the file shelf) |
| Time is up | 192 x the menu bar's height | The timer ended (see Day). Also in place of a lip |
| Gone | | A full-screen app, or an approval card |

While the menus are in the way and skymac does something, it is the pill below the menu bar, as before. Switched off, there is
only that pill. A click anywhere else shuts it. It is never the key window, and it never opens by itself.

"Show what skymac is doing", when off, leaves the notch at rest during a request, and the open notch says nothing about it.

The settings are on the Notch page: show it, open on hover or click, full or small lip, the battery when closed. The status
menu has "Show the Notch".

Its switches for the file shelf are there too.

Menus are read with the Accessibility grant that skymac already has, when another app comes to the front, the Space changes
or the screen changes. Without the grant the notch stays full. Status items from the right are not looked at: "Small lip" is
the remedy.

## What stays out of the screen history

The recorder's own notes say that `sharingType = .none` alone does not always keep a window out of its pictures (on 29 December it
did for the old pill, in three pictures). So that nothing hangs on it, a window that shows words (the pill,
the open notch, with its clipboard rows, and the voice panel) is registered, and every picture is painted over there, at any
level. The paint covers where the window was just before and just after the picture, and the largest frame that held words, until 0.5 s after it
shrank or went. The voice panel's window has 24 points of clear room around the panel for the glass's shadow, and that margin
is painted over too. The frame is dropped when the window list or the bounds cannot be read, when such a window appeared while
the picture was taken, or when the paint fails. It is no redaction: the frame keeps its app and window name. At rest and as a lip
there are no words, so the history shows the notch as it looks.

Only skymac's own history is covered. Other programs' screen capture and screen sharing may still see the notch.

A recovery phrase that skymac copies is marked as concealed and stays on this Mac.

## Power

The first tab has the recording and **Talk** on top, then what is playing, if anything, and the power below.

**Recording.** The state in the status menu's words, with **Pause 30 min** while it records or **Resume** while it is paused,
for a time or for good. They do what the status menu and the Now page do, by the same path (`RecordingSwitch`), and the other
pause lengths are in the menu. Until you have started a recording once, and while the history is opening or has failed, there
is no button: the notch never starts a recording that you have not set up. The time left of a pause is drawn once a second,
only while the tab is open.

Closed, the blue cell means recording. Paused, it is an outline in the quiet colour, so that a forgotten pause can be seen, and
VoiceOver says "recording paused". It is an outline too when recording is off after you have recorded, whether you turned it off
or it stopped by itself (a full disk, a failed start), and then VoiceOver says "not recording".

**Talk** does what "Talk to Claude" in the menu does: it opens the microphone. It is not there while skymac works, listens or
watches.

All three buttons take only a real mouse click, and none for 0.6 s after they appear or after Pause has turned into Resume.
VoiceOver reads them and cannot press them: the menu has the same actions. While skymac works the tab is one line. No tool of
Claude, MCP, command, shortcut or link gained a way to pause, resume or talk through this.

**Power.** Charge, charging, time to empty or full, the charger's rating, Low Power Mode and heat, from the public power source
calls, read when macOS says that something changed, with no timer. Two more lines come from the IORegistry entry
`AppleSmartBattery`: health and cycles ("Health 98%, 41 cycles"), and while plugged in what flows ("5 W into the battery"). Its
keys are not documented, so a value that is missing or not plausible (health 1 to 110 %, cycles 0 to 5000, 0 to 250 W) is left
out. Health is the nominal capacity over the design capacity, which may differ from what System Settings says. They are read
when the tab opens and every 5 s while it is open, and not at all while it is shut. No permission, helper or private framework.
Temperature is not shown.

**Old screens.** While old screens wait to be read, a quiet line says why, for example "Old screens wait for power." With "only
when plugged in" on, it says just that on battery. The queue is looked at once when the tab opens and when the power changes, not
polled, and the line is left out when nothing waits.

When there is no room (a real notch, extra access), lines are left out from the bottom: watts, health, old screens, and then
the last power lines. The recording line and its button always stay.

## What is playing

Music and Spotify only. One row on the first tab, between the recording and the battery: the title and artist on one line, cut
at the end, and **previous**, **play or pause** and **next**. It is there only while there is something to show, takes the room
of two lines of the power below, and is never there while skymac works. The closed notch shows nothing of it: no artwork,
progress, animation, sound or volume.

**What it hears.** The distributed notifications `com.apple.Music.playerInfo` and `com.spotify.client.PlaybackStateChanged`:
title, artist, playing, paused or stopped. No permission and no polling. Their names and keys are not documented and are not
confirmed on macOS 27: with nothing heard, nothing is shown and nothing is said. So a track that was already playing when
skymac started shows only once something about it changes. Any program can post them, so the words are untrusted: cut to 200
characters, one line, without control or direction-changing characters. One is taken only while the app of that name runs, by
its bundle id, and nothing ever acts on it. A forged one, while the app runs, would show as if it were real. The row goes when
the app quits or says it stopped. With both apps, the one that plays is shown, and then the one heard last.

**The buttons** send that one app an Apple event by its four-letter codes, to its process, so nothing is ever launched. macOS
asks once for each app ("skymac wants to control Music"). Only a real click sends one, not within 0.6 s of the row coming or
changing to the other app, off the main thread, with 30 s for the answer and one at a time. If macOS says no, the buttons go
and a line says where to allow it (System Settings > Privacy & Security > Automation). They come back after the notch has shut
on that line, so that a yes given later counts without a restart. VoiceOver reads them and cannot press them.

**Private.** Titles are held in memory only: not in the settings, a log, the journal or a file. The open notch is painted over
in the screen history. No tool of Claude, MCP, command, shortcut or link reads what plays or presses a button.

**Setting.** "Show what is playing" on the Notch page, on to begin with. Off, or with the notch off, nothing is observed and
nothing is held. It costs two observers and the notice that an app quit, and no timer.

**No entitlement** was added. The usage text in Info.plist says that skymac tells Music or Spotify to play, pause or skip.

Left out: browsers, podcasts, likes, lyrics, queues and artwork.

## Opening, and the tabs

It always opens on Power, unless files are dragged over it. The clipboard list shows only after a click on the Clipboard tab. While skymac works, has tasks out of
sight or watches a lesson, the tab says "Hidden while skymac works." ("Hidden for now." with "Show what skymac is doing" off)
and the list is not in the view tree. With tasks beside, the tabs have no body, so that End is never pushed out of sight. Buttons and rows take no press for 0.6 s after they appear.

## File shelf

Put files down at the top of the screen, go to another app or Space, and pick them up again. On to begin with, since it does
nothing until a file is dropped: "File shelf" on the Notch page.

- **Putting down.** Files dragged over the closed notch or the lip open it on **Files**, and a drop adds them. There is no
  watch for drags elsewhere and no timer. While skymac works or a card is up, the drag passes by and Stop and End stay where
  they are. It also passes by the pill below the menu bar, which has no tabs. At most 20: one more is refused with a line that says so, and nothing falls off the end.
- **It points, and holds nothing.** Nothing of yours is moved, copied, changed or deleted. ✕ and Clear only take files off the
  shelf. A file that is gone, or moved to where it cannot be found, says "Not found" and can only be removed.
- **Promised files** (Mail, Photos, browsers) have no place yet. They are received into skymac's folder "Shelf" in its
  Application Support folder, each into a new folder of its own, and the row says "Copy kept by skymac". These are the only
  copies, so ✕ and Clear move them to the Trash; if the Trash refuses, the row stays and says so. The sender writes the file
  and chooses its name. Only a plain file or folder that lies right in the new folder is put on the shelf; anything else is
  not touched. While one is on its way the tab says "Receiving 1 file…". What a failed one had written goes to the Trash, and
  Clear also takes copies that are on no row, as after a quit while one arrived.
- **Picking up.** Drag a row, or all with "Drag all". The drag offers copy only, never move. A click on a row shows the file
  in the Finder. Rows and buttons take no press for 0.6 s after they appear, or after a new row came. On Files the words of a
  request that is over are left out, to make room. Five rows show
  at once, four or two while a real notch or extra access takes room. **AirDrop…** takes a real click, opens macOS's
  own window, where you pick the receiver, and brings skymac to the front for it.
- **Over a restart.** Names, paths and bookmarks are in `shelf.json` in the support folder, readable by you alone, and in no
  setting, log, journal or history. After a start nothing is resolved or looked at until you open the Files tab by a click, or
  click or drag a row: macOS may ask about Desktop, Documents and Downloads then. AirDrop shows once the files have been looked at.
- **Private.** No tool of Claude, MCP, command, shortcut or link lists, reads, adds or sends. The open notch's names are painted
  over in the screen history like the clipboard rows. When the Mac locks, the notch closes and the shelf stays. Reset All and
  Delete All Data empty it.

Left out: what is in folders, previews, stacks, iCloud links and sharing other than AirDrop.

## Day: a timer and the next events

The fourth tab, **Day**, has a timer above and the next events below.

**Timer.** 5, 15, 25 or 45 minutes start at once; − and + set another length from 1 to 180 minutes, with **Start**. One timer at
a time, with Pause or Resume, +5 min and Cancel. It needs no permission.

- Closed, the notch counts down live in place of the battery's percentage ("12:04", with a small timer beside it, or a pause mark
  while paused; beside a real notch the battery's cells give way too). It is drawn once a second only while a timer runs and shows,
  closed or on the Day tab. As a lip or in full screen it shows no time and wakes once a minute at the most. With no timer and the
  tab shut, nothing is due.
- At the end the closed notch says **Time is up** until you click it, or for 10 minutes from when it was first on the screen; a locked
  or sleeping screen does not count. It opens nothing and takes no focus. Work of skymac (also with "Show what skymac is doing"
  off), extra access, an approval card and a full-screen app come first, and the word shows after them. A lip grows to say it,
  below the menus if they are in the way; files can still be dragged onto it.
- One soft sound (macOS's "Glass"), once, if "Sound when the timer ends" is on (it is to begin with). None while the microphone
  listens, skymac speaks or the screen is locked, and none for an end that is noticed more than a minute late: one that ended
  during sleep says so at wake, silently.
- It goes by the wall clock. The end date (or what is left of a paused one) is one setting, so it is still there after a restart;
  one that ended while skymac was not running is shown as over, without a sound. Reset All ends it. Switching the notch off does
  not end a timer: it still sounds, and is there again when the notch is.

**Next events.** Off to begin with. **Show my next events** on the tab (a real click) or the switch of that name on the Notch
page is what makes macOS ask for your calendar; nothing else does, and before that skymac does not open the calendar. If macOS
says no, the tab says where to allow it (System Settings > Privacy & Security > Calendars).

- Today's and tomorrow's next 3 events that have not ended: time, title, and "in 12 min", "now" or "tomorrow". All-day, declined
  and cancelled ones are left out, and the calendars you switch off on the Notch page. skymac only reads.
- **Join** shows where an event's url, location or notes hold an https link to zoom.us, meet.google.com, teams.microsoft.com,
  teams.live.com, webex.com or facetime.apple.com, or a subdomain of one, with no user or password in it, written in plain
  ASCII. It opens in your default browser, on your click only. Its help shows the host. No other link is offered. Links that a
  mail filter has wrapped in an address of its own are not found.
- "Show the next event when closed" (off to begin with) shows the time, never the title, from 10 minutes before until it starts.
  A running timer has the place first.
- The calendar is read again when it changes, when the day or time zone changes, and when the Day tab opens.

**Private.** Titles and links are held in memory only: not in the settings, a log, the journal or a file. No tool of Claude, MCP,
command, shortcut or link reads the events or sets the timer. The open notch is painted over in the screen history. While skymac
works the titles are hidden, and they are not in the view tree. The only calendar setting is the ids of the calendars that are off.

**No entitlement** was added. `com.apple.security.personal-information.calendars` is for the hardened runtime and the sandbox,
and `scripts/build-app.sh` signs with neither, so the usage text in Info.plist is all macOS needs. If the hardened runtime is ever
turned on, it has to be added.

Left out: several timers, Pomodoro rounds, reminders, weather and making events.

## Clipboard history

Off until "Keep my clipboard" in the notch (a real click) or "Keep clipboard history" on the Notch page. Only `ClipWatcher` in
the app reads the pasteboard, and `ClipHistory` holds it in memory: at most 20 copies, 1 MB in all, 20,000 characters each, for
10 minutes, 1 hour (the start) or 8 hours. Nothing is kept while the notch is off.
Nothing writes it to a file, the settings, a log or the journal, and no MCP tool,
socket verb, command or shortcut reads or picks from it. What Claude may do with the current clipboard is as it was.

Not kept: copies marked by the nspasteboard.org types (and the older ones of password managers), files, what comes from another
device, what a password manager, Passwords or Keychain Access copied (by the copy's own source mark, else the app in front, which is
a guess), anything while a password field is active (see below), short codes, private keys and tokens, card numbers, recovery phrases,
web addresses that sign in by themselves, and one long word of mixed characters. What no rule recognises is kept.

macOS says that a password is typed whenever a terminal with Secure Keyboard Entry is in front. That says nothing about what is
copied, so while a terminal in front is the one that holds secure input, its copies are kept like any other, by the rules above.
A password that you copy from a terminal's output is kept unless a rule knows it. To keep none, add the terminal to the apps to ignore.

Emptied by Clear, switching it off, switching the notch off, Delete All Data, Reset All, quitting, sleep, screen sleep, a change of
user and a locked screen. The last four also close the notch. "Cleared", not wiped: memory is freed, not overwritten.

A row puts its text back for this Mac only, marked as skymac's own, and you press ⌘V. Nothing is pasted for you.

For one copy that looks like any other text, such as a short password from a note:

- **The ✕ at a row's end** removes that copy from the history and from the list, at once (with VoiceOver, **Remove**, also an
  action of the row). The clipboard itself is not touched: what is on it now can still be pasted, so copy something else to
  replace it. The buttons then take no press for 0.6 s, so that a second click does not hit the row that moved up.
- **Skip next copy** keeps the next change of the clipboard out. Neither its types nor its text are read. It is then over,
  and also after 2 minutes, on lock, sleep, a change of user, switching off, Clear, or **Cancel**. A row put back by skymac
  does not use it up. Something that was copied just before the press is taken first, not skipped. A change first seen just
  after the 2 minutes is still skipped, since it may have been made within them.
- **Hide copied text until you point at it** (Notch page, off to begin with): a row shows its age and how long its text is,
  and the text only while the pointer is on that row, not counting its ✕. VoiceOver says the same and reads the text only on the action **Show**.
- **Apps to ignore** (Notch page): copies from these apps are not kept. The app is the one the copy names itself, else the app
  in front, which is a guess. The settings hold their bundle ids and no copied text. A copy already kept is not looked for:
  Clear empties what is there. Reset All empties the list.

macOS decides who may read the pasteboard. Switching it on reads once, which is when macOS may ask. Without "Allow" for good,
skymac notes the version of macOS and its own signature, and after either changes it reads nothing until you switch it on again.
It notes them only if that first read got text: with nothing to read macOS had nothing to ask about, so copy some text and
switch it on again.
While macOS says ask or no, nothing is read and no timer runs. While it is on, one timer looks every 0.5 s at one number. "Skip next copy" ends by that same timer.

## What was tried

Tried with made-up windows and pictures in the tests: the painting, the sizes and the states. On the screen, on 29 December 2026 with
macOS 27.4, only what says so below.

1. A sentinel string in the open notch, recorded, then searched for in the history: passed. Three random words in the request, twice, with
   the notch open: 4 pictures, all read, none with a word. An ordinary window with such words in the same place was read in the one
   picture taken of it, so the check can fail.
2. The same with an excluded app open: not tried yet.
3. The voice panel's words searched for in the history: not tried yet.
4. The notch sits in the menu bar band: yes, 192 x 30 at the top middle. Above status items: not tried yet.
5. Menus open above it: not tried yet.
6. The pointer pushed to the very top stays on it: yes, open for 18 s until the pointer was moved.
7. It is gone in full screen and Split View, and back after: not tried yet.
8. It stays put in Mission Control: not tried yet.
9. An auto-hidden menu bar makes it a lip: not tried yet.
10. An app with long menus makes it a lip: not tried yet.
11. Mouse monitors for a click elsewhere raise no prompt, and shut it: not tried yet.
12. A click on the notch does nothing odd in work out of sight or in a lesson: not tried yet.
13. VoiceOver reaches it: not tried yet.
14. The power words while plugging and unplugging: not tried yet.
15. Activity Monitor over 10 idle minutes: not tried yet.
16. Memory over 20 open and close rounds: not tried yet.
17. The timeline's share button does not lift it over the cards: not tried yet.
18. The clipboard rows searched for in the history, recorded with the list open: passed. Three random words copied with Finder in front,
   all three in the list, open for 35 s: 4 pictures, all read, none with a word. A test window elsewhere was read in 2 of the 4.
19. "Keep my clipboard" on a freshly signed build: what macOS 27.4 asks, and what `accessBehavior` says after "Allow" once and for good: not tried yet.
20. A copy from a password manager, Passwords and a password field is not kept: not tried yet.
21. A clicked row pastes with ⌘V in another app: not tried yet.
22. Lock, sleep and a change of user empty it and close the notch: not tried yet.
23. A scroll through 20 rows, and a click on a row, in the panel that is never key: not tried yet.
24. The pointer over a hidden row in the panel that is never key shows that row alone, also after a scroll, and leaving hides it: not tried yet.
25. A click on ✕, "Skip next copy" and Cancel in the panel: not tried yet.
26. VoiceOver's "Show" and "Remove" on a row: not tried yet.
27. "Add…" on the Notch page opens in /Applications and takes several apps: not tried yet.
28. A copy made in Terminal with Secure Keyboard Entry on is kept: not tried yet.

The file shelf, all of it only tried in tests with temporary folders, a pasteboard of their own and a pretend Trash:

29. A drag from the Finder over the closed notch and over the lip opens it on Files, and a drop adds the file: not tried yet.
30. A drag to the very top edge does not set off Mission Control: not tried yet.
31. An attachment from Mail, a photo from Photos and a picture from a browser are received as copies, without an assert: not tried yet.
32. A row and "Drag all" drop into the Finder, Mail and another Space as copies, with ⌘ held too, and the Dock's Trash refuses them: not tried yet.
33. The notch stays open during a drag and shuts afterwards: not tried yet.
34. A click on a row, ✕ and Clear in the panel that is never key: not tried yet.
35. "AirDrop…" opens its window in front, and what comes to the front with it: not tried yet.
36. After a restart, what macOS asks about a file in Desktop, Documents or Downloads, and when: not tried yet.
37. The names on the shelf searched for in the screen history, recorded with the tab open: tried on 30 December. Two made-up files were put on the shelf and shown for 40 s; 13 pictures of that time were read and none had a word of their names, while an ordinary test window was read in 2 pictures.
38. VoiceOver on a row: name, size, "Show in Finder", "Remove": not tried yet.

The timer and the next events, all of it only tried in tests with a pretend clock, calendar and sound, and in offscreen pictures:

39. The four tabs, the timer's buttons and "Start" in the panel that is never key: the person used the timer's buttons in the installed app on 29 December and said it works.
40. The end of a timer: "Time is up", the one sound, its loudness, and the output it uses: not tried yet.
41. No sound with the screen locked, "Time is up" still there after unlocking, and what a Mac that slept through the end shows at wake: not tried yet.
42. The live time in the closed notch over a long timer, and Activity Monitor with a timer running and the tab shut: the closed notch first showed only the time that was set. After the fix the live time has not been watched over a long timer.
43. A timer over a quit and a start of skymac: not tried yet.
44. "Show my next events" on a freshly signed build: macOS's question, its words, and both answers: not tried yet.
45. A yes given later in System Settings shows events without a restart: not tried yet.
46. Real calendars: repeating events, declined and cancelled ones, a change in Calendar showing up: not tried yet.
47. "Join" opens the default browser, and the host shows under the pointer in the panel that is never key: not tried yet.
48. Event titles searched for in the screen history, recorded with the Day tab open: not tried yet.
49. VoiceOver on the timer ("12 minutes left"), an event's row and "Join": not tried yet.

The first tab's controls, only tried in tests with a pretend recorder, battery and clock, and in offscreen pictures:

50. A click on "Pause 30 min" in the panel that is never key pauses, the menu and the Now page say so, and it starts again after 30 minutes: not tried yet.
51. "Resume" after a timed pause and after "Until I Start It Again": not tried yet.
52. "Talk" opens the panel and the microphone as the menu does, also without Claude Code or the microphone permission: not tried yet.
53. The countdown runs while the tab is open, and Activity Monitor with a pause running and the tab shut: not tried yet.
54. Health and cycles against System Settings, and the watts while charging, full and unplugged: not tried yet.
55. The "Old screens wait" line on battery, on power and in Low Power Mode: not tried yet.
56. The outline of a paused recording is seen in the closed notch, and VoiceOver says "recording paused": not tried yet.
57. A real click reaches none of the three buttons for the 0.6 s, and a synthetic one never does: not tried yet.

What is playing, only tried in tests with a pretend notification centre, running apps and sender, and in offscreen pictures. No
Apple event has been sent to Music or Spotify, and no real notification has been heard:

58. Music's notification arrives on macOS 27 with skymac not in front, with title, artist and state: not tried yet.
59. Spotify's notification, the same (it is not installed on this Mac): not tried yet.
60. The first click on a button: macOS's question, its words, and that the track then changes: not tried yet.
61. Previous, play or pause and next in Music, and in Spotify, whose codes are from its public scripting dictionary: not tried yet.
62. "Don't Allow": the buttons go and the line shows, and after a yes in System Settings they work again: not tried yet.
63. Quitting the app takes the row away, and nothing starts Music or Spotify: not tried yet.
64. The title searched for in the screen history, recorded with the first tab open: not tried yet.
65. A click on a button in the panel that is never key, and VoiceOver on the row: not tried yet.

The motion between shut and open, only tried in tests with a window that is never shown, and in drawn moments:

66. Opening, shutting and turning round halfway look smooth, without a jump at the start or the end: not tried yet.
67. A click beside the shape while it moves goes to the app below: not tried yet.
68. With Reduce Motion the notch is there at once: not tried yet.
