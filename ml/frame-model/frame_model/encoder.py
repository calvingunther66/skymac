"""The text half of EmbeddingGemma 2, small enough to train here and to convert to Core ML.

Same arithmetic as transformers' EmbeddingGemma2TextModel, with two differences. The word table stays outside (it is never
trained, and half the size of the model), and every norm first divides by the largest value: squared activations of this
model do not fit in float16, which the Neural Engine uses.
"""

import json
import struct
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torch import nn
from torch.utils.checkpoint import checkpoint

REPO = "google/embeddinggemma-2"
HIDDEN, INNER, LAYERS, HEADS, SIZE, VOCABULARY = 512, 2048, 24, 4, 768, 262144
WIDE = (5, 11, 17, 23)                    # layers with one wide key-value head and slower rotation
PAD, BOS, EOS = 0, 2, 1


class Norm(nn.Module):
    def __init__(self, size, scaled=True):
        super().__init__()
        self.weight = nn.Parameter(torch.ones(size)) if scaled else None

    def forward(self, x):
        if x.dtype == torch.bfloat16:
            return self.normed(x.float()).to(x.dtype)
        return self.normed(x)

    def normed(self, x):
        x = x / x.abs().amax(-1, keepdim=True).clamp_min(1e-4)
        x = x * torch.rsqrt(x.square().mean(-1, keepdim=True) + 1e-6)
        return x if self.weight is None else x * self.weight


class LowRank(nn.Module):
    """A frozen linear layer plus a small trainable correction."""

    def __init__(self, base: nn.Linear, rank: int, alpha: float):
        super().__init__()
        self.base = base.requires_grad_(False)
        self.down = nn.Parameter(torch.randn(rank, base.in_features) / rank**0.5)
        self.up = nn.Parameter(torch.zeros(base.out_features, rank))
        self.scale = alpha / rank

    def forward(self, x):
        change = F.linear(F.linear(x, self.down.to(x.dtype)), self.up.to(x.dtype))
        return self.base(x) + change * self.scale

    def merged(self) -> nn.Linear:
        with torch.no_grad():
            weight = self.base.weight.float() + (self.up @ self.down).float() * self.scale
            self.base.weight = nn.Parameter(weight, requires_grad=False)
        return self.base


def turn(x, cos, sin):
    a, b = x.chunk(2, -1)
    return x * cos + torch.cat((-b, a), -1) * sin


class Attention(nn.Module):
    def __init__(self, wide: bool):
        super().__init__()
        self.size, self.pairs = (512, 1) if wide else (256, 2)
        self.q_proj = nn.Linear(HIDDEN, HEADS * self.size, bias=False)
        self.k_proj = nn.Linear(HIDDEN, self.pairs * self.size, bias=False)
        self.v_proj = nn.Linear(HIDDEN, self.pairs * self.size, bias=False)
        self.o_proj = nn.Linear(HEADS * self.size, HIDDEN, bias=False)
        self.q_norm, self.k_norm, self.v_norm = Norm(self.size), Norm(self.size), Norm(self.size, scaled=False)

    def forward(self, x, mask, cos, sin):
        b, n, _ = x.shape
        q = self.q_norm(self.q_proj(x).view(b, n, HEADS, self.size)).transpose(1, 2)
        k = self.k_norm(self.k_proj(x).view(b, n, self.pairs, self.size)).transpose(1, 2)
        v = self.v_norm(self.v_proj(x).view(b, n, self.pairs, self.size)).transpose(1, 2)
        q, k = turn(q, cos, sin), turn(k, cos, sin)
        k, v = (t.repeat_interleave(HEADS // self.pairs, 1) for t in (k, v))
        weight = torch.softmax(q @ k.transpose(-1, -2) + mask, -1)
        return self.o_proj((weight @ v).transpose(1, 2).reshape(b, n, HEADS * self.size))


class MLP(nn.Module):
    def __init__(self):
        super().__init__()
        self.gate_proj = nn.Linear(HIDDEN, INNER, bias=False)
        self.up_proj = nn.Linear(HIDDEN, INNER, bias=False)
        self.down_proj = nn.Linear(INNER, HIDDEN, bias=False)

    def forward(self, x):
        return self.down_proj(F.gelu(self.gate_proj(x), approximate="tanh") * self.up_proj(x))


class PerLayer(nn.Module):
    def __init__(self):
        super().__init__()
        self.per_layer_input_gate = nn.Linear(HIDDEN, HIDDEN, bias=False)
        self.per_layer_projection = nn.Linear(HIDDEN, HIDDEN, bias=False)
        self.post_per_layer_input_norm = Norm(HIDDEN)

    def forward(self, x, extra):
        gate = F.gelu(self.per_layer_input_gate(x), approximate="tanh")
        return x + self.post_per_layer_input_norm(self.per_layer_projection(gate * extra))


class Layer(nn.Module):
    def __init__(self, n: int):
        super().__init__()
        self.self_attn, self.mlp, self.ple_block = Attention(n in WIDE), MLP(), PerLayer()
        self.input_layernorm, self.post_attention_layernorm = Norm(HIDDEN), Norm(HIDDEN)
        self.pre_feedforward_layernorm, self.post_feedforward_layernorm = Norm(HIDDEN), Norm(HIDDEN)
        self.register_buffer("layer_scalar", torch.ones(1))

    def forward(self, x, extra, mask, cos, sin):
        x = x + self.post_attention_layernorm(self.self_attn(self.input_layernorm(x), mask, cos, sin))
        x = x + self.post_feedforward_layernorm(self.mlp(self.pre_feedforward_layernorm(x)))
        return self.ple_block(x, extra) * self.layer_scalar


class PerLayerInput(nn.Module):
    def __init__(self):
        super().__init__()
        self.per_layer_model_projection = nn.Linear(HIDDEN, LAYERS * HIDDEN, bias=False)
        self.per_layer_projection_norm = Norm(HIDDEN)

    def forward(self, x):
        b, n, _ = x.shape
        return self.per_layer_projection_norm((self.per_layer_model_projection(x) * HIDDEN**-0.5).view(b, n, LAYERS, HIDDEN))


class Encoder(nn.Module):
    """Word vectors and a mask (1 = word, 0 = padding) in, one vector per text out (mean of its words, not normalised)."""

    def __init__(self, longest=256):
        super().__init__()
        self.lean = False                 # forget what a layer computed and compute it again for the gradient: slower, far less memory
        self.first_trained = 0            # layers below this one never change
        self.layers = nn.ModuleList(Layer(n) for n in range(LAYERS))
        self.norm, self.ple = Norm(HIDDEN), PerLayerInput()
        self.embedding_projection = nn.Linear(HIDDEN, SIZE, bias=False)
        for name, size, base in (("near", 256, 1e4), ("far", 512, 1e6)):
            angle = torch.arange(longest)[:, None].float() / base ** (torch.arange(0, size, 2).float() / size)
            angle = torch.cat((angle, angle), -1)
            self.register_buffer(f"{name}_cos", angle.cos(), persistent=False)
            self.register_buffer(f"{name}_sin", angle.sin(), persistent=False)

    def forward(self, words, mask):
        n = words.shape[1]
        hide = (1 - mask)[:, None, None, :] * -1e4
        extra, x = self.ple(words), words
        for i, layer in enumerate(self.layers):
            kind = "far" if i in WIDE else "near"
            given = (x, extra[:, :, i], hide, getattr(self, f"{kind}_cos")[:n], getattr(self, f"{kind}_sin")[:n])
            if self.lean and self.training and i >= self.first_trained:
                x = checkpoint(layer, *given, use_reentrant=False)
            else:
                x = layer(*given)
        x = self.embedding_projection(self.norm(x)) * mask[..., None]
        return (x / mask.sum(1)[:, None, None]).sum(1)

    def add_low_rank(self, rank=16, alpha=32.0, first=0, lean=False):
        """Freezes everything, then adds trainable corrections to the layers from `first` on."""
        self.requires_grad_(False)
        self.first_trained, self.lean = first, lean
        for layer in self.layers[first:]:
            for part, names in ((layer.self_attn, ("q_proj", "k_proj", "v_proj", "o_proj")), (layer.mlp, ("gate_proj", "up_proj", "down_proj"))):
                for name in names:
                    setattr(part, name, LowRank(getattr(part, name), rank, alpha))
        return self

    def merge(self):
        for module in list(self.modules()):
            for name, child in list(module.named_children()):
                if isinstance(child, LowRank):
                    setattr(module, name, child.merged())
        return self


def folder() -> Path:
    from huggingface_hub import snapshot_download

    return Path(snapshot_download(REPO, allow_patterns=["*.json", "model.safetensors"]))


def load(longest=256) -> Encoder:
    from safetensors import safe_open

    model = Encoder(longest)
    with safe_open(folder() / "model.safetensors", "pt") as f:
        start = "language_model."
        state = {k[len(start):]: f.get_tensor(k).float() for k in f.keys() if k.startswith(start) and "embed_tokens" not in k}
    model.load_state_dict(state)
    return model


class Words:
    """Tokenizer and word table. The table stays on disk; only the rows in use are read."""

    def __init__(self, longest=256):
        from tokenizers import Tokenizer

        self.longest = longest
        self.tokenizer = Tokenizer.from_file(str(folder() / "tokenizer.json"))
        self.tokenizer.no_padding(), self.tokenizer.no_truncation()
        path = folder() / "model.safetensors"
        with open(path, "rb") as f:
            size = struct.unpack("<Q", f.read(8))[0]
            entry = json.loads(f.read(size))["language_model.embed_tokens.weight"]
        self.table = np.memmap(path, np.uint16, "r", 8 + size + entry["data_offsets"][0], tuple(entry["shape"]))

    def ids(self, text: str) -> list[int]:
        return [BOS, *self.tokenizer.encode(text, add_special_tokens=False).ids[: self.longest - 2], EOS]

    def vectors(self, ids: np.ndarray) -> torch.Tensor:
        raw = torch.from_numpy(self.table[ids].view(np.int16).copy())
        return raw.view(torch.bfloat16).float() * HIDDEN**0.5

    def batch(self, rows: list[list[int]], length=None):
        """(word vectors, mask), padded on the right to a multiple of 32."""
        length = length or min(self.longest, -(-max(map(len, rows)) // 32) * 32)
        ids = np.full((len(rows), length), PAD, np.int64)
        mask = torch.zeros(len(rows), length)
        for n, row in enumerate(rows):
            ids[n, : len(row)] = row
            mask[n, : len(row)] = 1
        return self.vectors(ids), mask
