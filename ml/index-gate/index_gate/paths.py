"""Where things are read from and written to. Nothing private is ever written inside the repository."""

import os
from pathlib import Path

HOME = Path.home()
DEFAULT_DB = HOME / "Library/Application Support/Retrace/retrace.db"
DENY_LIST = HOME / "dev/retrace-mcp/retrace_mcp.toml"
DATA_DIR = Path(
    os.environ.get(
        "INDEX_GATE_DIR",
        HOME / "Library/Application Support/io.github.calvingunther66.skymac/index-gate",
    )
)


def data_dir() -> Path:
    """The private output folder (owner-only)."""
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    DATA_DIR.chmod(0o700)
    return DATA_DIR
