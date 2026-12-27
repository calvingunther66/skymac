"""An example for `control`: it watches frames and steers the pointer to a bright spot, also while the spot moves.

There is no question, no text and no list of options in it. A real model would put its network where `spot` is."""

from .client import Card, Model, done, propose, run

BRIGHT = 200
CLOSE = 0.03


def spot(picture):
    """The middle of the bright pixels, from 0 to 1, or nothing. It looks at about 64 columns, which is enough for a spot."""
    step = max(1, picture.width // 64)
    found = [(x, y) for y in range(0, picture.height, step) for x in range(0, picture.width, step)
             if min(picture.data[(at := (y * picture.width + x) * 4):at + 3]) >= BRIGHT]
    if not found:
        return None
    return tuple((sum(p[i] for p in found) / len(found) + 0.5) / size for i, size in enumerate((picture.width, picture.height)))


def inside(share):
    return min(max(share, 0), 1)


class Follow(Model):
    card = Card(id="follow", jobs={"control"}, senses={"frames", "pointer"})

    def see(self, session, screen):
        if not screen.picture or screen.picture.format != "bgra" or not screen.pointer:
            return None
        now = spot(screen.picture)
        before, session.memory["spot"] = session.memory.get("spot"), now
        if not now:
            return None
        (x, y), (px, py) = now, screen.pointer
        if abs(x - px) < CLOSE and abs(y - py) < CLOSE:
            return done("the pointer is on the spot")
        if before:
            # Aim where the spot will be at the next frame.
            x, y = (2 * a - b for a, b in zip(now, before))
        return propose(path=[[inside(px + (x - px) * i / 4), inside(py + (y - py) * i / 4), i * 0.02] for i in range(5)])


if __name__ == "__main__":
    run(Follow())
