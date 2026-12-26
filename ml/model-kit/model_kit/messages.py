"""What a message may look like, whoever sends it. The rules are in docs/model-protocol.md, and golden/messages.json tests them."""

import json
import math
import re

VERSION = 1
LINE_BYTES = 1_000_000          # the longest line, without its line break and without a picture after it
PICTURE_BYTES = 20_000_000
JOBS = {"route", "choose", "ground", "plan", "judge", "answer", "control"}
SENSES = {"elements", "image", "frames", "audio", "pointer"}
PLACES = {"thisMac", "iPhone", "hosted"}
NONE = "none"                   # "none of these", in every list of options
KINDS = ("scores", "pick", "propose", "text", "done")
REASONS = {"finished", "cancelled", "stopped", "time_limit", "declined", "bad_output", "gave_up"}
RESULTS = {"done", "failed", "refused", "replaced", "late", "skipped"}
STEPS = {"press": set(), "click": set(), "type": {"into", "replace"}, "keys": set(), "scroll": set(), "wait": set(),
         "open": {"show"}, "path": set()}
PATH_POINTS, PATH_SECONDS = 64, 2


class Bad(ValueError):
    """A message that breaks the rules, with the code that goes into the error."""

    def __init__(self, why, code="bad_message"):
        super().__init__(why)
        self.code = code


def read(line: bytes) -> dict:
    """One line without its line break. NaN and Infinity are not JSON, though Python would take them."""
    if len(line) > LINE_BYTES:
        raise Bad("the line is too long", "too_large")

    def constant(name):
        raise Bad(f"{name} is not JSON")

    try:
        message = json.loads(line.decode("utf-8"), parse_constant=constant)
        json.dumps(message, ensure_ascii=False).encode("utf-8")   # half of a surrogate pair is no text
    except Bad:
        raise
    except (ValueError, RecursionError):
        raise Bad("not JSON in UTF-8") from None
    need(isinstance(message, dict), "not an object")
    return message


def write(message: dict) -> bytes:
    line = json.dumps(message, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode("utf-8")
    if len(line) > LINE_BYTES:
        raise Bad("the line is too long", "too_large")
    return line + b"\n"


def check(message: dict, sender: str):
    """Raises `Bad` if this message may not come from "model" or "skymac". Fields it does not know are ignored."""
    kind = message.get("type")
    need(is_text(kind), "no type")
    rule = CHECKS[sender].get(kind)
    if not rule:
        raise Bad(f"{sender} sends no such type", "unknown_type")
    rule(message)


# What each type needs

def _hello(m):
    need(is_list(m.get("versions")) and m["versions"] and all(is_count(v) for v in m["versions"]), "versions is a list of numbers")
    need(is_text(m.get("key"), 200), "no key")
    card = m.get("card")
    need(isinstance(card, dict), "no card")
    need(is_text(card.get("id")) and re.fullmatch("[a-z0-9-]{1,40}", card["id"]), "an id is 1 to 40 of a-z, 0-9 and -")
    need(is_set(card.get("jobs"), JOBS) and card["jobs"], "jobs that do not exist")
    need(is_set(card.get("senses"), SENSES), "senses that do not exist")
    need(is_text(card.get("place")) and card["place"] in PLACES, "a place that does not exist")


def _welcome(m):
    need(is_count(m.get("version")), "no version")
    need(is_set(m.get("jobs"), JOBS), "jobs that do not exist")


def _open(m):
    _session(m)
    need(is_text(m.get("job")) and m["job"] in JOBS, "a job that does not exist")
    need(is_text(m.get("goal")), "no goal")
    need(is_number(m.get("time_limit")) and m["time_limit"] > 0, "no time limit")


def _observe(m):
    _session(m)
    need(is_count(m.get("n")), "n counts from 1")
    need(is_number(m.get("at")) and m["at"] >= 0, "at is in seconds")
    for name in ("app", "window"):
        need(is_text(m.get(name, "")), f"{name} is text")
    if "view" in m:
        need(isinstance(m["view"], dict) and all(is_number(m["view"].get(k)) and m["view"][k] > 0 for k in ("width", "height")),
             "view has a width and a height")
    need(is_list(m.get("elements", [])), "elements is a list")
    ids = set()
    for e in m.get("elements", []):
        need(isinstance(e, dict) and is_text(e.get("id")) and is_text(e.get("role")) and is_text(e.get("name")),
             "an element has an id, a role and a name")
        need(e["id"] not in ids and e["id"] != NONE, "two elements with one id")
        ids.add(e["id"])
        need(is_list(e.get("frame")) and len(e["frame"]) == 4 and all(is_share(v) for v in e["frame"]),
             "a frame is x, y, width and height from 0 to 1")
        need("value" not in e or is_text(e["value"]), "a value is text")
        need("value" not in e or not re.search("password|secure", e["role"], re.IGNORECASE), "the value of a password field is never sent")
        need(is_flag(e.get("enabled", True)), "enabled is true or false")
        need("layer" not in e or is_text(e["layer"]), "a layer is text")
    if "options" in m:
        need(is_list(m["options"]) and all(is_text(o) for o in m["options"]) and len(set(m["options"])) == len(m["options"]),
             "options is a list of different texts")
        need(NONE in m["options"], "the options always include none")
    if "pointer" in m:
        _point(m["pointer"])
    if "picture" in m:
        p = m["picture"]
        need(isinstance(p, dict) and p.get("format") in ("jpeg", "bgra"), "a picture is jpeg or bgra")
        need(all(is_count(p.get(k)) for k in ("width", "height", "bytes")) and p["bytes"] <= PICTURE_BYTES,
             "a picture has a width, a height and its bytes")
        need(p["format"] == "jpeg" or p["bytes"] == p["width"] * p["height"] * 4, "bgra has four bytes for each pixel")
    need(is_list(m.get("results", [])), "results is a list")
    for r in m.get("results", []):
        need(isinstance(r, dict) and is_count(r.get("output")) and is_text(r.get("result")) and r["result"] in RESULTS,
             "a result names an output")
        need("why" not in r or is_text(r["why"]), "why is text")


def _output(m):
    _session(m)
    need(is_count(m.get("n")) and is_count(m.get("seen")), "n and seen count from 1")
    given = [k for k in KINDS if k in m]
    need(len(given) == 1, "an output has exactly one of " + ", ".join(KINDS))
    value = m[given[0]]
    match given[0]:
        case "scores":
            need(isinstance(value, dict) and value and all(is_share(v) for v in value.values()), "scores are probabilities from 0 to 1")
        case "propose":
            _step(value)
        case _:
            need(is_text(value), f"{given[0]} is text")


def _step(step):
    need(isinstance(step, dict), "a step is an object")
    given = [k for k in STEPS if k in step]
    need(len(given) == 1, "a step has exactly one of " + ", ".join(STEPS))
    name = given[0]
    value = step[name]
    # Elsewhere an unknown field is ignored. Here that could turn the step into another one than the model meant.
    need(set(step) <= {name} | STEPS[name], "a step with a field that skymac does not know")
    match name:
        case "press":
            need(is_text(value), "press names an element")
        case "click":
            _point(value)
        case "type":
            need(is_text(value) and is_text(step.get("into", "")) and is_flag(step.get("replace", False)), "type is text, into an element")
        case "open":
            need(is_text(value) and is_flag(step.get("show", False)), "open names an app or an address")
        case "keys":
            need(is_list(value) and 1 <= len(value) <= 5 and all(is_text(k) for k in value), "keys is a list of keys")
        case "wait":
            need(is_number(value) and 0 <= value <= 10, "wait is 0 to 10 seconds")
        case "scroll":
            need(isinstance(value, dict) and set(value) <= {"down", "right", "over"}, "scroll has down, right and over")
            lines = [value.get("down", 0), value.get("right", 0)]
            need(all(isinstance(v, int) and not is_flag(v) and abs(v) <= 1000 for v in lines), "scroll is in lines, 1000 at most")
            need(is_text(value.get("over", "")), "over names an element")
        case "path":
            need(is_list(value) and 2 <= len(value) <= PATH_POINTS, f"a path has 2 to {PATH_POINTS} points")
            need(all(is_list(p) and len(p) == 3 and is_share(p[0]) and is_share(p[1]) and is_number(p[2]) for p in value),
                 "a point of a path is x, y and seconds")
            times = [p[2] for p in value]
            need(times == sorted(times) and times[0] >= 0 and times[-1] <= PATH_SECONDS,
                 f"a path runs forward and takes at most {PATH_SECONDS} s")


def _close(m):
    _session(m)
    need(is_text(m.get("reason")) and m["reason"] in REASONS, "no such reason")


def _error(m):
    if "session" in m:
        _session(m)
    need(is_text(m.get("code"), 40) and is_text(m.get("message"), 500), "an error has a code and a message")


def _session(m):
    need(is_text(m.get("session"), 40) and m["session"], "no session")


def _point(p):
    need(isinstance(p, dict) and set(p) == {"x", "y"} and all(is_share(v) for v in p.values()), "a point is x and y from 0 to 1")


CHECKS = {
    "model": {"hello": _hello, "output": _output, "error": _error},
    "skymac": {"welcome": _welcome, "open": _open, "observe": _observe, "close": _close, "error": _error},
}


# Small questions. True is a number to Python and not to anybody else.

def need(fine, why):
    if not fine:
        raise Bad(why)


def is_text(v, most=LINE_BYTES): return isinstance(v, str) and len(v) <= most
def is_flag(v): return isinstance(v, bool)
def is_list(v): return isinstance(v, list)
def is_count(v): return isinstance(v, int) and not is_flag(v) and v > 0
def is_number(v): return isinstance(v, (int, float)) and not is_flag(v) and math.isfinite(v)
def is_share(v): return is_number(v) and 0 <= v <= 1
def is_set(v, known): return is_list(v) and all(is_text(x) and x in known for x in v) and len(set(v)) == len(v)
