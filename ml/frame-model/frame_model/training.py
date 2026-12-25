"""Trains the answer layers, alone or together with a low-rank change to the encoder."""

import copy
import math
import random
import time

import numpy as np
import torch
import torch.nn.functional as F

from .data import Data, reuse_features, spread, task_features
from .heads import Heads

DEVICE = "cuda" if torch.cuda.is_available() else "cpu"


def precision():
    """bfloat16 where the GPU has it. Older ones (T4) use full precision, since this model overflows float16."""
    native = DEVICE == "cuda" and torch.cuda.get_device_capability()[0] >= 8
    return torch.autocast("cuda" if DEVICE == "cuda" else "cpu", dtype=torch.bfloat16, enabled=native)


def encode(encoder, data: Data, frames, batch=64, device=DEVICE, log=None) -> dict[int, torch.Tensor]:
    """One vector per frame, for a frozen encoder."""
    encoder.eval().to(device)
    frames = sorted(set(frames), key=lambda f: len(data.tokens(f)))
    out, started = {}, time.time()
    with torch.no_grad(), precision():
        for i in range(0, len(frames), batch):
            chunk = frames[i:i + batch]
            words, mask = data.words.batch([data.tokens(f) for f in chunk])
            for f, v in zip(chunk, encoder(words.to(device), mask.to(device)).float().cpu()):
                out[f] = v
            if log and i // batch % 50 == 49:
                log(f"  {i + len(chunk)}/{len(frames)} read, {(time.time() - started) / (i + len(chunk)) * 1000:.0f} ms each")
    return out


def frames_of(screens, pairs):
    return {f for s in screens for f in (s["frame"], s["before"]) if f is not None} | {f for p in pairs for f in (p["new"], p["old"])}


class Loss:
    def __init__(self, screens, device):
        share = np.mean([s["activity"] for s in screens], 0)
        weight = (1 / np.maximum(share, 0.01)) ** 0.5               # rare activities count more, but not fully
        self.activity = torch.tensor(weight / (weight * share).sum(), dtype=torch.float32, device=device)
        self.device = device

    def screens(self, heads, rows, vector):
        d = self.device
        now = torch.stack([vector[s["frame"]] for s in rows]).to(d)
        target = torch.tensor([s["activity"] for s in rows], device=d) * self.activity
        loss = -(target * F.log_softmax(heads.activity(now), -1)).sum(-1).mean()
        private = torch.tensor([s["sensitive"] for s in rows], device=d)
        loss = loss + F.binary_cross_entropy_with_logits(heads.sensitive(now)[:, 0], private)
        known = [n for n, s in enumerate(rows) if s["before"] and s["same_task"] is not None]
        if known:
            old = torch.stack([vector[rows[n]["before"]] for n in known]).to(d)
            extra = torch.tensor([task_features(rows[n]) for n in known], dtype=torch.float32, device=d)
            same = torch.tensor([rows[n]["same_task"] for n in known], device=d)
            loss = loss + F.binary_cross_entropy_with_logits(heads.same_task(now[known], old, extra), same)
        return loss

    def pairs(self, heads, rows, vector):
        d = self.device
        new, old = (torch.stack([vector[p[k]] for p in rows]).to(d) for k in ("new", "old"))
        extra = torch.tensor([reuse_features(p) for p in rows], dtype=torch.float32, device=d)
        return F.binary_cross_entropy_with_logits(heads.reuse(new, old, extra), torch.tensor([float(p["reuse"]) for p in rows], device=d))


def new_heads(screens, pairs, device):
    heads = Heads()
    for head, rows in ((heads.same_task, [task_features(s) for s in screens if s["before"]]), (heads.reuse, [reuse_features(p) for p in pairs])):
        mean, scale = spread(rows)
        head.mean.copy_(torch.tensor(mean)), head.scale.copy_(torch.tensor(scale))
    return heads.to(device)


def batches(rows, size, rng):
    rows = rows[:]
    rng.shuffle(rows)
    return [rows[i:i + size] for i in range(0, len(rows), size)]


def validation_loss(heads, loss, screens, pairs, vector):
    heads.eval()
    with torch.no_grad():
        a = [loss.screens(heads, screens[i:i + 64], vector).item() for i in range(0, len(screens), 64)]
        b = [loss.pairs(heads, pairs[i:i + 64], vector).item() for i in range(0, len(pairs), 64)]
    heads.train()
    return float(np.mean(a)), float(np.mean(b))


def train_heads(data, vector, epochs=30, seed=0, device="cpu", patience=4, log=print):
    """Only the answer layers, on stored vectors. Takes seconds."""
    torch.manual_seed(seed)
    rng = random.Random(seed)
    screens, pairs = data.part("train")
    v_screens, v_pairs = data.part("validation")
    heads, loss = new_heads(screens, pairs, device), Loss(screens, device)
    optimiser = torch.optim.AdamW(heads.parameters(), 1e-3, weight_decay=0.05)
    best, kept, worse = math.inf, None, 0
    for epoch in range(epochs):
        steps = [("s", b) for b in batches(screens, 64, rng)] + [("p", b) for b in batches(pairs, 64, rng)]
        rng.shuffle(steps)
        for kind, rows in steps:
            optimiser.zero_grad()
            (loss.screens if kind == "s" else loss.pairs)(heads, rows, vector).backward()
            optimiser.step()
        a, b = validation_loss(heads, loss, v_screens, v_pairs, vector)
        if a + b < best - 1e-4:
            best, kept, worse = a + b, copy.deepcopy(heads.state_dict()), 0
        else:
            worse += 1
            if worse >= patience:
                break
    heads.load_state_dict(kept)
    log(f"answer layers trained for {epoch + 1} rounds, validation loss {best:.3f}")
    return heads.eval()


def train_all(data, encoder, heads, *, epochs=3, rank=16, rate=2e-4, small=16, group=1, pair_share=0.5, seed=0, device=DEVICE,
              max_steps=None, checkpoint=None, lean=False, log=print):
    """Low-rank change of the encoder plus the answer layers. `small` screens are in memory at once, `group` of those make a step."""
    torch.manual_seed(seed)
    rng = random.Random(seed)
    screens, pairs = data.part("train")
    v_screens, v_pairs = data.part("validation")
    v_screens, v_pairs = rng.sample(v_screens, min(500, len(v_screens))), rng.sample(v_pairs, min(500, len(v_pairs)))
    encoder.add_low_rank(rank, lean=lean).to(device).train()
    heads.to(device).train()
    loss = Loss(screens, device)
    changed = [p for p in encoder.parameters() if p.requires_grad]
    optimiser = torch.optim.AdamW([{"params": changed, "lr": rate}, {"params": heads.parameters(), "lr": rate}], weight_decay=0.01)
    per_epoch = (len(screens) + int(len(pairs) * pair_share)) // (small * group)
    total = max_steps or per_epoch * epochs
    schedule = torch.optim.lr_scheduler.LambdaLR(
        optimiser, lambda n: min((n + 1) / (total * 0.05 + 1), 0.5 * (1 + math.cos(math.pi * min(n / total, 1))) + 0.02))
    best, step, micro, started, running = math.inf, 0, 0, time.time(), []

    def vectors(frames):
        frames = list(dict.fromkeys(frames))
        words, mask = data.words.batch([data.tokens(f) for f in frames])
        with precision():
            return dict(zip(frames, encoder(words.to(device), mask.to(device)).float()))

    def check():
        nonlocal best
        merged_view = {}
        encoder.eval()
        with torch.no_grad():
            todo = sorted(frames_of(v_screens, v_pairs), key=lambda f: len(data.tokens(f)))
            for i in range(0, len(todo), 16):
                merged_view.update(vectors(todo[i:i + 16]))
        a, b = validation_loss(heads, loss, v_screens, v_pairs, merged_view)
        encoder.train()
        log(f"  step {step}/{total}: validation {a:.3f} + {b:.3f}, {(time.time() - started) / 60:.0f} min")
        if a + b < best:
            best = a + b
            if checkpoint:
                torch.save({"low_rank": {k: v.cpu() for k, v in encoder.state_dict().items() if k.endswith((".up", ".down"))},
                            "heads": {k: v.cpu() for k, v in heads.state_dict().items()}, "rank": rank, "step": step, "loss": best}, checkpoint)
                checkpoint.chmod(0o600)

    while step < total:
        chosen = rng.sample(pairs, int(len(pairs) * pair_share))
        # Texts of similar length together, so that little is spent on padding.
        order = [("s", b) for b in batches(screens, small, rng)] + [("p", b) for b in batches(chosen, small, rng)]
        rng.shuffle(order)
        for kind, rows in order:
            v = vectors(frames_of(rows, []) if kind == "s" else frames_of([], rows))
            value = (loss.screens if kind == "s" else loss.pairs)(heads, rows, v) / group
            value.backward()
            running.append(value.detach())
            micro += 1
            if micro % group:
                continue
            torch.nn.utils.clip_grad_norm_([*changed, *heads.parameters()], 1.0)
            optimiser.step(), schedule.step(), optimiser.zero_grad(set_to_none=True)
            step += 1
            if step % 25 == 0:
                mean = torch.stack(running).sum().item() / (len(running) / group)
                running.clear()
                if not math.isfinite(mean):
                    raise SystemExit("The loss is no longer a number; stopping.")
                log(f"  step {step}/{total}: loss {mean:.3f}, {(time.time() - started) / step:.2f} s a step")
            if step % max(100, total // 12) == 0 or step == total:
                check()
            if step >= total:
                break
    if checkpoint:
        restore(encoder, heads, checkpoint)
    return best


def restore(encoder, heads, checkpoint):
    """The best state seen on the validation screens, with the change folded into the encoder's own weights."""
    saved = torch.load(checkpoint, map_location="cpu", weights_only=True)
    if not encoder.first_trained and not any(k.endswith(".up") for k in encoder.state_dict()):
        encoder.add_low_rank(saved["rank"])
    encoder.load_state_dict(saved["low_rank"], strict=False)
    heads.load_state_dict(saved["heads"])
    encoder.merge().eval(), heads.eval()
