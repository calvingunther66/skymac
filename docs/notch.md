# The notch

A dark notch that hangs from the middle of the top edge of the main screen, for as long as skymac runs. It is drawn: this Mac
has none of its own. It is the pill and more, in one window, one view and one model (`Island`).

## States

| State | Size in points | When |
|---|---|---|
| At rest | 192 x the menu bar's height | Nothing happens: the cursor, a blue cell while the screen is recorded, the battery |
| Lip | 64 x 6 | The menus of the app in front reach under it, the menu bar is hidden, or "Small lip" is chosen |
| Activity | 200 to 360 x the menu bar's height | skymac does something, or extra access lasts |
| Open | 360, at most 300 high | The pointer rests on it for 0.35 s, or a click, which pins it |
| Gone | | A full-screen app, or an approval card |

While the menus are in the way and skymac does something, it is the pill below the menu bar, as before. Switched off, there is
only that pill. A click anywhere else shuts it. It is never the key window, and it never opens by itself.

"Show what skymac is doing", when off, leaves the notch at rest during a request, and the open notch says nothing about it.

The settings are on the Notch page: show it, open on hover or click, full or small lip, the battery when closed. The status
menu has "Show the Notch".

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

Charge, charging, time to empty or full, the charger's rating, Low Power Mode and heat, from the public power source calls.
They are read when macOS says that something changed, with no timer. Temperature, health and watts into the battery are not
shown.

## Opening, and the two tabs

It always opens on Power. The clipboard list shows only after a click on the Clipboard tab. While skymac works, has tasks out of
sight or watches a lesson, the tab says "Hidden while skymac works." ("Hidden for now." with "Show what skymac is doing" off)
and the list is not in the view tree. With tasks beside, the tabs have no body, so that End is never pushed out of sight. Buttons and rows take no press for 0.6 s after they appear.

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
