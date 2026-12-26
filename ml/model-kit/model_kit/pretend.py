"""skymac's side, for tests and for the bench. It acts on nothing and has no gate: the real ones are in Swift.

`Desk` decides what becomes of each message. The Swift side has to decide the same, which golden/conversations.json tests."""

import contextlib
import hmac
import json
import os
import queue
import secrets
import shutil
import socket
import tempfile
import threading
import time
from collections import deque
from dataclasses import dataclass, field, replace
from pathlib import Path

from .messages import KINDS, LINE_BYTES, VERSION, Bad, check, need, read, write

MISTAKES = 10                   # within a minute, then skymac hangs up
LINES = 500                     # within a second, and one more hangs up
SESSIONS = 8                    # open at once
WAITING = 8                     # steps that may wait for their turn
USELESS = 50                    # steps in a row that did not work, then the session closes
TEXT_BYTES = 100_000            # of text for a whole session
STALE = 1.0                     # seconds that a place on the screen still counts once a newer screen was sent
ONE_ANSWER = {"route", "choose", "judge", "ground"}
ANSWERS = {
    "route": {"scores", "pick"}, "choose": {"scores", "pick"}, "judge": {"scores", "pick"}, "ground": {"propose", "pick"},
    "plan": {"propose", "done"}, "answer": {"text", "done"}, "control": {"propose", "done"},
}


@dataclass
class Choice:
    """A model that the person added: its key, the card they agreed to and the jobs they gave it. Without a card they have not agreed yet."""
    key: str
    card: dict | None = None
    jobs: list = field(default_factory=list)
    any_card: bool = False      # only for the bench, which nobody asks: it takes the card and all its jobs as they come


@dataclass(frozen=True)
class Ruling:
    what: str                   # welcome, take, run, drop, gave_up, error, or what became of a step
    code: str | None = None     # of the error to send
    why: str = ""
    close: str | None = None    # the reason, if the session ends here
    dropped: tuple = ()         # its steps without a result, which are not carried out any more
    hang_up: bool = False
    message: dict | None = None


@dataclass
class _Session:
    job: str
    until: float
    shown: int = 0
    screens: dict = field(default_factory=dict)     # n: (when it was sent, its options, its elements, whether places on it count)
    elements: dict = field(default_factory=dict)    # as they were last sent
    last: int = 0
    steps: dict = field(default_factory=dict)       # n: output. Without a result yet, the oldest first. A `done` may be the last of them
    owed: list = field(default_factory=list)        # results that the next screen has to carry
    knows: int = 0                                  # the first screen that tells of the last step that did not work
    useless: int = 0
    text: int = 0
    over: bool = False


class Desk:
    """One connection. `connected` is shared by all of them, since a model may be connected only once.

    It leaves out what needs a gate or a person: which step of all sessions comes first, and the time limit that stands still during a question."""

    def __init__(self, chosen: dict, connected: set, clock=time.monotonic):
        self.chosen, self.connected, self.clock = chosen, connected, clock
        self.id, self.jobs, self.senses, self.sessions = None, [], [], {}
        self.mistakes, self.lines = deque(maxlen=MISTAKES), deque(maxlen=LINES)

    # What the model sends

    def take(self, line: bytes) -> Ruling:
        """What to do with a line from the model."""
        message, now = {}, self.clock()
        if len(self.lines) == LINES and now - self.lines[0] < 1:
            return Ruling("error", code="too_many", why=f"more than {LINES} messages in a second", hang_up=True)
        self.lines.append(now)
        try:
            message = read(line)
            check(message, "model")
            if self.id is None:
                return self._hello(message)
            need(message["type"] != "hello", "a second hello")
            session = self.sessions.get(message.get("session"))
            if not session or session.over:
                return Ruling("drop", message=message)      # it crossed with the close
            if message["type"] == "error":
                return self._end(session, "gave_up", "gave_up", message)
            if now > session.until:
                return self._end(session, "time_limit", "drop", message)
            if "done" in session.steps.get(session.last, {}):
                return Ruling("drop", message=message)      # it said that it was done
            return self._output(session, message)
        except Bad as bad:
            self.mistakes.append(now)
            hang_up = self.id is None or bad.code == "too_large" or len(self.mistakes) == MISTAKES and now - self.mistakes[0] <= 60
            session = self.sessions.get(message.get("session")) if isinstance(message.get("session"), str) else None
            ruling = Ruling("error", message=message)
            if message.get("type") == "output" and session and not session.over:
                ruling = self._end(session, "bad_output", "error", message)
            return replace(ruling, code=bad.code, why=str(bad), hang_up=hang_up)

    def _hello(self, message):
        need(message["type"] == "hello", "the first message is a hello")
        card = message["card"]
        choice = self.chosen.get(card["id"])
        if VERSION not in message["versions"]:
            raise Bad(f"this skymac speaks version {VERSION}", "version")
        # The same answer for an unknown model and a wrong key.
        if not choice or not hmac.compare_digest(choice.key.encode(), message["key"].encode()):
            raise Bad("not a model that was added in skymac's settings", "key")
        if not choice.any_card and not (choice.card and _same(choice.card, card)):
            raise Bad("nobody has agreed to this card yet. See skymac's settings", "card")
        if card["id"] in self.connected:
            raise Bad("this model is connected already", "busy")
        self.id, self.senses = card["id"], card["senses"]
        self.connected.add(self.id)
        self.jobs = sorted(card["jobs"] if choice.any_card else set(choice.jobs) & set(card["jobs"]))
        return Ruling("welcome", message=message)

    def _output(self, session, message):
        kind = next(k for k in KINDS if k in message)
        n, seen, value = message["n"], message["seen"], message[kind]
        need(n > session.last, "n goes up with each output")
        need(seen in session.screens, "seen is no screen of this session")
        need(kind in ANSWERS[session.job], f"{kind} is no answer to {session.job}")
        session.last = n
        _, options, elements, has_view = session.screens[seen]
        if kind == "pick":
            need(options and value in options, "the pick is not one of the options")
        if kind == "scores":
            need(options and set(value) <= set(options), "a score for something that is not one of the options")
        if kind in ("text", "done"):
            session.text += len(value.encode())
            need(session.text <= TEXT_BYTES, f"more than {TEXT_BYTES} bytes of text")
        if kind == "propose":
            need(session.job != "ground" or value.keys() & {"press", "click"}, "ground answers with press or click")
            need(all(id in elements for id in _named(value)), "a step on something that is not on that screen")
            need(has_view or not value.keys() & {"click", "path"}, "a place on a screen without a view")
        if session.job in ONE_ANSWER:
            return self._end(session, "finished", "take", message)
        if kind == "text":
            return Ruling("take", message=message)
        if seen < session.knows:
            return self._result(session, message, "skipped")    # the model could not know yet that a step before it did not work
        if kind == "propose":
            if problem := self._outdated(session, message):
                return self._result(session, message, problem)
            if "path" in value:
                for old in [m for m in session.steps.values() if "path" in m["propose"]]:
                    self._result(session, old, "replaced")
            if len(session.steps) >= WAITING:
                session.knows = session.shown + 1
                return self._result(session, message, "skipped")
        elif not session.steps:
            return self._end(session, "finished", "take", message)
        session.steps[n] = message
        return Ruling("take", message=message)

    # What becomes of its steps

    def turn(self, name, n) -> Ruling:
        """Just before step `n` is carried out, and again once the person has said yes to it. Only `run` lets it go on."""
        session = self.sessions[name]
        if session.over or n not in session.steps:
            return Ruling("drop")
        if self.clock() > session.until:
            return self._end(session, "time_limit", "drop")
        problem = self._outdated(session, session.steps[n])
        return self._result(session, session.steps[n], problem) if problem else Ruling("run")

    def became(self, name, n, result, why=None) -> Ruling:
        """What the hands and the gate made of step `n`: done, failed, refused or declined."""
        session = self.sessions[name]
        if session.over or n not in session.steps:
            return Ruling("drop")
        if result == "declined":
            return self._end(session, "declined", "declined")
        return self._result(session, session.steps[n], result, why)

    def _outdated(self, session, message):
        """What was on the screen in `seen` has to be there still. The newest screen alone would only be compared with itself."""
        step, seen = message["propose"], message["seen"]
        newer = [when for n, (when, *_) in session.screens.items() if n > seen]
        if step.keys() & {"click", "path"}:
            return "late" if newer and self.clock() - min(newer) > STALE else None
        then = session.screens[seen][2]
        return "failed" if any(_changed(then[id], session.elements.get(id)) for id in _named(step)) else None

    def _result(self, session, message, result, why=None):
        n = message["n"]
        session.steps.pop(n, None)
        session.owed.append({"output": n, "result": result} | ({"why": why} if why else {}))
        if result == "done":
            session.useless = 0
        elif result != "replaced":
            session.useless += 1
            # What was sent after it counted on it. A path stands for itself.
            if result != "skipped" and "path" not in message["propose"]:
                session.knows = session.shown + 1
                for later in [k for k in session.steps if k > n]:
                    del session.steps[later]
                    session.owed.append({"output": later, "result": "skipped"})
                    session.useless += 1
            if session.useless >= USELESS:
                return self._end(session, "bad_output", result, message)
        if "done" in next(iter(session.steps.values()), {}):
            return self._end(session, "finished", result, message)
        return Ruling(result, message=message)

    def _end(self, session, reason, what, message=None):
        """However a session ends, its steps without a result are not carried out any more."""
        dropped = tuple(n for n, m in session.steps.items() if "propose" in m)
        session.over = True
        for kept in (session.steps, session.owed, session.screens, session.elements):
            kept.clear()
        return Ruling(what, close=reason, dropped=dropped, message=message)

    # What skymac sends

    def sent(self, message: dict) -> Ruling | None:
        """Takes note of what skymac sends, and raises `Bad` for what it must not send."""
        session = self.sessions.get(message.get("session"))
        match message["type"]:
            case "open":
                need(message["job"] in self.jobs, "the person did not give it this job")
                need(not session, "an id is used once")
                need(sum(not s.over for s in self.sessions.values()) < SESSIONS, f"more than {SESSIONS} sessions at once")
                self.sessions[message["session"]] = _Session(message["job"], self.clock() + message["time_limit"])
            case "observe" if session and not session.over:
                picture = message.get("picture", {}).get("format")
                shown = {"elements": "elements" in message, "pointer": "pointer" in message, "image": picture == "jpeg", "frames": picture == "bgra"}
                need(all(sense in self.senses for sense, there in shown.items() if there), "a sense that is not on the card")
                need(all(r in message.get("results", []) for r in session.owed), "a screen without the results that are due")
                session.owed.clear()
                if "elements" in message:
                    session.elements = {e["id"]: _place(e, message.get("view")) for e in message["elements"]}
                session.shown = message["n"]
                here = session.elements if "elements" in message else {}
                session.screens[message["n"]] = (self.clock(), message.get("options"), here, "view" in message)
            case "close" if session and not session.over:
                return self._end(session, message["reason"], "drop")

    def gone(self):
        self.connected.discard(self.id)


def _named(step):
    """The ids of the elements that a step is about."""
    return [id for id in (step.get("press"), step.get("into"), step.get("scroll", {}).get("over")) if id is not None]


def _place(element, view):
    """What makes an element the same one, with its frame in points. Without a view, a thousandth counts as one."""
    width, height = (view["width"], view["height"]) if view else (1000, 1000)
    x, y, w, h = element["frame"]
    return element["role"], element["name"], (x * width, y * height, w * width, h * height)


def _changed(then, now):
    """As `ElementCheck` in Swift: another role or name, more than a point away, or gone."""
    return now is None or then[:2] != now[:2] or any(abs(a - b) > 1 for a, b in zip(then[2], now[2]))


def _same(a, b):
    return all((set(a[k]) == set(b[k])) if k in ("jobs", "senses") else a[k] == b[k] for k in ("id", "jobs", "senses", "place"))


class Talk:
    """A session, as the test or the bench holds it."""

    def __init__(self, link, id, time_limit):
        self.link, self.id, self.time_limit = link, id, time_limit
        self.began, self.shown, self.reason = time.monotonic(), 0, None
        self._outputs = queue.Queue()

    def show(self, data: bytes = b"", **screen) -> int:
        """Sends a screen with the results that are due, and the bytes of its picture right after the line."""
        with self.link.lock:
            self.shown += 1
            if results := [*screen.get("results", []), *self.link.desk.sessions[self.id].owed]:
                screen["results"] = results
            self.link.send({"type": "observe", "session": self.id, "n": self.shown, "at": round(time.monotonic() - self.began, 3), **screen}, data)
            return self.shown

    def became(self, n, result, why=None):
        """Says what the hands made of step `n`, since there are none here. The model hears of it with the next screen."""
        with self.link.lock:
            ruling = self.link.desk.became(self.id, n, result, why)
            if ruling.close:
                self.close(ruling.close)

    def next(self) -> Ruling | None:
        """What became of the next output, or nothing once the session is over. Then `reason` says why."""
        while True:
            left = self.began + self.time_limit - time.monotonic()
            try:
                ruling = self._outputs.get(timeout=max(left, 0))
            except queue.Empty:
                self.close("time_limit")
                continue
            if isinstance(ruling, str):
                self.reason = self.reason or ruling
                self._outputs.put(ruling)       # for whoever asks again
                return None
            return ruling

    def close(self, reason="cancelled"):
        if not self.reason:
            self.reason = reason
            self.link.send({"type": "close", "session": self.id, "reason": reason})
            self._outputs.put(reason)


class _Link:
    """A connection: it reads what the model sends, and lets the desk decide."""

    def __init__(self, owner, line):
        self.owner, self.line = owner, line
        self.desk = Desk(owner.chosen, owner.connected)
        self.lock, self.talks, self.lost = threading.RLock(), {}, False

    def send(self, message, data=b""):
        check(message, "skymac")
        with self.lock:
            self.desk.sent(message)
            with contextlib.suppress(OSError):      # the reader notices, and ends the sessions
                self.line.sendall(write(message) + data)

    def open(self, job, goal, time_limit):
        with self.lock:
            talk = Talk(self, f"s{len(self.talks) + 1}", time_limit)
            self.send({"type": "open", "session": talk.id, "job": job, "goal": goal, "time_limit": time_limit})
            self.talks[talk.id] = talk
            if self.lost:
                talk._outputs.put("lost")
        return talk

    def serve(self):
        with contextlib.suppress(OSError), self.line.makefile("rb", 1 << 16) as incoming:
            while (line := incoming.readline(LINE_BYTES + 2)).endswith(b"\n") or len(line) > LINE_BYTES:
                if not self.answer(line.removesuffix(b"\n")):
                    break
        with self.lock:
            self.lost = True
            if self.desk.id:
                self.desk.gone()
            for talk in self.talks.values():
                talk._outputs.put("lost")
        with contextlib.suppress(OSError):
            self.line.shutdown(socket.SHUT_RDWR)
        self.line.close()

    def answer(self, line) -> bool:
        with self.lock:
            ruling = self.desk.take(line)
            name = (ruling.message or {}).get("session")
            talk = self.talks.get(name) if isinstance(name, str) else None
            if ruling.what == "welcome":
                self.send({"type": "welcome", "version": VERSION, "jobs": self.desk.jobs})
                self.owner.welcomed.put(self)
            if ruling.code:
                self.send({"type": "error", **({"session": name} if talk else {}), "code": ruling.code, "message": ruling.why})
            if talk and ruling.what != "drop" and not talk.reason:
                talk._outputs.put(replace(ruling, message={**ruling.message, "arrived": time.monotonic()}))
            if talk and ruling.close:
                talk.close(ruling.close)
            return not ruling.hang_up


class Pretend:
    """A skymac with a socket and nothing behind it. `file` is what the model gets in SKYMAC_MODEL.

    `card` is the one that was agreed to, and `jobs` those that were given, by default all on it. It does not limit how many connect or how long
    they take to say hello."""

    def __init__(self, id: str, card: dict | None = None, jobs: list | None = None, any_card: bool = False):
        jobs = card["jobs"] if card and jobs is None else jobs or []
        self.chosen = {id: Choice(secrets.token_hex(32), card, jobs, any_card)}
        self.connected, self.welcomed, self.lines = set(), queue.Queue(), []
        self.folder = Path(tempfile.mkdtemp(prefix="sk"))       # only its owner may enter
        path = str(self.folder / "s")
        if len(path.encode()) > 103:
            shutil.rmtree(self.folder)
            raise ValueError("macOS allows 103 bytes for the path of a socket. Set TMPDIR to a shorter folder.")
        self.listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.listener.bind(path)
        self.listener.listen(8)
        self.file = self.folder / "model.json"
        with open(os.open(self.file, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
            json.dump({"id": id, "key": self.chosen[id].key, "socket": path}, f)
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self):
        while True:
            try:
                line, _ = self.listener.accept()
            except OSError:
                return
            self.lines.append(line)
            threading.Thread(target=_Link(self, line).serve, daemon=True).start()

    def model(self, timeout: float = 20) -> _Link:
        """Waits until the model has connected."""
        return self.welcomed.get(timeout=timeout)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.listener.close()
        for line in self.lines:
            with contextlib.suppress(OSError):
                line.shutdown(socket.SHUT_RDWR)
        shutil.rmtree(self.folder, ignore_errors=True)
