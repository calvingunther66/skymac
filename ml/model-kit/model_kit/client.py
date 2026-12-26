"""The model's side. It hides the socket, so that a model is a class with a card and one method."""

import contextlib
import json
import os
import socket
import sys
import threading
import traceback
from collections import deque
from dataclasses import dataclass, field, replace
from types import GeneratorType

from .messages import LINE_BYTES, VERSION, Bad, check, read, write

NEWEST = {"plan", "answer", "control"}  # jobs where an old screen is of no use once there is a newer one
KEPT = 16                               # screens that wait for a model that wants every one of them


@dataclass(frozen=True)
class Card:
    id: str
    jobs: set
    senses: set
    place: str = "thisMac"

    def json(self):
        return {"id": self.id, "jobs": sorted(self.jobs), "senses": sorted(self.senses), "place": self.place}


@dataclass(frozen=True)
class Element:
    id: str
    role: str
    name: str
    frame: tuple                    # x, y, width and height, from 0 to 1 of the view
    value: str | None = None        # never there for a password field
    enabled: bool = True
    layer: str | None = None        # "sheet", "menu" and so on, if it lies on top


@dataclass(frozen=True)
class Picture:
    format: str                     # "jpeg", or "bgra": rows from the top, four bytes a pixel, no gaps
    width: int
    height: int
    data: bytes


@dataclass(frozen=True)
class Screen:
    n: int
    at: float                       # seconds since the session opened
    options: list | None = None     # if there, skymac wants one of these
    app: str = ""
    window: str = ""
    view: dict | None = None
    elements: list = field(default_factory=list)
    picture: Picture | None = None
    pointer: tuple | None = None
    results: list = field(default_factory=list)


# What `see` gives back

def pick(option: str): return {"pick": option}
def scores(by_option: dict): return {"scores": by_option}
def propose(**step): return {"propose": step}
def text(words: str): return {"text": words}
def done(words: str = ""): return {"done": words}


class Model:
    """Set `card`, and answer in `see`. Each session has its own thread, so put a lock around what cannot run twice at once."""

    card: Card
    every = False       # True: `see` and `newer` get every screen also in plan, answer and control, except that only the last 16 are kept

    def see(self, session: "Session", screen: Screen):
        """Called for each screen. Return an output, return nothing, or yield several outputs."""
        raise NotImplementedError


class Session:
    """One question or one long run. `memory` is the model's own, for what it wants to keep from screen to screen."""

    def __init__(self, id, job, goal, time_limit, every=False):
        self.id, self.job, self.goal, self.time_limit = id, job, goal, time_limit
        self.memory = {}
        self.waiting = set()        # the numbers of your steps whose result you have not seen yet
        self._outputs, self._seen = 0, 0
        self._keep = None if job not in NEWEST else KEPT if every else 1
        self._screens = deque()
        self._changed = threading.Condition()
        self._over = False

    @property
    def ended(self):
        """Look at this during long work, and give up when it is true."""
        return self._over

    def newer(self) -> list:
        """The screens that have arrived since the last one you got, the oldest first, without waiting. What you send from then on is based on the last of them."""
        with self._changed:
            return [self._hand_over() for _ in range(len(self._screens))]

    def _hand_over(self):
        screen = self._screens.popleft()
        self._seen = screen.n
        self.waiting -= {r["output"] for r in screen.results}
        return screen

    def _add(self, screen):
        with self._changed:
            self._screens.append(screen)
            while self._keep and len(self._screens) > self._keep:
                # The screen goes, and what became of the steps is kept.
                old = self._screens.popleft()
                self._screens[0] = replace(self._screens[0], results=old.results + self._screens[0].results)
            self._changed.notify()

    def _end(self):
        with self._changed:
            self._over = True
            self._changed.notify()

    def _next(self):
        with self._changed:
            self._changed.wait_for(lambda: self._over or self._screens)
            return None if self._over else self._hand_over()


class Refused(Exception):
    """skymac did not let the model in."""

    def __init__(self, code, message):
        super().__init__(f"{code}: {message}")
        self.code = code


def run(model: Model, file: str | None = None):
    """Connects, and works until skymac hangs up. `file` is what skymac wrote for this model, by default the one in SKYMAC_MODEL."""
    with open(file or os.environ["SKYMAC_MODEL"], encoding="utf-8") as f:
        given = json.load(f)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as line:
        line.connect(given["socket"])
        with line.makefile("rb", 1 << 16) as incoming:
            _Connection(model, line, incoming).run(given["key"])


class _Connection:
    def __init__(self, model, line, incoming):
        self.model, self.line, self.incoming, self.sessions = model, line, incoming, {}
        self.writing = threading.Lock()

    def run(self, key):
        self.send({"type": "hello", "versions": [VERSION], "key": key, "card": self.model.card.json()})
        try:
            while (message := self.receive()) is not None:
                self.take(message)
        finally:
            for session in self.sessions.values():
                session._end()

    def send(self, message):
        check(message, "model")
        data = write(message)
        with self.writing:
            self.line.sendall(data)

    def receive(self):
        """The next message, or nothing once skymac has hung up."""
        try:
            line = self.incoming.readline(LINE_BYTES + 2)
            if not line.endswith(b"\n"):
                return None
            message = read(line[:-1])
            try:
                check(message, "skymac")
            except Bad as bad:
                if bad.code != "unknown_type":
                    raise
                return {"type": "unknown"}
            if "picture" in message:
                message["data"] = self.incoming.read(message["picture"]["bytes"])
                if len(message["data"]) < message["picture"]["bytes"]:
                    return None
            return message
        except ConnectionError:
            return None

    def take(self, m):
        session = self.sessions.get(m.get("session"))
        match m["type"]:
            case "open":
                session = self.sessions[m["session"]] = Session(m["session"], m["job"], m["goal"], m["time_limit"], self.model.every)
                threading.Thread(target=self.work, args=(session,), daemon=True).start()
            case "observe" if session:
                session._add(_screen(m))
            case "close" if session:
                del self.sessions[session.id]
                session._end()
            case "error" if m["code"] in ("version", "key", "card", "busy"):
                raise Refused(m["code"], m["message"])
            case "error":
                print(f"skymac: {m['code']}: {m['message']}", file=sys.stderr)

    def work(self, session):
        try:
            while screen := session._next():
                answer = self.model.see(session, screen)
                for output in answer if isinstance(answer, GeneratorType) else [answer]:
                    if session.ended:
                        return
                    if output is not None:
                        session._outputs += 1
                        if "propose" in output:
                            session.waiting.add(session._outputs)
                        self.send({"type": "output", "session": session.id, "n": session._outputs, "seen": session._seen, **output})
        except OSError:
            session._end()      # skymac has gone
        except Exception as problem:
            traceback.print_exc()
            if not session.ended:
                # The kind of problem and not its text, which could hold what was on the screen.
                with contextlib.suppress(OSError):
                    self.send({"type": "error", "session": session.id, "code": "cannot", "message": type(problem).__name__})


def _screen(m):
    known = Element.__dataclass_fields__
    elements = [Element(**{k: tuple(v) if k == "frame" else v for k, v in e.items() if k in known}) for e in m.get("elements", [])]
    p = m.get("picture")
    return Screen(
        n=m["n"], at=m["at"], options=m.get("options"), app=m.get("app", ""), window=m.get("window", ""), view=m.get("view"), elements=elements,
        picture=Picture(p["format"], p["width"], p["height"], m["data"]) if p else None,
        pointer=(m["pointer"]["x"], m["pointer"]["y"]) if "pointer" in m else None, results=m.get("results", []))
