"""Where things are kept. Text, labels and weights come from someone's screen, so nothing is written to the repository."""

import os
from pathlib import Path

HOME = Path.home()
DATA_DIR = Path(
    os.environ.get(
        "FRAME_MODEL_DIR",
        HOME / "Library/Application Support/io.github.calvingunther66.skymac/frame-model",
    )
)


def private(name: str) -> Path:
    """A path in the owner-only output folder."""
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    DATA_DIR.chmod(0o700)
    return DATA_DIR / name


def seal(path: Path) -> Path:
    path.chmod(0o600)
    return path
