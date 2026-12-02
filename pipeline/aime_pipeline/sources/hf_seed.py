"""Seed items from Hugging Face datasets.

- gneubig/aime-1983-2024 (CC0): AIME statements + answers, no solutions.
- MathArena/aime_2025, MathArena/aime_2026: recent AIMEs (rows 1-15 = I, 16-30 = II).

These give a usable bank before the AoPS scrape runs, and later serve as an
independent answer key to cross-check the AoPS answers.
"""

from __future__ import annotations

import csv
import io
import json
from typing import Iterator

import pyarrow.parquet as pq

from ..fetch import Fetcher
from ..model import Item, classify_answer, extract_asy

GNEUBIG_CSV = "https://huggingface.co/datasets/gneubig/aime-1983-2024/resolve/main/AIME_Dataset_1983_2024.csv"
MATHARENA_AIME = {2025: "MathArena/aime_2025", 2026: "MathArena/aime_2026"}


def aime_id(year: int, season: str | None, number: int) -> str:
    return f"aime-{year}-{season}-{number:02d}" if season else f"aime-{year}-{number:02d}"


def _hf_parquet(f: Fetcher, name: str) -> list[dict]:
    info = json.loads(f.get_text(f"https://huggingface.co/api/datasets/{name}"))
    files = [s["rfilename"] for s in info["siblings"] if s["rfilename"].endswith(".parquet")]
    rows: list[dict] = []
    for fn in sorted(files):
        b = f.get(f"https://huggingface.co/datasets/{name}/resolve/main/{fn}")
        rows += pq.read_table(io.BytesIO(b)).to_pylist()
    return rows


def gneubig_items(f: Fetcher) -> Iterator[Item]:
    text = f.get_text(GNEUBIG_CSV)
    for r in csv.DictReader(io.StringIO(text)):
        year, num = int(r["Year"]), int(r["Problem Number"])
        season = r["Part"].strip() or None
        stmt = r["Question"].strip()
        yield Item(
            id=aime_id(year, season, num),
            source="hf",
            contest="AIME",
            year=year,
            season=season,
            number=num,
            statement=stmt,
            answer=r["Answer"].strip(),
            answer_format=classify_answer(r["Answer"]),
            asy=extract_asy(stmt),
            source_url="https://huggingface.co/datasets/gneubig/aime-1983-2024",
            attribution="Problem © MAA. Text via gneubig/aime-1983-2024 (CC0).",
            confidence=0.9,  # no solutions yet; AoPS scrape upgrades this
        )


def matharena_aime_items(f: Fetcher) -> Iterator[Item]:
    for year, name in MATHARENA_AIME.items():
        rows = _hf_parquet(f, name)
        for r in rows:
            idx = int(r["problem_idx"])
            season, num = ("I", idx) if idx <= 15 else ("II", idx - 15)
            stmt = r["problem"].strip()
            # MathArena embeds figures as TikZ, which the app can't draw; the AoPS
            # crawl replaces these items with an [asy] version.
            flags = ["figure_tikz", "needs_review"] if "tikzpicture" in stmt else []
            yield Item(
                flags=flags,
                id=aime_id(year, season, num),
                source="hf",
                contest="AIME",
                year=year,
                season=season,
                number=num,
                statement=stmt,
                answer=str(r["answer"]).strip(),
                answer_format=classify_answer(str(r["answer"])),
                asy=extract_asy(stmt),
                source_url=f"https://huggingface.co/datasets/{name}",
                attribution=f"Problem © MAA. Text via {name} (CC BY-NC-SA 4.0).",
                confidence=0.9,
            )


def collect(f: Fetcher) -> list[Item]:
    items = {it.id: it for it in gneubig_items(f)}
    for it in matharena_aime_items(f):
        items.setdefault(it.id, it)
    return sorted(items.values(), key=lambda i: (i.year, i.season or "", i.number))
