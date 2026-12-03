"""Merge work/*.jsonl into dist/problems-<version>.sqlite (+ dist/assets/).

Merge rules for the same id:
- AoPS beats the HF seed (it has solutions); a different answer between the two
  is recorded in the report and flags the item `answer_mismatch`.
- Otherwise the record with more solutions wins.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sqlite3
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

from ..enrich import difficulty
from ..model import Item, Solution, read_jsonl, write_jsonl

SCHEMA_VERSION = 1

DDL = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE problem(
  id TEXT PRIMARY KEY,
  source TEXT NOT NULL,
  contest TEXT NOT NULL,
  year INTEGER NOT NULL,
  season TEXT,
  round TEXT,
  number INTEGER NOT NULL,
  statement TEXT NOT NULL,
  answer TEXT,
  answer_format TEXT,
  choices TEXT NOT NULL DEFAULT '{}',
  difficulty REAL,
  band TEXT,
  confidence REAL NOT NULL,
  topics TEXT NOT NULL DEFAULT '[]',
  asy TEXT NOT NULL DEFAULT '[]',
  figures TEXT NOT NULL DEFAULT '[]',
  source_url TEXT,
  attribution TEXT,
  flags TEXT NOT NULL DEFAULT '[]',
  rand INTEGER NOT NULL
);
CREATE INDEX problem_filter ON problem(band, source, year);
CREATE INDEX problem_rand ON problem(rand);
CREATE TABLE solution(
  problem_id TEXT NOT NULL REFERENCES problem(id),
  idx INTEGER NOT NULL,
  body TEXT NOT NULL,
  author TEXT,
  source_url TEXT,
  PRIMARY KEY(problem_id, idx)
);
CREATE VIRTUAL TABLE problem_fts USING fts5(id UNINDEXED, statement, solutions, tokenize='porter unicode61');
"""


def merge(paths: list[Path]) -> tuple[list[Item], list[str]]:
    by_id: dict[str, Item] = {}
    report: list[str] = []
    # Load HF first so AoPS / tournament records replace it.
    order = sorted(paths, key=lambda p: (p.stem != "hf", p.name))
    for p in order:
        for it in read_jsonl(p):
            old = by_id.get(it.id)
            if old is None:
                by_id[it.id] = it
                continue
            a_old, a_new = (old.answer or "").lstrip("0"), (it.answer or "").lstrip("0")
            if a_old and a_new and a_old != a_new and it.answer_format != "choice":
                report.append(f"answer mismatch {it.id}: {old.source}={old.answer} {it.source}={it.answer}")
                it.flags.append("answer_mismatch")
            if old.source == "hf" or len(it.solutions) >= len(old.solutions):
                if not it.answer and old.answer:
                    it.answer, it.answer_format = old.answer, old.answer_format
                by_id[it.id] = it
    return list(by_id.values()), report


def validate(items: list[Item]) -> list[str]:
    out = []
    aime = Counter((i.year, i.season) for i in items if i.contest == "AIME")
    for (y, s), n in sorted(aime.items(), key=lambda kv: (kv[0][0], kv[0][1] or "")):
        if n != 15:
            out.append(f"AIME {y} {s or ''}: {n}/15 problems")
    for i in items:
        if i.contest == "AIME" and i.answer_format not in ("integer_0_999", None):
            out.append(f"{i.id}: AIME answer not 0-999 ({i.answer})")
        if not i.answer:
            out.append(f"{i.id}: no answer")
    return out


def apply_enrichment(items: list[Item], work: Path) -> tuple[dict[str, float], list[str]]:
    """Fold in work/enrich/*.jsonl (topics, verified AI solutions). Returns AI difficulty
    ratings by id and summary lines. Results made from an older statement are ignored."""
    from ..enrich import ai

    topics = ai.load_results(work, "topics")
    rates = ai.load_results(work, "difficulty")
    sols = ai.load_results(work, "solutions")
    cal = ai.calibration(work)
    ratings: dict[str, float] = {}
    n_top = n_sol = 0
    for it in items:
        if (t := ai.current(topics, it)) and t.get("topics"):
            it.topics = list(t["topics"])
            n_top += 1
        if (r := ai.current(rates, it)) and r.get("position") is not None:
            ratings[it.id] = ai.position_to_rating(ai.calibrated(float(r["position"]), cal))
        if (s := ai.current(sols, it)) and s.get("ok") and not it.solutions:
            it.solutions.append(Solution(
                body=s["solution"], author=f"AI-written ({s.get('model', 'model')}), final answer checked"))
            if "ai_solution" not in it.flags:
                it.flags.append("ai_solution")
            n_sol += 1
    lines = []
    if cal and ratings:
        (mx, my, k), n = cal
        lines.append(f"Difficulty correction from {n} checked AIME problems: AI positions shifted "
                     f"{my - mx:+.1f} and stretched x{k:.2f}")
    if n_top or ratings or n_sol:
        lines.append(f"AI enrichment: topics on {n_top}, difficulty ratings on {len(ratings)}, "
                     f"{n_sol} AI-written solutions")
    return ratings, lines


CORRECTIONS = Path(__file__).resolve().parents[2] / "corrections.json"


def apply_corrections(items: list[Item], path: Path = CORRECTIONS) -> list[str]:
    """Hand fixes for problems whose source text is broken: {id: {field: value, "why": ...}}."""
    if not path.exists():
        return []
    fixes = json.loads(path.read_text())
    lines = []
    for it in items:
        for field, value in fixes.get(it.id, {}).items():
            if field != "why" and hasattr(it, field):
                setattr(it, field, value)
                lines.append(f"corrected {it.id}.{field}")
    return lines


MATHCHECK = Path(__file__).resolve().parents[3] / "app" / "scripts" / "mathcheck"


def mathcheck(rows: list[dict]) -> "list[dict] | str":
    """Render rows ({id, statement, choices, solutions: [{body}]}) through the app's math page
    (app/scripts/mathcheck, needs Node.js). Returns the failures ({id, where, kind}), or a note
    saying why the check couldn't run."""
    import shutil as sh
    import subprocess
    import tempfile

    if not sh.which("node") or not (MATHCHECK / "node_modules" / "jsdom").exists():
        return "math check skipped (to enable: brew install node, then app/scripts/check-math.sh once)"
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "items.jsonl", Path(tmp) / "failures.json"
        src.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
        r = subprocess.run(["node", str(MATHCHECK / "check.js"), str(src)],
                           env={**os.environ, "JSON_OUT": str(out), "SHOW": "0"}, capture_output=True, text=True)
        if r.returncode != 0 or not out.exists():
            return f"math check failed to run: {r.stderr.strip()[:300]}"
        return json.loads(out.read_text())


def drop_unrenderable(items: list[Item]) -> list[str]:
    """The last gate: nothing that renders broken is shown by default. A broken solution is dropped
    when its problem keeps another; a broken statement is hidden from Shuffle (needs_review)."""
    from ..enrich.mathfix import to_rows

    failures = mathcheck(to_rows(items))
    if isinstance(failures, str):
        return [failures]
    bad: dict[str, set[int]] = {}
    statements: set[str] = set()
    for f in failures:
        m = re.match(r"solution (\d+)$", f["where"])
        if m:
            bad.setdefault(f["id"], set()).add(int(m.group(1)) - 1)
        else:
            statements.add(f["id"])
    dropped = kept_broken = 0
    for it in items:
        idx = bad.get(it.id)
        if idx and len(idx) < len(it.solutions):
            it.solutions = [s for k, s in enumerate(it.solutions) if k not in idx]
            dropped += len(idx)
        elif idx:
            kept_broken += 1  # every solution has a flaw: keep them rather than show none
        if it.id in statements:
            for flag in ("math_broken", "needs_review"):
                if flag not in it.flags:
                    it.flags.append(flag)
    lines = [f"math check: dropped {dropped} solutions that don't render (their problems keep others); "
             f"{len(statements)} statements don't render and are hidden from Shuffle; "
             f"{kept_broken} problems have only imperfect solutions"]
    if dropped or statements or kept_broken:
        lines.append("  to repair these with AI: aime-pipeline fixmath --provider ... --model ..., then build again")
    return lines


def build(paths: list[Path], dist: Path) -> Path:
    items, report = merge(paths)
    report += apply_corrections(items)
    from ..enrich.mathfix import apply_fixes
    n_fixed = apply_fixes(items, paths[0].parent if paths else Path("."))
    math_notes = ([f"math repairs applied: {n_fixed}"] if n_fixed else []) + drop_unrenderable(items)
    report += math_notes
    work = paths[0].parent if paths else Path(".")
    ratings, summary = apply_enrichment(items, work)
    drops = Counter()
    kept = difficulty.apply(items, drops, ai=ratings)
    report += validate(kept)
    tagged = sum(1 for it in kept if it.topics)
    summary.append(f"Topics: {tagged} of {len(kept)} problems tagged"
                   + ("" if tagged * 10 >= len(kept) * 9 else
                      "  (to tag the rest: aime-pipeline enrich --provider ... --tasks topics, then build again)"))

    version = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M")
    dist.mkdir(parents=True, exist_ok=True)
    out = dist / f"problems-{version}.sqlite"
    out.unlink(missing_ok=True)  # a second build within the same minute replaces the first
    con = sqlite3.connect(out)
    con.executescript(DDL)

    import random

    rng = random.Random(version)
    (dist / "assets").mkdir(exist_ok=True)
    for it in sorted(kept, key=lambda i: i.id):
        for rel in it.figures:
            src = work / rel
            if src.exists():
                shutil.copy2(src, dist / rel)
        con.execute(
            "INSERT INTO problem VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                it.id, it.source, it.contest, it.year, it.season, it.round, it.number,
                it.statement, it.answer, it.answer_format, json.dumps(it.choices),
                it.difficulty, it.band, it.confidence, json.dumps(it.topics),
                json.dumps(it.asy), json.dumps(it.figures), it.source_url, it.attribution,
                json.dumps(it.flags), rng.getrandbits(62),
            ),
        )
        for k, s in enumerate(it.solutions):
            con.execute(
                "INSERT INTO solution VALUES (?,?,?,?,?)", (it.id, k, s.body, s.author, s.source_url)
            )
        con.execute(
            "INSERT INTO problem_fts VALUES (?,?,?)",
            (it.id, it.statement, "\n\n".join(s.body for s in it.solutions)),
        )

    counts = {
        "total": len(kept),
        "by_source": Counter(i.source for i in kept),
        "by_contest": Counter(i.contest for i in kept),
        "by_band": Counter(i.band for i in kept),
        "with_solutions": sum(1 for i in kept if i.solutions),
        "dropped": len(items) - len(kept),
    }
    meta = {
        "schema_version": str(SCHEMA_VERSION),
        "version": version,
        "built_at": datetime.now(timezone.utc).isoformat(),
        "counts": json.dumps(counts),
    }
    con.executemany("INSERT INTO meta VALUES (?,?)", meta.items())
    con.commit()
    con.execute("VACUUM")
    con.close()

    latest = dist / "problems.sqlite"
    shutil.copy2(out, latest)
    (dist / f"report-{version}.txt").write_text("\n".join(report) + "\n")
    print(json.dumps(counts, indent=1, default=dict))
    print("\nPer source: kept, and why the rest were left out")
    for src in sorted({s for s, _ in drops}):
        reasons = sorted(((r, n) for (s2, r), n in drops.items() if s2 == src and r != "kept"), key=lambda x: -x[1])
        kept_n = drops[(src, "kept")]
        detail = ", ".join(f"{n} {r.replace('_', ' ')}" for r, n in reasons) or "none left out"
        print(f"  {src:<8} kept {kept_n:>5}   left out: {detail}")
    for line in summary + math_notes:
        print(line)
    print(f"{len(report)} report lines -> dist/report-{version}.txt")
    return out
