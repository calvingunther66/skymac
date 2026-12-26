"""A stand-in for a model that takes over one job, `choose`. One rule and no learning: pick the control whose whole name was said."""

import re

from .client import Card, Model, pick, run


def words(text):
    return re.findall(r"\w+", text.lower().replace("'", "").replace("’", ""))


class NameMatch(Model):
    card = Card(id="name-match", jobs={"choose"}, senses={"elements"})

    def see(self, session, screen):
        if screen.options is None:
            return None
        said = set(words(session.goal))
        names = {e.id: words(e.name) for e in screen.elements if e.id in screen.options}
        fits = {id: len(name) for id, name in names.items() if name and said.issuperset(name)}
        best = [id for id, length in fits.items() if length == max(fits.values())]
        # Two that fit equally well are as good as none: a guess would be a wrong click.
        return pick(best[0] if len(best) == 1 else "none")


if __name__ == "__main__":
    run(NameMatch())
