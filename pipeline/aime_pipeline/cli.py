"""Command-line entry point: `uv run aime-pipeline <stage> ...`."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from .fetch import Fetcher
from .model import read_jsonl, write_jsonl

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "work"
DIST = ROOT / "dist"


def cmd_seed(a):
    from .sources import hf_seed

    r = hf_seed.collect(Fetcher(min_interval=0.2))
    n = write_jsonl(WORK / "hf.jsonl", r.aime)
    m = write_jsonl(WORK / "amc12.jsonl", r.amc)
    s = r.solutions
    modern = sum(1 for i in r.aime if i.year >= 2000)
    with_sol = sum(1 for i in r.aime if i.solutions)
    print(f"AIME: {n} problems -> work/hf.jsonl ({n - modern} from 1983-1999, {modern} from 2000 on)")
    print(f"  solutions attached: {with_sol} (verified against the official answer)")
    print(f"  skipped solutions: {s.wrong_answer} belonged to another problem, {s.no_boxed} had no final answer")
    print(f"  gaps filled: {s.gap_filled} (answers unverified, hidden until reviewed)")
    flagged = sum(1 for i in r.amc if "needs_review" in i.flags)
    print(f"AMC 12 #21-25: {m} problems -> work/amc12.jsonl ({flagged} refer to a missing figure)")


def cmd_aops(a):
    from .fetch import FetchError
    from .sources import aops_wiki

    only = set(a.only.split(",")) if a.only else None
    out = Path(a.out)
    items = []
    print("Fetching AoPS Wiki pages, about 1 per second. One line per problem, a summary per contest.", flush=True)
    status = 0
    try:
        for it in aops_wiki.crawl(Fetcher(min_interval=1.0), only=only, last_year=a.last_year):
            items.append(it)
            ans = it.answer or "no answer"
            print(f"  {it.id:<20} {len(it.solutions)} solution(s), answer {ans}", flush=True)
            if a.limit and len(items) >= a.limit:
                break
    except (FetchError, aops_wiki.AoPSEmpty) as e:
        print(f"\nStopped: {e}", file=sys.stderr)
        status = 1
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        status = 130
    # Keep whatever was fetched; pages are cached, so a rerun only fetches the rest.
    n = write_jsonl(out, items)
    print(f"wrote {n} problems to {out}")
    if status:
        sys.exit(status)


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


def cmd_extract_images(a):
    from .extract import image_extract

    image_extract.run(a)


def cmd_enrich(a):
    from .enrich import ai

    ai.main(a, WORK)


def cmd_fixmath(a):
    from .enrich import mathfix

    mathfix.main(a, WORK)


def cmd_stats(a):
    """What's in a bank: problems per source, and how many are hidden for review."""
    import sqlite3

    db = Path(a.db) if a.db else DIST / "problems.sqlite"
    if not db.exists():
        raise SystemExit(f"No bank at {db}. Run: uv run aime-pipeline build")
    c = sqlite3.connect(db)
    version = c.execute("SELECT value FROM meta WHERE key = 'version'").fetchone()[0]
    print(f"{db}  (version {version})")
    print(f"{'source':<8} {'total':>6} {'shown':>6} {'hidden':>7}   (hidden = flagged for review)")
    work = DIST.parent / "work"
    saved: dict[str, int] = {}
    for p in (work / "extracted").glob("*.json"):
        saved[p.name.split("-")[0]] = saved.get(p.name.split("-")[0], 0) + 1
    if saved:
        print("Transcribed rounds in work/extracted, and problems in work/<source>.jsonl:")
        for src, n in sorted(saved.items()):
            jl = work / f"{src}.jsonl"
            lines = sum(1 for _ in jl.open()) if jl.exists() else 0
            note = "" if lines else "   <- not collected yet: run extract-images --collect-only"
            print(f"  {src:<8} {n:>4} rounds  {lines:>5} problems{note}")
        print()
    for src, total, hidden in c.execute("""
        SELECT source, COUNT(*),
               SUM(flags LIKE '%needs_review%' OR flags LIKE '%answer_mismatch%')
        FROM problem GROUP BY source ORDER BY source"""):
        print(f"{src:<8} {total:>6} {total - hidden:>6} {hidden:>7}")


def cmd_build(a):
    from .build import bundle

    inputs = [Path(p) for p in a.inputs] or sorted(WORK.glob("*.jsonl"))
    out = bundle.build(inputs, DIST)
    print(f"built {out}")


def main(argv: list[str] | None = None) -> None:
    import faulthandler

    faulthandler.enable()  # if a native library crashes, print where instead of dying silently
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

    s = sub.add_parser("extract-images", help="PDF pages as images -> Gemini/OpenAI/OpenRouter/local model")
    s.add_argument("--provider", choices=["gemini", "openai", "openrouter", "local"], required=True)
    s.add_argument("--model", help="model id, or several comma-separated: the next is used when one is overloaded")
    s.add_argument("--list-models", action="store_true", help="print the models your key can use, then exit")
    s.add_argument("--sources", help="comma list, default all manifests")
    s.add_argument("--limit", type=int, help="only the first N PDF sets (try a few first)")
    s.add_argument("--delay", type=float, default=4.0, help="seconds between requests (free tiers are rate-limited)")
    s.add_argument("--workers", type=int, default=1, help="rounds to process at the same time (paid keys: try 4-8)")
    s.add_argument("--collect-only", action="store_true",
                   help="don't call the model; just rebuild work/<source>.jsonl from the rounds already finished")
    s.add_argument("--estimate", action="store_true", help="count remaining pages and estimate the cost, then exit")
    s.add_argument("--price-in", type=float, default=0.10, help="$ per million input tokens (for --estimate)")
    s.add_argument("--price-out", type=float, default=0.40, help="$ per million output tokens (for --estimate)")
    s.set_defaults(fn=cmd_extract_images)

    s = sub.add_parser("enrich", help="AI topic tags, difficulty ratings, and checked solutions")
    s.add_argument("--provider", choices=["gemini", "openai", "openrouter", "local"], required=True)
    s.add_argument("--model", help="model id, or several comma-separated: the next is used when one is overloaded")
    s.add_argument("--tasks", help="comma list of topics,difficulty,solutions,check (default: the first three)")
    s.add_argument("--workers", type=int, default=4, help="requests at the same time")
    s.add_argument("--delay", type=float, default=0.0, help="seconds to wait after each request")
    s.add_argument("--limit", type=int, help="only the first N problems per task (try a few first)")
    s.add_argument("--check-size", type=int, default=60, help="real AIME problems to rate per check run")
    s.add_argument("--estimate", action="store_true", help="count what's left and estimate the cost, then exit")
    s.add_argument("--price-in", type=float, default=1.25, help="$ per million input tokens (for --estimate)")
    s.add_argument("--price-out", type=float, default=10.0, help="$ per million output tokens (for --estimate)")
    s.set_defaults(fn=cmd_enrich)

    s = sub.add_parser("fixmath", help="AI-repair math that doesn't render; keeps only repairs that render "
                                        "cleanly and leave the text unchanged")
    s.add_argument("--provider", choices=["gemini", "openai", "openrouter", "local"], required=True)
    s.add_argument("--model", help="model id, or several comma-separated")
    s.add_argument("--workers", type=int, default=4, help="requests at the same time")
    s.add_argument("--delay", type=float, default=0.0, help="seconds to wait after each request")
    s.add_argument("--limit", type=int, help="only the first N broken pieces (try a few first)")
    s.add_argument("--estimate", action="store_true", help="count what's broken and estimate the cost, then exit")
    s.add_argument("--price-in", type=float, default=1.25, help="$ per million input tokens (for --estimate)")
    s.add_argument("--price-out", type=float, default=10.0, help="$ per million output tokens (for --estimate)")
    s.set_defaults(fn=cmd_fixmath)

    s = sub.add_parser("stats", help="count problems per source in a bank")
    s.add_argument("db", nargs="?", help="bank file (default dist/problems.sqlite)")
    s.set_defaults(fn=cmd_stats)

    s = sub.add_parser("build", help="merge work/*.jsonl -> dist/problems-<version>.sqlite")
    s.add_argument("inputs", nargs="*")
    s.set_defaults(fn=cmd_build)

    a = p.parse_args(argv)
    a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
