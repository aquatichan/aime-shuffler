"""Shared record types for every pipeline stage.

Each stage reads and writes JSONL files of `Item` records in `work/`.
"""

from __future__ import annotations

import json
import re
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Iterable, Iterator


@dataclass
class Solution:
    body: str  # Markdown + LaTeX ($...$ / $$...$$); [asy] blocks are left inline
    author: str | None = None
    source_url: str | None = None


@dataclass
class Item:
    id: str  # stable, human-readable: aime-2019-I-07, amc12-2022-A-23, hmmt-2018-feb-geo-06
    source: str  # aops | hf | hmmt | pumac | smt | bmt | mpfg | cmimc | arml
    contest: str  # AIME, AMC 12, AHSME, HMMT February, ...
    year: int
    number: int
    statement: str
    answer: str | None = None
    season: str | None = None  # I / II / A / B / feb / nov / fall ...
    round: str | None = None  # geo, algnt, team, guts-3, individual, ...
    answer_format: str | None = None  # integer_0_999 | integer | rational | expression | choice
    choices: dict[str, str] = field(default_factory=dict)  # AMC: {"A": "5", ...}
    solutions: list[Solution] = field(default_factory=list)
    asy: list[str] = field(default_factory=list)  # Asymptote sources found in the statement
    figures: list[str] = field(default_factory=list)  # relative asset paths
    source_url: str | None = None
    attribution: str | None = None
    difficulty: float | None = None  # AoPS competition-rating scale
    band: str | None = None  # A1 | A2 | A3
    confidence: float = 1.0  # extraction confidence, 0..1
    topics: list[str] = field(default_factory=list)
    flags: list[str] = field(default_factory=list)  # proof, depends_on_previous, edited, needs_review ...

    def to_json(self) -> str:
        return json.dumps(asdict(self), ensure_ascii=False)

    @staticmethod
    def from_dict(d: dict) -> "Item":
        sols = [Solution(**s) for s in d.pop("solutions", [])]
        return Item(solutions=sols, **d)


def write_jsonl(path: Path, items: Iterable[Item]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    n = 0
    with path.open("w", encoding="utf-8") as f:
        for it in items:
            f.write(it.to_json() + "\n")
            n += 1
    return n


def read_jsonl(path: Path) -> Iterator[Item]:
    with path.open(encoding="utf-8") as f:
        for line in f:
            if line.strip():
                yield Item.from_dict(json.loads(line))


_INT_RE = re.compile(r"^-?\d+$")
_RATIONAL_RE = re.compile(r"^-?\d+\s*/\s*\d+$|^-?\\[dt]?frac\{\d+\}\{\d+\}$")


def classify_answer(ans: str | None) -> str | None:
    """Bucket an answer string so the app can offer an 'AIME format only' filter."""
    if ans is None:
        return None
    a = ans.strip().strip("$").strip()
    if _INT_RE.match(a):
        v = int(a)
        return "integer_0_999" if 0 <= v <= 999 else "integer"
    if _RATIONAL_RE.match(a.replace(" ", "")):
        return "rational"
    return "expression"


ASY_RE = re.compile(r"\[asy\](.*?)\[/asy\]", re.S | re.I)


def extract_asy(text: str) -> list[str]:
    return [m.strip() for m in ASY_RE.findall(text)]
