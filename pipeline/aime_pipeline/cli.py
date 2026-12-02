"""Command-line entry point: `uv run aime-pipeline <stage> ...`."""

from __future__ import annotations

import argparse
import sys
from collections import Counter
from pathlib import Path

from .fetch import Fetcher
from .model import read_jsonl, write_jsonl

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "work"
DIST = ROOT / "dist"


def cmd_seed(a):
    from .sources import hf_seed

    items = hf_seed.collect(Fetcher(min_interval=0.2))
    n = write_jsonl(WORK / "hf.jsonl", items)
    print(f"wrote {n} items to work/hf.jsonl", Counter(i.year >= 2000 for i in items))


def cmd_aops(a):
    from .sources import aops_wiki

    only = set(a.only.split(",")) if a.only else None
    items = []
    for it in aops_wiki.crawl(Fetcher(min_interval=1.0), only=only, last_year=a.last_year):
        items.append(it)
        if len(items) % 25 == 0:
            print(f"  {len(items)} … {it.id}", flush=True)
        if a.limit and len(items) >= a.limit:
            break
    n = write_jsonl(Path(a.out), items)
    print(f"wrote {n} items to {a.out}")


def cmd_discover(a):
    from .sources import tournaments as T

    f = Fetcher(min_interval=0.5)
    names = a.sources.split(",") if a.sources else list(T.DISCOVERERS)
    for name in names:
        sets = list(T.DISCOVERERS[name](f))
        p = T.write_manifest(name, sets)
        missing_sol = sum(1 for s in sets if not s.solutions_url)
        years = sorted({s.year for s in sets})
        print(f"{name}: {len(sets)} sets, years {years[:1]}..{years[-1:]}, {missing_sol} without solutions -> {p.name}")


def cmd_extract(a):
    from .extract import pdf_extract

    pdf_extract.main(a)


def cmd_build(a):
    from .build import bundle

    inputs = [Path(p) for p in a.inputs] or sorted(WORK.glob("*.jsonl"))
    out = bundle.build(inputs, DIST)
    print(f"built {out}")


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(prog="aime-pipeline")
    sub = p.add_subparsers(required=True)

    s = sub.add_parser("seed", help="Hugging Face AIME seed -> work/hf.jsonl")
    s.set_defaults(fn=cmd_seed)

    s = sub.add_parser("aops", help="AoPS Wiki crawl (run from a home connection)")
    s.add_argument("--out", default=str(WORK / "aops.jsonl"))
    s.add_argument("--only", help="comma list: AIME,AMC 12,AHSME")
    s.add_argument("--limit", type=int, help="stop after N problems (parser spot check)")
    s.add_argument("--last-year", type=int, default=2026)
    s.set_defaults(fn=cmd_aops)

    s = sub.add_parser("discover", help="find tournament PDFs -> manifests/*.json")
    s.add_argument("--sources", help="comma list, default all")
    s.set_defaults(fn=cmd_discover)

    s = sub.add_parser("extract", help="Claude PDF extraction -> work/<source>.jsonl")
    s.add_argument("--sources", help="comma list, default all manifests")
    s.add_argument("--dry-run", action="store_true", help="count tokens and estimate cost only")
    s.add_argument("--submit", action="store_true", help="submit a Message Batch")
    s.add_argument("--collect", metavar="BATCH_ID", help="download results of a batch")
    s.add_argument("--limit", type=int, help="only the first N PDF sets")
    s.add_argument("--model", default="claude-opus-5-5")
    s.set_defaults(fn=cmd_extract)

    s = sub.add_parser("build", help="merge work/*.jsonl -> dist/problems-<version>.sqlite")
    s.add_argument("inputs", nargs="*")
    s.set_defaults(fn=cmd_build)

    a = p.parse_args(argv)
    a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
