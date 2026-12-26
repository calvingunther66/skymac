"""Models against a pretended skymac, over a real socket."""

import json
import os
import socket
import subprocess
import sys
import threading
import time

import pytest

from model_kit import Card, Model, Refused, Screen, Session, done, pick, propose, run, text
from model_kit.follow import Follow
from model_kit.pretend import Pretend
from model_kit.stub import NameMatch

BUTTON = {"id": "e1", "role": "button", "name": "Archive", "frame": [0.1, 0.1, 0.1, 0.1]}
ASK = {"elements": [BUTTON], "options": ["e1", "none"]}
VIEW = {"width": 1000, "height": 800}


@pytest.fixture
def start():
    """Runs a model in a thread and gives back skymac's end of the connection."""
    running = []

    def start(model, **choice):
        skymac = Pretend(model.card.id, **{"card": model.card.json(), **choice})
        running.append(skymac)
        threading.Thread(target=run, args=(model, str(skymac.file)), daemon=True).start()
        return skymac.model(5)

    yield start
    for skymac in running:
        skymac.__exit__()


class Scripted(Model):
    def __init__(self, see, jobs=("choose",), senses=("elements",), every=False):
        self.card = Card(id="scripted", jobs=set(jobs), senses=set(senses))
        self.see, self.every = see, every


def test_stub_in_its_own_process():
    with Pretend("name-match", card=NameMatch.card.json()) as skymac:
        process = subprocess.Popen([sys.executable, "-m", "model_kit.stub"], env={**os.environ, "SKYMAC_MODEL": str(skymac.file)})
        try:
            talk = skymac.model().open("choose", "archive this message", 5)
            talk.show(**ASK)
            assert talk.next().message["pick"] == "e1"
            assert talk.next() is None and talk.reason == "finished"
        finally:
            process.terminate()
            process.wait()


def test_several_sessions_at_once(start):
    both = threading.Barrier(2, timeout=5)

    def see(session, screen):
        both.wait()         # passes only if both sessions are inside at the same time
        return pick("e1" if session.goal == "first" else "none")

    link = start(Scripted(see))
    talks = [link.open("choose", goal, 5) for goal in ("first", "second")]
    for talk in talks:
        talk.show(**ASK)
    assert [t.next().message["pick"] for t in talks] == ["e1", "none"]


def test_cancel_stops_the_work(start):
    began, stopped = threading.Event(), threading.Event()

    def see(session, screen):
        began.set()
        while not session.ended:
            time.sleep(0.01)
        stopped.set()
        return pick("e1")

    talk = start(Scripted(see)).open("choose", "archive", 5)
    talk.show(**ASK)
    assert began.wait(5)
    talk.close("cancelled")
    assert stopped.wait(5)
    assert talk.next() is None and talk.reason == "cancelled"


def test_time_limit(start):
    talk = start(Scripted(lambda session, screen: time.sleep(1) or pick("e1"))).open("choose", "archive", 0.2)
    talk.show(**ASK)
    assert talk.next() is None and talk.reason == "time_limit"


def test_a_crash_is_no_answer_and_says_nothing_of_the_screen(start, capfd):
    def see(session, screen):
        if session.goal == "crash":
            raise RuntimeError(screen.elements[0].name)
        return pick("e1")

    link = start(Scripted(see))
    talk = link.open("choose", "crash", 5)
    talk.show(**ASK)
    ruling = talk.next()
    assert ruling.what == "gave_up" and ruling.message["message"] == "RuntimeError"
    # The model is still there for the next question.
    talk = link.open("choose", "archive", 5)
    talk.show(**ASK)
    assert talk.next().message["pick"] == "e1"
    assert "RuntimeError" in capfd.readouterr().err


def test_a_bad_pick_is_no_answer(start):
    talk = start(Scripted(lambda session, screen: pick("e9"))).open("choose", "archive", 5)
    talk.show(**ASK)
    assert talk.next().what == "error"
    assert talk.next() is None and talk.reason == "bad_output"


def test_steps_and_what_became_of_them(start):
    def see(session, screen):
        if not screen.results:
            yield propose(press="e1")
            yield propose(type="tents", into="e1")
        elif screen.results[-1]["result"] == "refused":
            yield done("it was not allowed")

    talk = start(Scripted(see, jobs=["plan"])).open("plan", "archive", 5)
    talk.show(elements=[BUTTON])
    assert [talk.next().message["propose"] for _ in range(2)] == [{"press": "e1"}, {"type": "tents", "into": "e1"}]
    talk.became(1, "done")
    talk.became(2, "refused", "off limits")
    talk.show(elements=[BUTTON])
    assert talk.next().message["done"] == "it was not allowed"
    assert talk.next() is None and talk.reason == "finished"


def test_an_answer_in_pieces(start):
    def see(session, screen):
        yield text("Three ")
        yield text("unread.")
        yield done()

    talk = start(Scripted(see, jobs=["answer"])).open("answer", "how many are unread", 5)
    talk.show(elements=[BUTTON])
    assert "".join(talk.next().message.get("text", "") for _ in range(3)) == "Three unread."


def test_a_picture_can_hold_line_breaks(start):
    data = b"\n{}\n" * 1000
    link = start(Scripted(lambda session, screen: pick("none" if screen.picture and screen.picture.data != data else "e1"), senses=["elements", "image"]))
    talk = link.open("choose", "archive", 5)
    talk.show(data, picture={"format": "jpeg", "width": 10, "height": 10, "bytes": len(data)}, **ASK)
    assert talk.next().message["pick"] == "e1"
    # The message after a picture is found again.
    talk = link.open("choose", "archive", 5)
    talk.show(**ASK)
    assert talk.next().message["pick"] == "e1"


def test_a_slow_control_model_skips_to_the_newest_frame(start):
    seen, busy, read, go = [], threading.Event(), threading.Event(), threading.Event()

    def see(session, screen):
        if session.goal == "marker":
            read.set()
            return None
        seen.append((screen.n, [r["output"] for r in screen.results]))
        busy.set()
        go.wait(5)
        return done() if screen.n == 5 else None

    link = start(Scripted(see, jobs=["control"]))
    talk = link.open("control", "steer", 5)
    talk.show()
    assert busy.wait(5)
    for n in range(2, 6):
        talk.show(results=[{"output": n, "result": "late"}])
    # Messages arrive in order. Once this session has its screen, all the frames before it have been read.
    link.open("control", "marker", 5).show()
    assert read.wait(5)
    go.set()
    assert talk.next().message["done"] == ""
    assert seen == [(1, []), (5, [2, 3, 4, 5])]


def test_a_planner_waits_for_the_result_of_its_step(start):
    seen, busy, old_screen = [], threading.Event(), threading.Event()

    def see(session, screen):
        seen.append((screen.n, len(session.waiting)))
        busy.set()
        while screen.n == 1 and (not session._screens or session._screens[-1].n < 4):
            time.sleep(0.001)   # slow, until the next three have arrived
        if screen.n == 4:
            old_screen.set()
        if session.waiting:
            return None         # this screen does not show yet what the step did
        return propose(press="e1") if screen.n == 1 else done()

    talk = start(Scripted(see, jobs=["plan"])).open("plan", "add one", 5)
    talk.show(elements=[BUTTON])
    assert busy.wait(5)
    for _ in range(3):
        talk.show(elements=[BUTTON])        # a clock in the window, say
    assert talk.next().message["propose"] == {"press": "e1"}
    assert old_screen.wait(5)
    talk.became(1, "done")
    talk.show(elements=[BUTTON])
    assert talk.next().message["done"] == ""
    assert seen == [(1, 0), (4, 1), (5, 0)]


def test_judge_gets_every_screen(start):
    seen, go = [], threading.Event()

    def see(session, screen):
        go.wait(5)
        seen.append(screen.n)
        return pick("yes") if screen.options else None

    talk = start(Scripted(see, jobs=["judge"])).open("judge", "did it work", 5)
    talk.show(elements=[BUTTON])
    talk.show(elements=[BUTTON])
    talk.show(elements=[BUTTON], options=["yes", "no", "none"])
    go.set()
    assert talk.next().message["pick"] == "yes" and seen == [1, 2, 3]


def test_a_model_that_takes_in_every_frame_while_it_answers(start):
    """As a recurrent model would: frames go in while its steps come out."""
    taken, began, go = [], threading.Event(), threading.Event()

    def see(session, screen):
        taken.append(screen.n)
        yield propose(path=[[0, 0, 0], [0.1, 0.1, 0.1]])
        began.set()
        go.wait(5)
        while taken[-1] < 6 and not session.ended:
            taken.extend(s.n for s in session.newer())
            time.sleep(0.001)
        yield propose(path=[[0, 0, 0], [0.2, 0.2, 0.1]])
        yield done()

    talk = start(Scripted(see, jobs=["control"], every=True)).open("control", "", 5)
    talk.show(view=VIEW)
    first = talk.next().message
    assert began.wait(5)
    for _ in range(5):
        talk.show(view=VIEW)
    go.set()
    second = talk.next().message
    assert taken == [1, 2, 3, 4, 5, 6] and (first["seen"], second["seen"]) == (1, 6)


def test_only_so_many_screens_are_kept():
    session = Session("s1", "control", "", 5, every=True)
    for n in range(1, 41):
        session._add(Screen(n=n, at=0, results=[{"output": n, "result": "late"}]))
    kept = session.newer()
    assert [s.n for s in kept] == list(range(25, 41))
    assert [r["output"] for s in kept for r in s.results] == list(range(1, 41))
    assert session.newer() == []


def frame(x, y, width=64, height=40):
    """A dark picture with a bright spot of 5 by 5."""
    data = bytearray(width * height * 4)
    for row in range(max(int(y * height) - 2, 0), min(int(y * height) + 3, height)):
        for column in range(max(int(x * width) - 2, 0), min(int(x * width) + 3, width)):
            at = (row * width + column) * 4
            data[at:at + 4] = b"\xff\xff\xff\xff"
    return bytes(data), {"format": "bgra", "width": width, "height": height, "bytes": len(data)}


def test_control_follows_a_moving_spot(start):
    """Frames in, pointer paths out, with no question, no options and no text."""
    talk = start(Follow()).open("control", "", 20)
    pointer, spot, paths = (0.9, 0.9), (0.2, 0.3), 0
    for _ in range(40):
        data, picture = frame(*spot)
        owed = talk.link.desk.sessions[talk.id].owed[:]
        talk.show(data, view=VIEW, picture=picture, pointer={"x": pointer[0], "y": pointer[1]})
        output = talk.next().message
        if "done" in output:
            break
        # Each path takes the place of the one before, and the model hears of it with the next frame.
        assert owed == ([{"output": output["n"] - 2, "result": "replaced"}] if paths > 1 else [])
        path = output["propose"]["path"]
        assert path[0] == [*pointer, 0]
        paths += 1
        # Only half of it is done when the next path replaces it.
        pointer = tuple(path[len(path) // 2][:2])
        spot = (min(spot[0] + 0.01, 0.6), spot[1])
    assert "done" in output and paths > 2
    # The last path may end before the session does.
    assert talk.reason is None
    talk.became(paths, "done")
    assert talk.reason == "finished"
    assert abs(pointer[0] - spot[0]) < 0.05 and abs(pointer[1] - spot[1]) < 0.05


# Who gets in

def test_a_wrong_key_is_refused(tmp_path):
    with Pretend("name-match") as skymac:
        copy = tmp_path / "model.json"
        copy.write_text(json.dumps(json.loads(skymac.file.read_text()) | {"key": "guess"}))
        with pytest.raises(Refused) as refused:
            run(NameMatch(), str(copy))
        assert refused.value.code == "key" and "guess" not in str(refused.value)


def test_a_card_that_was_not_agreed_to_is_refused():
    with Pretend("name-match", card=NameMatch.card.json() | {"senses": []}) as skymac:
        with pytest.raises(Refused) as refused:
            run(NameMatch(), str(skymac.file))
        assert refused.value.code == "card"


def test_a_first_contact_is_refused():
    with Pretend("name-match") as skymac:
        with pytest.raises(Refused) as refused:
            run(NameMatch(), str(skymac.file))
        assert refused.value.code == "card"


def test_a_second_connection_does_not_take_over(start):
    link = start(NameMatch())
    with pytest.raises(Refused) as refused:
        run(NameMatch(), str(link.owner.file))
    assert refused.value.code == "busy"
    talk = link.open("choose", "archive", 5)
    talk.show(**ASK)
    assert talk.next().message["pick"] == "e1"


def test_only_the_jobs_the_person_gave_it(start):
    link = start(Scripted(None, jobs=["choose", "plan"]), jobs=["choose"])
    assert link.desk.jobs == ["choose"]
    with pytest.raises(ValueError):
        link.open("plan", "archive", 5)


def test_the_socket_and_the_key_are_for_the_owner():
    with Pretend("name-match") as skymac:
        assert skymac.folder.stat().st_mode & 0o077 == 0 and skymac.file.stat().st_mode & 0o077 == 0


@pytest.mark.parametrize("rubbish, code", [(b"GET / HTTP/1.1\r\n\r\n", "bad_message"), (b"x" * 1_000_001 + b"\n", "too_large"), (b"x" * 1_000_002, "too_large")])
def test_rubbish_on_the_socket(rubbish, code):
    with Pretend("name-match") as skymac, socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as line:
        line.settimeout(5)
        line.connect(json.loads(skymac.file.read_text())["socket"])
        line.sendall(rubbish)
        answers = line.makefile("rb").readlines()       # ends when skymac hangs up
        assert [json.loads(a)["code"] for a in answers] == [code]


def test_a_lost_connection_ends_every_session(start):
    began, left = threading.Event(), threading.Event()

    def see(session, screen):
        began.set()
        while not session.ended:
            time.sleep(0.01)
        left.set()

    link = start(Scripted(see))
    talk = link.open("choose", "archive", 5)
    talk.show(**ASK)
    assert began.wait(5)
    link.line.shutdown(socket.SHUT_RDWR)
    assert talk.next() is None and talk.reason == "lost"
    assert left.wait(5)
    assert "scripted" not in link.owner.connected
