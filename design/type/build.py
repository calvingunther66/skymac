"""Builds Skymac Pixel from skymac-pixel.txt. Needs fontTools.

    python3 design/type/build.py        # writes site/fonts/skymac-pixel.woff

The em is 16 cells, so type set at a multiple of 16 px lands on whole pixels.
"""
import pathlib
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

HERE = pathlib.Path(__file__).parent
CELL = 64  # font units


def read():
    glyphs, now = {}, None
    for line in (HERE / "skymac-pixel.txt").read_text().splitlines():
        if line.startswith("= "):
            names, top = line[2:].rsplit(" ", 1)
            now = (int(top), [])
            for c in names:
                glyphs[c] = now
        elif now and line and set(line) <= {"#", "."}:
            now[1].append(line)
    return glyphs


def outline(top, rows):
    """Walks round the filled cells, so neighbours share no edge and no seam can show."""
    cells = {(x, top - i) for i, row in enumerate(rows) for x, c in enumerate(row) if c == "#"}
    edges = {}
    for x, y in cells:
        for near, a, b in (
            ((x - 1, y), (x, y), (x, y + 1)), ((x, y + 1), (x, y + 1), (x + 1, y + 1)),
            ((x + 1, y), (x + 1, y + 1), (x + 1, y)), ((x, y - 1), (x + 1, y), (x, y)),
        ):
            if near not in cells:
                edges.setdefault(a, []).append(b)
    loops = []
    while edges:
        start = at = next(iter(edges))
        loop, came = [], None
        while True:
            choices = edges[at]
            if came and len(choices) > 1:
                # Two cells touch at a corner: turn right, so each keeps its own outline.
                right = (came[1], -came[0])
                go = next((c for c in choices if (c[0] - at[0], c[1] - at[1]) == right), choices[0])
            else:
                go = choices[0]
            choices.remove(go)
            if not choices:
                del edges[at]
            step = (go[0] - at[0], go[1] - at[1])
            if step != came:
                loop.append(at)
            came, at = step, go
            if at == start:
                break
        loops.append(loop)
    return loops


def main():
    source = read()
    order, cmap, drawn, widths = [".notdef", "space"], {32: "space", 160: "space"}, {}, {}
    empty = TTGlyphPen(None).glyph()
    drawn[".notdef"] = drawn["space"] = empty
    widths[".notdef"] = widths["space"] = (4 * CELL, 0)
    for char, (top, rows) in source.items():
        name = f"uni{ord(char):04X}"
        pen = TTGlyphPen(None)
        for loop in outline(top, rows):
            pen.moveTo(tuple(v * CELL for v in loop[0]))
            for point in loop[1:]:
                pen.lineTo(tuple(v * CELL for v in point))
            pen.closePath()
        order.append(name)
        cmap[ord(char)] = name
        drawn[name] = pen.glyph()
        widths[name] = ((max(map(len, rows)) + 1) * CELL, 0)
    font = FontBuilder(16 * CELL, isTTF=True)
    font.setupGlyphOrder(order)
    font.setupCharacterMap(cmap)
    font.setupGlyf(drawn)
    font.setupHorizontalMetrics({n: (w, getattr(drawn[n], "xMin", 0) if drawn[n].numberOfContours else 0) for n, (w, _) in widths.items()})
    font.setupHorizontalHeader(ascent=12 * CELL, descent=-4 * CELL)
    font.setupNameTable({"familyName": "Skymac Pixel", "styleName": "Regular", "version": "1.0"})
    font.setupOS2(sTypoAscender=12 * CELL, sTypoDescender=-4 * CELL, sTypoLineGap=0, usWinAscent=12 * CELL, usWinDescent=4 * CELL, sxHeight=7 * CELL, sCapHeight=10 * CELL)
    font.setupPost()
    font.font.flavor = "woff"
    out = HERE.parent.parent / "site/fonts/skymac-pixel.woff"
    font.save(out)
    print(out, out.stat().st_size, "bytes,", len(cmap), "characters")


main()
