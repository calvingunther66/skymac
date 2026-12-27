# Working out of sight

skymac can work in Calculator or TextEdit on a display of its own that nobody sees, so that no window comes over what you do.
It is experimental and off at first: **Settings → Safety → Let skymac work in small apps out of sight**. Turning it on takes a real click.
**Reset All** turns it off. It is a stored setting, so another program that runs as you could set it too. That gives such a program no way
into skymac by itself.

**Not tried yet: nothing of this has made a real display or started a real app.** The rules are tested against a pretended Mac. The tests
against the real one (`SKYMAC_DISPLAY_TEST=1 scripts/test.sh`) are written and have not been run. Run them only while you are at the Mac.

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
- No window of the app is minimised there, as it would go to the Dock on your screen.

It ends with the request, **Stop**, Escape twice, a locked screen, sleep, another user, a changed screen setup, short memory and quitting skymac.
The recorder leaves the display out.

## Limits

- Only Calculator and TextEdit, and only when the app is not open yet.
- One app at a time. It is refused when memory is short.
- Sound and the clipboard are shared with what you do.
- It uses `CGVirtualDisplay`, a part of macOS that Apple does not document. An update of macOS can break it. After two failed checks in a row
  skymac turns it off and says why.
- If skymac crashes or is force quit, macOS moves the app's window to your screen. At its next start skymac puts it back where it was first.

## What was tried

On 2026-12-26, on macOS 27.4, with throwaway programs and not with the code above:

- Making the display left the main display, your windows, the front app and the pointer as they were.
- With a small helper making it, it was gone 0.14 s after skymac was killed.
- Calculator, started hidden, moved there and then shown, was on the real screen in 0 of 3,963 looks.
- Pressing, clicking by place, typing, keys, scrolling, a sheet and a picture of the window worked there, in a test app and in Calculator.

Not tried: TextEdit, save panels, menus, Spaces, the lid, lock, sleep, a second real display, and what it costs in memory.
