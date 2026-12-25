"""Tokenising. `ocr_tokens` must stay identical to `SemanticIndexGate.tokens` in Swift (see the parity test)."""

import re
import unicodedata
import zlib
from functools import lru_cache

_ASCII_WORD = re.compile(r"[a-z0-9]+")


@lru_cache(maxsize=65536)
def _is_word(ch: str) -> bool:
    return unicodedata.category(ch)[0] in "LMN"


def _words(text: str):
    if text.isascii():
        yield from _ASCII_WORD.findall(text)
        return
    word = []
    for ch in text:
        if _is_word(ch):
            word.append(ch)
        elif word:
            yield "".join(word)
            word = []
    if word:
        yield "".join(word)


def ocr_tokens(*texts: str | None) -> set[str]:
    """Lowercased runs of letters, marks and numbers that are at least three code points long."""
    return {w for t in texts if t for w in _words(t.lower()) if len(w) >= 3}


def has_digit(token: str) -> bool:
    return any("0" <= ch <= "9" for ch in token)


def token_id(token: str) -> int:
    """32-bit id whose lowest bit says whether the token contains a digit."""
    raw = token.encode()
    return ((zlib.crc32(raw) ^ (zlib.adler32(raw) << 7)) & 0xFFFFFFFE) | has_digit(token)


_SUFFIXES = ("ing", "ed", "es", "s")


@lru_cache(maxsize=200_000)
def stem(word: str) -> str:
    """Very light stemming, so that "displays" and "displaying" are one word. Only used for labels."""
    if has_digit(word):
        return word
    for suffix in _SUFFIXES:
        if word.endswith(suffix) and len(word) - len(suffix) >= 3:
            return word[: -len(suffix)]
    return word
