"""Reads the history (read-only) into a compact private cache of numbers.

Only frames that a cloud model described itself are kept. The proof is `semantic_index_requests.frameIds`: a frame
that carries a description but was never in a successful request got a copy from the grouper (or from this gate), and a
copy must never be used as a label.
"""

import json
import sqlite3
import tomllib
import zlib
from array import array
from pathlib import Path
from urllib.parse import quote, urlsplit

import numpy as np

from .paths import DENY_LIST
from .text import ocr_tokens, stem, token_id

DEEP = 2  # frame.semanticStatus: described by the cloud model, or a copy of such a description


def connect(path: Path) -> sqlite3.Connection:
    con = sqlite3.connect(f"file:{quote(str(path))}?mode=ro", uri=True)
    con.execute("PRAGMA query_only=1")
    con.execute("PRAGMA cache_size=-40000")
    return con


class DenyList:
    """The owner's deny-list, with the same matching rules as the retrace-mcp server."""

    def __init__(self, path: Path = DENY_LIST):
        with open(path, "rb") as fh:
            privacy = tomllib.load(fh)["privacy"]
        self.bundles = set(privacy.get("exclude_bundles", []))
        self.urls = privacy.get("exclude_url_patterns", [])
        self.windows = privacy.get("exclude_window_patterns", [])

    def blocks(self, bundle, window, url) -> bool:
        return (
            bundle in self.bundles
            or any(p in (url or "") for p in self.urls)
            or any(p in (window or "") for p in self.windows)
        )


def _hash(text: str | None) -> int:
    if not text:
        return 0
    raw = text.encode()
    return (zlib.crc32(raw) << 31 ^ zlib.adler32(raw)) or 1


class Ragged:
    """Many short integer lists in one flat array."""

    def __init__(self):
        self.flat, self.ends = array("I"), array("q")

    def add(self, ids):
        self.flat.extend(sorted(ids))
        self.ends.append(len(self.flat))

    def save(self, name):
        flat = np.frombuffer(self.flat, dtype=np.uint32) if len(self.flat) else np.zeros(0, np.uint32)
        offsets = np.concatenate([[0], np.asarray(self.ends, dtype=np.int64)])
        return {f"{name}_flat": flat, f"{name}_off": offsets}


def teacher_requests(con) -> dict[int, tuple[int, int, int]]:
    """frame id -> (request id, request time, frames in that request), for the latest answered request."""
    sent = {}
    rows = con.execute(
        "SELECT id, requestedAt, frameIds FROM semantic_index_requests "
        "WHERE status IN ('success','partial') AND lane != 'search' ORDER BY requestedAt"
    )
    for request, when, frames in rows:
        frames = json.loads(frames)
        for frame in frames:
            sent[frame] = (request, when, len(frames))
    return sent


def apple_frames(con) -> set[int]:
    """Frames that carry, or may carry, what Apple's model wrote: asked about it, or given a copy. Apple's license does
    not let its output train another model, so these are never a label and never compared with."""
    if "arm" not in {r[1] for r in con.execute("PRAGMA table_info(semantic_index_requests)")}:
        return set()
    rows = con.execute("SELECT frameIds FROM semantic_index_requests WHERE arm LIKE 'apple-cloud%'")
    return {frame for (frames,) in rows for frame in json.loads(frames)}


def extract(db: Path, out: Path, log=print) -> None:
    con = connect(db)
    deny = DenyList()
    sent = teacher_requests(con)
    apple = apple_frames(con)
    hidden = {
        r[0]
        for r in con.execute(
            "SELECT st.segmentId FROM segment_tag st JOIN tag t ON t.id = st.tagId WHERE t.name = 'hidden'"
        )
    }
    segments = {
        r[0]: r[1:]
        for r in con.execute("SELECT id, bundleID, windowName, browserUrl FROM segment")
    }
    frames = con.execute(
        # A reused description has no time of its own, so it is never taken for one the cloud wrote for this screen.
        "SELECT id, createdAt, segmentId, redactionReason FROM frame "
        "WHERE semanticStatus = ? AND semanticIndexedAt IS NOT NULL ORDER BY createdAt, id",
        (DEEP,),
    ).fetchall()

    apps: dict[str, int] = {}
    columns = {k: [] for k in ("frame", "created", "segment", "app", "title", "url", "host", "request", "requested", "batch")}
    # ocr: tokens on screen; stems: the same, stemmed (evaluation only); desc: description tokens; terms: the same, stemmed.
    ocr, stems, desc, terms = Ragged(), Ragged(), Ragged(), Ragged()
    dropped = dict(copies=0, redacted=0, denied=0, no_text=0, encrypted=0)
    ids: dict[str, int] = {}

    def to_ids(tokens):
        out = set()
        for t in tokens:
            i = ids.get(t)
            if i is None:
                i = token_id(t)
                if len(ids) < 400_000:
                    ids[t] = i
            out.add(i)
        return out

    for frame, created, segment, redaction in frames:
        if frame in apple:
            dropped["apple"] = dropped.get("apple", 0) + 1
            continue
        if frame not in sent:
            dropped["copies"] += 1
            continue
        bundle, window, url = segments.get(segment, (None, None, None))
        if redaction is not None or segment in hidden:
            dropped["redacted"] += 1
            continue
        if deny.blocks(bundle, window, url):
            dropped["denied"] += 1
            continue
        doc = con.execute(
            "SELECT sc.c0, sc.c1, sc.c2 FROM doc_segment ds JOIN searchRanking_content sc ON sc.id = ds.docid "
            "WHERE ds.frameId = ? LIMIT 1",
            (frame,),
        ).fetchone()
        description = con.execute(
            "SELECT c.c0 FROM semantic_doc_frame d JOIN semanticRanking_content c ON c.id = d.docid WHERE d.frameId = ?",
            (frame,),
        ).fetchone()
        if description is None or not description[0]:
            dropped["no_text"] += 1
            continue
        doc = doc or ("", "", "")
        if any((t or "").startswith("rtx1.") for t in (*doc, description[0])):
            dropped["encrypted"] += 1
            continue
        if deny.blocks(None, doc[2], None):
            dropped["denied"] += 1
            continue
        request, requested, batch = sent[frame]
        values = (
            frame, created, segment, apps.setdefault(bundle or "?", len(apps)),
            _hash(window), _hash(url), _hash(urlsplit(url).hostname if url and "://" in url else None),
            request, requested, batch,
        )
        for column, value in zip(columns.values(), values):
            column.append(value)
        words = ocr_tokens(*doc)
        ocr.add(to_ids(words))
        stems.add(to_ids({stem(w) for w in words}))
        words = ocr_tokens(description[0])
        desc.add(to_ids(words))
        terms.add(to_ids({stem(w) for w in words}))

    # Only times, counts and hashes. Redacted events keep no title in the history either.
    events = con.execute(
        "SELECT tsMs, kind, typedCount, bundleID, windowTitle FROM input_event WHERE redacted = 0 ORDER BY tsMs"
    ).fetchall() if con.execute("SELECT 1 FROM sqlite_master WHERE name = 'input_event'").fetchone() else []
    events = [
        (t, kind, typed, apps.get(bundle or "?", -1), _hash(title))
        for t, kind, typed, bundle, title in events if not deny.blocks(bundle, title, None)
    ]

    con.close()
    arrays = {k: np.asarray(v, dtype=np.int64) for k, v in columns.items()}
    np.savez(out, **arrays, **ocr.save("ocr"), **stems.save("stems"), **desc.save("desc"), **terms.save("terms"))
    out.chmod(0o600)
    apps_file = out.with_name("apps.json")
    apps_file.write_text(json.dumps({"apps": list(apps), "dropped": dropped, "events": events}))
    apps_file.chmod(0o600)
    log(f"{len(columns['frame'])} teacher-labelled frames kept; dropped {dropped}")
