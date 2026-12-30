# skymac's identity

## The idea

**A warm cursor in a cool sky.** The sky is made of cells, dithered from violet to blue. It stands for the screen, for
memory and for thinking. The cursor is DeskDive's orange arrow, redrawn in cells, and it is the only warm thing.
So colour says one thing, always:

| Temperature | Means | Where |
|---|---|---|
| **Warm**, orange | Something is live: the microphone is open, a control is being pressed, you are being asked, you are being watched | Cursor, outline of the pressed control, Allow |
| **Cool**, violet and blue | It is thinking, reading, remembering or learning. Nothing is touched | Cursor, shimmer, skills, History |
| **Grey** | Nothing is happening | Idle, stopped |

If orange shows and nothing is live, that is a bug.

**Where it comes from.** The arrow, its three oranges and its white rim follow `deskdive/src/overlay/macos/stage.m`: a
swept arrowhead with corners at (0, 0), (5.6, 18.6), (9.4, 9.4) and (18.6, 5.6), filled from `#FF8C45` to `#F5541A`, with
`#FF6B2C` for the glow and the ring. Low-resolution violet with a travelling shimmer and a pixel ripple is the *feel* of
Claude Code's ultracode, as described in public write-ups. No artwork, wordmark or mascot of Anthropic's is used, and nothing should
suggest that Anthropic made or endorses skymac.

## Colour

Contrast is on paper / on card (WCAG 2, computed). Paper is `#F3F2FD` and `#100D26`; card is `#FFFFFF` and `#1B1640`.

| Role | Light | Contrast | Dark | Contrast |
|---|---|---|---|---|
| Ink, for text | `#1A1440` | 15.54 / 17.24 | `#F1EFFF` | 16.73 / 15 |
| Soft, for quiet text | `#544D80` | 6.88 / 7.64 | `#B4ADD9` | 8.96 / 8.03 |
| Violet: thinking, learning, links | `#5A3DE0` | 5.96 / 6.61 | `#A08CFF` | 6.94 / 6.22 |
| Blue: memory, focus ring | `#2F5AE0` | 5.17 / 5.74 | `#7EA6FF` | 7.93 / 7.11 |
| Orange words | `#B83C12` | 5.13 / 5.69 | `#FF8C55` | 8.25 / 7.39 |
| Orange cells and outlines | `#FF6B2C` | 2.56 / 2.84 | `#FF6B2C` | 6.67 / 5.98 |
| Edges | `#8B83C4` | 3.08 / 3.42 | `#6A5FB0` | 3.5 / 3.14 |

- White on `#C9441E` (Allow, tags) is 4.85. White on `#FF6B2C` is only 2.84, so never put words on it.
- `#FF6B2C` on white is under 3 to 1. An orange mark therefore never carries a meaning alone: its shape, a label or a sentence says it too.
- Text on the sky stays on the first four levels of the light ramp (6.58 or more) or the first six of the dark one (4.96 or more).
- In the app, windows, text and buttons use the system's colours. Only the roles above are ours. See [tokens.json](tokens.json).

## Type

- **Skymac Pixel** is drawn for this project (`type/skymac-pixel.txt`, one character per cell; `type/build.py` makes the font). Heavy stems are 2 cells,
  thin strokes 1, x-height 7, capitals 10. It is for the name, headings and short labels on the site.
  **Set it only at multiples of 16 px**, or its cells blur. It covers basic Latin: no accents yet.
- **The system font** is for everything that is read, and for all text in the app. No pixel type in the app.

## Cells

1. **A cell is a whole number of points and square.** 1 in the menu bar, 2 for the cursor on screen, 3 or 4 for a cursor in a card, 4 for panels and sky, 48 of 1024 in the icon.
2. **Cells do not move between pixels, rotate, stretch or blur.** Things move by whole cells, or the pattern stays put and what it shows changes.
3. **Dither is ordered, 8 x 8.** The denser side is nearer to the thing: a dissolve, a progress bar's end, a frame of History further back.
4. **Only skymac is made of cells.** Other apps, system controls, body text and the approval buttons are smooth. That contrast is how you tell who drew what.
5. **A pixel edge on a card means skymac is speaking:** orange when it asks, violet for something it learned. Ordinary windows have none.

## The cursor

15 x 15 cells: the arrow is 12 x 12, its notch holds a 5 x 5 badge, and a rim one cell wide goes round both.

| State | Fill | Badge | Moves |
|---|---|---|---|
| Idle | White, grey rim | | No |
| Listening | Orange | Three bars | With the voice |
| Thinking | Violet, blue and lilac | | A wave, every 0.12 s |
| Remembering | Blue | Double arrow, back in time | No |
| Speaking | Violet and blue | Sound mark | No |
| Acting | Orange | | Glides to the control, then a ring on the press |
| Waiting for your yes | Orange | Question mark | No. It holds still, on the control it wants |
| Watching, while you teach | White, violet rim | Orange dot, as on a camera | The dot blinks; follows your pointer |
| Stopped | Grey | Square | No |

The menu bar has one colour: an outline at rest, filled while Claude works.

## Motion

- Glide: ease in and out, 0.34 s plus 1.1 ms per point, at most 0.9 s, with a slight arc. The control gets its outline and name *before* the press.
- Press: 0.16 s, then a dithered ring that is gone after about 0.4 s.
- Notch: the outline grows from the closed notch in 0.36 s and shrinks in 0.26 s, ease out, no bounce, with the stepped corners at their size. New contents fade in behind it, old ones are gone before it shrinks. Turned round halfway, it goes on from where it is.
- Shimmer steps every 0.1 s and the sky every 0.125 s. Low frame rates are part of the look, and cheap.
- Nothing runs when nothing moves: no timeline when idle, off screen or hidden.
- **Reduced motion:** the cursor and the notch jump to their place, the ring is one still frame, shimmer and sky are still pictures, and nothing plays by itself. No information is lost.

## Voice

Short, plain sentences. Say what happens and who does it. Name the control: press “Send”. Say what is not done and what is sent to Claude.
No hype, no numbers that were not measured, no promise about work that is not finished: write “being built now”. skymac is always lower case.

## In the app

The Swift is in `../Sources/SkymacLook`: `Theme.swift`, `SkyCursor.swift`, `SkyShimmer.swift` and `SkyCard.swift`. It has no assets.

| Part | Use | In place of |
|---|---|---|
| `SkyCursor(state:cell:level:)` | Voice panel at 3, where its bars follow the voice; approval card at 3; the pointer over a control at 2 | `LevelBars` in the voice panel |
| `SkyShimmer(isActive:)` | Under the status line while the speech model downloads | |
| `IslandView` | The pill below the menu bar while something happens, with the cursor at 2. It has the quiet edge, opens under the pointer, and never asks | |
| Notch (`IslandView`, `NotchView`, `SkyNotchShape`) | Hangs from the top edge: dark paper `#100D26` with dark ink in both looks, square top, stepped bottom corners. A quiet edge one cell wide at the sides and bottom while live or open (the text's colour with Increase Contrast, then also at rest). No shadow, material or motion. The cursor at 1. Beside it a 4-point cell: blue while the screen is recorded, only its outline in the quiet colour while recording is paused or has been turned off or stopped. A low battery is not orange. Open: capsule tabs in one row (`IslandButton`, the chosen one filled), 24-point clipboard and event rows with the age or time in the quiet colour, and `RealClickButton` for "Keep my clipboard", "Show my next events", "Join", "Pause 30 min", "Resume" and "Talk". On the first tab, while Music or Spotify has something: a row with a note in the quiet colour, title and artist on one line, and three `RealClickButton`s with SF Symbols over them for previous, play or pause and next; after macOS's no, one quiet line instead of the buttons | |
| `.skyCard(.asking)` | Approval card. Keep `RealButton` as it is | `.voiceSurface()` there only |
| `.skyCard(.learned)` | One skill in the skills window | |
| `SkyDissolve()` | Top of the skills window | |
| `SkyGlyph.image(working:)` | Status item, with the present `contentTintColor` | The two system symbols in `StatusMenu.swift` |

`SkyColor.act` and `SkyColor.actFill` have the same values as `Color.agent` and `Color.agentFill`. The voice panel keeps its glass and round corners: it is a
place to talk, not a question. When the cursor sits beside words that say the same, hide it from VoiceOver with `.accessibilityHidden(true)`.

## Files

- `icon/AppIcon.icon`: for Icon Composer, in three layers, with a dark version. `Resources/AppIcon.icon` is a copy. `icon/app-icon.svg` is the same, flat.
- `icon/menubar-idle.svg`, `menubar-working.svg`: one colour, 16 x 16.
- `tools/`: redraw the icon and the site's SVGs from the code that draws the page.
- The site is in `../site`. Its social image and touch icon are renders and are not redrawn by the tools.
