"""The whole path on invented screens with a two-layer model, so that it runs anywhere in seconds."""

import json
import random

import numpy as np
import pytest
import torch

from frame_model import colab, encoder, evaluate, paths, render, training
from frame_model.data import Data
from frame_model.heads import REUSE_FEATURES, Heads
from frame_model.questions import NAMES
from frame_model.render import Line

TOPICS = [f"{name} words about {name} number" for name in NAMES]


class FakeWords:
    longest = 32

    def ids(self, text):
        return [2, *(3 + sum(map(ord, w)) % 900 for w in text.split()[:30]), 1]

    def vectors(self, ids):
        table = torch.randn(1000, encoder.HIDDEN, generator=torch.Generator().manual_seed(0))
        return table[torch.from_numpy(ids)]

    batch = encoder.Words.batch


@pytest.fixture
def folder(tmp_path, monkeypatch):
    monkeypatch.setattr(paths, "DATA_DIR", tmp_path)
    monkeypatch.setattr(encoder, "LAYERS", 2)
    monkeypatch.setattr(training, "DEVICE", "cpu")
    rng = random.Random(0)
    screens, labels, pairs, texts = [], [], [], []
    for n in range(260):
        k = rng.randrange(12)
        part = "train" if n < 160 else "validation" if n < 200 else "test"
        screens.append({"frame": n, "created": n, "part": part, "app": "a", "text": TOPICS[k] + f" {n}", "long": TOPICS[k], "before": n + 1000 if n % 3 else None,
                        "before_text": TOPICS[(k + n % 2) % 12] if n % 3 else None, "before_long": "x" if n % 3 else None,
                        "gap": 5.0 if n % 3 else None, "same_app": True, "weight": 1.0, "check": part == "test"})
        activity = np.full(12, 0.01)
        activity[k] = 0.89
        labels.append({"frame": n, "activity": activity.tolist(), "picks": [k, k], "same_task": float(n % 2 == 0) if n % 3 else None, "sensitive": float(k == 9)})
        reuse = bool(rng.randrange(2))
        features = [0.9 if reuse else 0.1] + [None] + [rng.random() for _ in range(REUSE_FEATURES - 2 + 7)]
        pairs.append({"part": part, "new": n, "old": n + 5000, "best": True, "day": n % 9, "similarity": 0.5, "features": features, "reuse": reuse})
        texts.append({"frame": n + 5000, "text": TOPICS[k if reuse else (k + 3) % 12]})
    for name, rows in (("screens", screens), ("labels", labels), ("pairs", pairs), ("texts", texts)):
        (tmp_path / f"{name}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    (tmp_path / "gate.json").write_text(json.dumps({"mean": [0] * 27, "scale": [1] * 27, "weight": [1] + [0] * 26, "bias": 0}))
    return tmp_path


def test_trains_judges_and_restores(folder, monkeypatch):
    torch.manual_seed(0)
    start = {k: v.clone() for k, v in encoder.Encoder(32).state_dict().items()}

    def fresh():
        model = encoder.Encoder(32)
        model.load_state_dict(start)
        return model

    monkeypatch.setattr(colab, "load", fresh)
    monkeypatch.setattr(colab, "Words", FakeWords)
    data, before, frozen = colab.train(max_steps=12)
    encoder_, heads = colab.judge(data, before, frozen)
    report = json.loads((folder / "report.json").read_text())
    assert report["teacher"]["word counts"]["activity_right"] > 0.9
    assert report["reuse"]["auc"]["small gate"] == 1.0
    assert "Not judged by a person yet" in report["verdict"][-1]
    assert not any(isinstance(m, encoder.LowRank) for m in encoder_.modules())
    # Running it again uses what is there and gives the same answers.
    again, _ = colab.trained()
    words, mask = FakeWords().batch([[2, 5, 6, 1]])
    with torch.no_grad():
        assert torch.allclose(again(words, mask), encoder_(words, mask), atol=1e-4)
        assert not torch.allclose(again(words, mask), fresh()(words, mask), atol=1e-4)


def test_padding_changes_nothing(folder):
    model, words = encoder.Encoder(64).eval(), FakeWords()
    row = [2, 5, 6, 7, 1]
    with torch.no_grad():
        a, b = (model(*words.batch([row], n)) for n in (32, 64))
    assert torch.allclose(a, b, atol=1e-3)


def test_owner_labels_count(folder):
    data = Data(FakeWords())
    screens, _ = data.part("test")
    truth = np.array([s["activity"] for s in screens])
    (folder / "checked.jsonl").write_text("".join(
        json.dumps({"frame": s["frame"], "activity": NAMES[int(np.argmax(s["activity"]))], "sensitive": False, "same_task": None}) + "\n" for s in screens))
    assert evaluate.against_person(screens, {"activity": truth, "sensitive": np.zeros(len(screens))})["activity_right"] == 1.0


def test_masks_what_identifies_someone():
    lines = [Line("write to jane.doe@example.com or (555) 123-4567", 0, 1), Line("card 4242 4242 4242 4242", 0, 1),
             Line("Password: hunter2", 0, 1), Line("key sk-abcdefghijklmnop1234", 0, 1), Line("built in 142 seconds", 0, 1)]
    text = render.screen_text("com.apple.Safari", "A page", "https://example.org/a?token=1", lines, 900)
    for secret in ("jane", "555", "4242", "hunter2", "sk-abc", "token"):
        assert secret not in text
    assert "142 seconds" in text


def test_leaves_conversations_out():
    lines = [Line("dinner at eight?", 0, 1)]
    for app, url in (("com.apple.MobileSMS", None), ("com.apple.mail", None), ("com.apple.Safari", "https://mail.google.com/mail/u/0")):
        assert "dinner" not in render.screen_text(app, "A name", url, lines, 900)
        assert "A name" not in render.screen_text(app, "A name", url, lines, 900)


def test_heads_ignore_missing_numbers():
    heads = Heads().eval()
    v = torch.randn(2, encoder.SIZE)
    assert torch.isfinite(heads.reuse(v, v, torch.full((2, REUSE_FEATURES), float("nan")))).all()
