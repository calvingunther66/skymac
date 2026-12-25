"""Turns a recorded screen into the short text the model reads.

The app has to build exactly the same text, so this stays simple: no statistics, no word lists.
"""

import re
from dataclasses import dataclass
from urllib.parse import urlsplit

PREFIX = "task: classification | query: "   # the prompt EmbeddingGemma 2 was trained with for classification
MAX_TOKENS = 256
HEADLINES = 3
APP_NAMES = {"230313mzl4w4u92": "Cursor", "claudefordesktop": "Claude", "MobileSMS": "Messages"}

# Mail and chats hold other people's words. The app's name says enough about what is being done there.
PRIVATE_APPS = {"mail", "Messages", "MobileSMS", "Messenger", "WhatsApp", "Signal", "Telegram", "FaceTime", "Discord", "slackmacgap", "Outlook"}
PRIVATE_SITES = ("mail.google.com", "outlook.", "mail.", "messages.google.com", "web.whatsapp.com", "messenger.com", "web.telegram.org", "discord.com", "app.slack.com")
LEFT_OUT = "[private conversation]"

_MASKS = [
    (re.compile(r"-----BEGIN[^-]*-----.*", re.S), "[key]"),
    (re.compile(r"\b(?:sk|pk|rk|ghp|gho|ghs|ghu|github_pat|xox[abprs]|hf|glpat|AKIA|ASIA|AIza|ya29|eyJ)[-_A-Za-z0-9.]{12,}"), "[key]"),
    (re.compile(r"(?i)\b(pass(?:word|code|phrase)?|secret|token|api[ _-]?key|pin|otp|code)\b(\s*(?:is|:|=)\s*)\S+"), r"\1\2[key]"),
    (re.compile(r"[\w.%+-]+\s?@\s?[A-Za-z0-9-]+\.[A-Za-z.]{2,}"), "[email]"),
    (re.compile(r"\b\d{3}-\d{2}-\d{4}\b"), "[number]"),
    (re.compile(r"(?<![\w.])(?:\d[ -]?){13,19}(?![\w.])"), "[card]"),
    (re.compile(r"(?<![\w.])\+?\d{0,3}[ .-]?\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}(?!\w)"), "[phone]"),
    (re.compile(r"\b(?=[A-Za-z0-9+/_-]*\d)(?=[A-Za-z0-9+/_-]*[A-Za-z])[A-Za-z0-9+/_-]{28,}={0,2}"), "[key]"),
]


def mask(text: str) -> str:
    """Hides keys, addresses and numbers that identify someone. Runs on everything the model ever sees."""
    for pattern, instead in _MASKS:
        text = pattern.sub(instead, text)
    return text


def is_private(app: str, site: str) -> bool:
    return app in PRIVATE_APPS or any(site.startswith(s) or ("." + s) in site for s in PRIVATE_SITES)


_SPACE = re.compile(r"\s+")
_LETTERS = re.compile(r"\w", re.UNICODE)


@dataclass(frozen=True)
class Line:
    text: str
    top: float
    height: float


def clean(text: str | None) -> str:
    return _SPACE.sub(" ", text or "").strip()


def app_name(bundle: str | None) -> str:
    last = (bundle or "unknown").rsplit(".", 1)[-1]
    return APP_NAMES.get(last, last)


def address(url: str | None) -> str:
    """Site and the start of the path. Queries are left out: they hold ids, and sometimes secrets."""
    if not url or "://" not in url:
        return ""
    try:
        parts = urlsplit(url)
        return clean(f"{parts.hostname or ''}{parts.path[:40]}")
    except ValueError:
        return ""


def choose(lines: list[Line], limit: int) -> list[str]:
    """The largest lines first, since they are usually headings, then the longest ones in reading order."""
    seen, usable = set(), []
    for line in lines:
        text = clean(line.text)
        if len(_LETTERS.findall(text)) >= 3 and text not in seen:
            seen.add(text)
            usable.append((text[:160], line))
    big = sorted(range(len(usable)), key=lambda i: (-usable[i][1].height, i))[:HEADLINES]
    left = limit - sum(len(usable[i][0]) + 3 for i in big)
    rest = []
    for i in sorted(set(range(len(usable))) - set(big), key=lambda i: (-min(len(usable[i][0]), 80), i)):
        cost = len(usable[i][0]) + 3
        if cost > left:
            break
        left -= cost
        rest.append(i)
    return [usable[i][0] for i in [*sorted(big), *sorted(rest)]]


def screen_text(bundle, title, url, lines: list[Line], limit: int) -> str:
    app, site = app_name(bundle), address(url)
    if is_private(app, site):
        return " | ".join(p for p in (app, site.split("/")[0]) if p) + f"\n{LEFT_OUT}"
    head = " | ".join(p for p in (app, mask(clean(title))[:120], mask(site)) if p)
    # Once more at the end: cutting and joining lines can form a pattern that no single line had.
    return mask(f"{head}\n" + " / ".join(choose([Line(mask(line.text), line.top, line.height) for line in lines], limit)))


def student_text(bundle, title, url, lines) -> str:
    return PREFIX + screen_text(bundle, title, url, lines, 900)
