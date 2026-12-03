"""Render [asy] diagrams (AIME/AMC figures stored as Asymptote code) to PNG.

DRAFT, not used by any command yet: rendering still fails (a bad -density option, and
the olympiad/cse5 modules AoPS diagrams import are not installed).

Needs the `asy` command (Asymptote) and a LaTeX for labels:
    Mac (no admin needed):  brew install asymptote   and TinyTeX (see README)
    Linux:                  apt-get install asymptote

Renders are cached by a hash of the source in work/assets/asy/, so rebuilding is fast.
"""

from __future__ import annotations

import hashlib
import shutil
import subprocess
import tempfile
from pathlib import Path

# AoPS's renderer imports these for every diagram; olympiad and cse5 are AoPS's own helpers.
PRELUDE = """import olympiad;
import cse5;
import graph;
size(0, 0);
defaultpen(fontsize(10pt));
"""
SHIMS = Path(__file__).with_name("asy_shims")


def available() -> bool:
    return shutil.which("asy") is not None


def render(source: str, out: Path, timeout: int = 40) -> bool:
    """Render one diagram to `out` (PNG). Returns False if Asymptote couldn't draw it."""
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as d:
        dpath = Path(d)
        for shim in SHIMS.glob("*.asy"):  # olympiad.asy / cse5.asy stand-ins when the system lacks them
            shutil.copy(shim, dpath / shim.name)
        body = source if "size(" in source or "unitsize(" in source else "size(220);\n" + source
        (dpath / "fig.asy").write_text(PRELUDE + body + "\n")
        try:
            r = subprocess.run(
                ["asy", "-f", "png", "-render=0", "-antialias=2", "-density=220", "-o", "fig", "fig.asy"],
                cwd=d, capture_output=True, text=True, timeout=timeout,
            )
        except (subprocess.TimeoutExpired, FileNotFoundError):
            return False
        png = dpath / "fig.png"
        if r.returncode != 0 or not png.exists() or png.stat().st_size < 200:
            return False
        shutil.copy(png, out)
        return True


def render_cached(source: str, cache_dir: Path) -> Path | None:
    h = hashlib.sha256(source.encode()).hexdigest()[:16]
    out = cache_dir / f"{h}.png"
    fail = cache_dir / f"{h}.failed"
    if out.exists():
        return out
    if fail.exists():
        return None
    if render(source, out):
        return out
    cache_dir.mkdir(parents=True, exist_ok=True)
    fail.write_text("")
    return None
