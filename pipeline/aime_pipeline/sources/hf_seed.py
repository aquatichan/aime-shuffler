"""Seed the bank from Hugging Face datasets.

- gneubig/aime-1983-2024 (CC0): AIME statements + answers, no solutions.
- MathArena/aime_2025, MathArena/aime_2026: recent AIMEs (rows 1-15 = I, 16-30 = II).
- Prompt48/AIME_Problem_Set_1983-2024: AIME rows with the first AoPS Wiki solution.
  Its labels are partly misaligned, so rows are matched to problems by statement
  text, and a solution is attached only when its final \\boxed{} answer equals the
  official answer. Rows matching no known problem fill gaps, flagged for review.
- edev2000/amc12-full: AMC 12 2000-2025 with answer choices; #21-25 are kept.

AoPS itself serves scripts a Cloudflare bot check, so the wiki isn't crawled.
Every AIME/AMC item links to its AoPS page so the app can open it in a browser.
"""

from __future__ import annotations

import csv
import io
import json
import re
from dataclasses import dataclass, field
from typing import Iterator

import pyarrow.parquet as pq

from ..fetch import Fetcher
from ..model import Item, Solution, classify_answer, extract_asy
from .aops_wiki import Contest, human_url, parse_choices

GNEUBIG_CSV = "https://huggingface.co/datasets/gneubig/aime-1983-2024/resolve/main/AIME_Dataset_1983_2024.csv"
MATHARENA_AIME = {2025: "MathArena/aime_2025", 2026: "MathArena/aime_2026"}
PROMPT48 = "Prompt48/AIME_Problem_Set_1983-2024"
ZUOM = "zuom/AIME-solutions"  # every AoPS solution per problem, wording intact; math needs repair
AMC12_JSONL = "https://huggingface.co/datasets/edev2000/amc12-full/resolve/main/amc12_dataset_full_annotated.jsonl"
MATCH_THRESHOLD = 0.6  # token Jaccard between statements
FIGURE_WORDS = re.compile(r"\b(shown|figure|diagram|pictured|below)\b", re.I)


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


def clean_answer(ans: str) -> str:
    """'080 or 081 (both were accepted)' -> '080 or 081'. The app accepts any 'or' alternative."""
    a = re.sub(r"\s*\(.*?\)\s*", " ", ans).strip()
    parts = [p.strip() for p in re.split(r"\s+or\s+", a) if p.strip()]
    return " or ".join(parts) if parts else ans.strip()


def answer_format(ans: str) -> str | None:
    parts = ans.split(" or ")
    kinds = {classify_answer(p) for p in parts}
    return kinds.pop() if len(kinds) == 1 else "expression"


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
            answer=clean_answer(r["Answer"]),
            answer_format=answer_format(clean_answer(r["Answer"])),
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


def aops_url(contest: str, year: int, season: str | None, number: int) -> str:
    c = Contest(contest, year, season, range(number, number + 1))
    return human_url(f"{c.page_prefix}/Problem {number}")


# --------------------------------------------------------------------------- Prompt48 solutions

_WORD = re.compile(r"[a-z]{3,}|\d+")
_ASY = re.compile(r"\[asy\].*?\[/asy\]", re.S | re.I)
_BOXED = re.compile(r"\\boxed\s*\{((?:[^{}]|\{[^{}]*\})*)\}")


def tokens(text: str) -> set[str]:
    return set(_WORD.findall(_ASY.sub(" ", text).lower()))


def jaccard(a: set[str], b: set[str]) -> float:
    return len(a & b) / len(a | b) if a and b else 0.0


def boxed_answer(solution: str) -> str | None:
    """Digits of the last \\boxed{...}, or None."""
    found = _BOXED.findall(solution or "")
    if not found:
        return None
    digits = re.sub(r"\D", "", found[-1])
    return digits or None


def same_answer(a: str | None, b: str | None) -> bool:
    return a is not None and b is not None and (a.lstrip("0") or "0") == (b.lstrip("0") or "0")


@dataclass
class SolutionReport:
    rows: int = 0
    attached: int = 0
    wrong_answer: int = 0
    no_boxed: int = 0
    gap_filled: int = 0
    gap_ids: list[str] = field(default_factory=list)
    full: int = 0  # problems whose solutions now come from the full AoPS set (zuom)


def _p48_label(row: dict) -> tuple[int, str | None, int] | None:
    m = re.search(r"(\d+)\s*$", str(row.get("Problem", "")))
    if not m:
        return None
    season = {"AIME_I": "I", "AIME_II": "II"}.get(row.get("Type"))
    return int(row["Year"]), season, int(m.group(1))


def attach_prompt48(items: dict[str, Item], rows: list[dict]) -> SolutionReport:
    """Adds verified AoPS solutions to `items` in place and returns what happened."""
    rep = SolutionReport(rows=len(rows))
    index = [(it, tokens(it.statement)) for it in items.values() if it.contest == "AIME"]
    for row in rows:
        q, sol = (row.get("Question") or "").strip(), (row.get("Solution") or "").strip()
        if not q:
            continue
        tq = tokens(q)
        best, score = None, 0.0
        for it, ti in index:
            j = jaccard(tq, ti)
            if j > score:
                best, score = it, j
        boxed = boxed_answer(sol)
        if best is not None and score >= MATCH_THRESHOLD:
            if boxed is None:
                rep.no_boxed += 1
            elif not same_answer(boxed, best.answer):
                rep.wrong_answer += 1  # this row's solution belongs to another problem
            elif not best.solutions:
                best.solutions.append(Solution(body=sol, author="AoPS Wiki contributors", source_url=best.source_url))
                best.confidence = max(best.confidence, 0.95)
                rep.attached += 1
            continue
        # No known problem matches: a gap in the seed. Trust the row's label for the id,
        # but nothing confirms its answer, so keep it out of normal practice.
        label = _p48_label(row)
        if label is None or boxed is None:
            continue
        year, season, n = label
        pid = aime_id(year, season, n)
        if pid in items or not (1 <= n <= 15):
            continue
        items[pid] = Item(
            id=pid, source="hf", contest="AIME", year=year, season=season, number=n, statement=q,
            answer=boxed.zfill(3) if len(boxed) <= 3 else boxed, answer_format=classify_answer(boxed),
            solutions=[Solution(body=sol, author="AoPS Wiki contributors", source_url=aops_url("AIME", year, season, n))],
            asy=extract_asy(q), source_url=aops_url("AIME", year, season, n),
            attribution="Problem © MAA. Text and solution via Prompt48/AIME_Problem_Set_1983-2024 (copied from the AoPS Wiki).",
            confidence=0.6, flags=["unverified_answer", "needs_review"],
        )
        rep.gap_filled += 1
        rep.gap_ids.append(pid)
    return rep


# --------------------------------------------------------------------------- full AoPS solutions

_DELIM = re.compile(r"(?<!\\)\$\$|(?<!\\)\$|(?<!\\)\\[\[\]()]")
_CLOSER = {"$": "$", "$$": "$$", "\\[": "\\]", "\\(": "\\)"}
_PROSE = re.compile(r"[A-Za-z]{2,}[,.]?\s+[A-Za-z]{2,}[,.]?\s+[A-Za-z]{2,}")


def _open_math_at(text: str, pos: int) -> str | None:
    """The math delimiter ($ or $$) that is open at `pos`, or None if `pos` is in text."""
    open_ = None
    for m in _DELIM.finditer(text, 0, pos):
        d = m.group()
        if open_ is None:
            if d in _CLOSER:  # a stray \] or \) in text is ignored
                open_ = d
        elif d == _CLOSER[open_]:
            open_ = None
    return open_


def math_is_balanced(text: str) -> bool:
    return _open_math_at(text, len(text)) is None


def repair_solution(body: str, answer: str | None) -> str:
    """Undo the damage in the zuom scrape: `\\boxed{060}$` came out as `060` with the closing
    delimiter gone, so the rest of the paragraph turned into math. Wherever the official
    answer sits inside open math with prose (or nothing) after it, close the math there.
    Stray delimiters left over are removed. Also `{$\\frac` -> `{\\frac`."""
    t = body.replace("{$\\", "{\\")
    nums = [a.lstrip("0") or "0" for a in re.findall(r"\d+", answer or "")]
    if nums:
        pat = re.compile(r"(?<![\d.])0*(?:" + "|".join(map(re.escape, nums)) + r")(?![\d^])")
        # Last occurrence first: the final answer is where \boxed{...} was, and closing math
        # there leaves earlier copies of the number inside it.
        for m in reversed(list(pat.finditer(t))):
            d = _open_math_at(t, m.start())
            if not d:
                continue
            nxt = _DELIM.search(t, m.end())
            between = t[m.end(): nxt.start() if nxt else len(t)]
            if not (nxt is None or (_PROSE.search(between) and "\\" not in between)):
                continue
            # Close any groups the answer sits in ("\\textbf{057}"), but never close math
            # inside a group that isn't closed right here ("\\sqrt{130}...").
            opener = max(i.start() for i in _DELIM.finditer(t, 0, m.start()) if i.group() == d)
            depth = t.count("{", opener, m.end()) - t.count("}", opener, m.end())
            end = m.end()
            while depth > 0 and end < len(t) and t[end] == "}":
                end, depth = end + 1, depth - 1
            if depth > 0:
                continue
            t = t[:end] + _CLOSER[d] + t[end:]
    # Whatever is still unclosed was a stray delimiter: drop the last opener until balanced.
    for _ in range(6):
        d = _open_math_at(t, len(t))
        if d is None:
            break
        last = None
        for m in _DELIM.finditer(t):
            if m.group() == d:
                last = m
        if last is None:
            break
        t = t[:last.start()] + t[last.end():]
    return t


_SOL_HEAD = re.compile(r"^\s*Solution\s*\d*(?:\s*\([^)]{0,40}\))?\s*[:.]?\s+(?=[A-Z$\\])")
_SIGNATURE = re.compile(r"(?:\s*[-~]\s*~?\s*[\w.\-]+(?:\s*(?:,|and|&)\s*~?[\w.\-]+)*\s*)$")


def clean_zuom_solution(body: str, answer: str | None) -> tuple[str, str | None] | None:
    """Repaired body and author (the ~signature), or None if the math still can't be paired up."""
    t = _SOL_HEAD.sub("", body.strip())
    author = None
    m = re.search(r"\s~\s?([\w.\-]+(?:\s*(?:,|and|&)\s*~?[\w.\-]+)*)\s*$", t)
    if m:
        author, t = m.group(1).strip(), t[:m.start()].rstrip()
    t = repair_solution(t, answer)
    if not t or not math_is_balanced(t):
        return None
    return t, author


def attach_zuom(items: dict[str, Item], rows: list[dict]) -> int:
    """Replace each AIME problem's solutions with all of its AoPS solutions from zuom, when at
    least one survives repair. Rows are matched by year/part/number and checked by text."""
    replaced = 0
    for row in rows:
        try:
            year, n = int(row["Year"]), int(row["Problem Number"])
        except (TypeError, ValueError, KeyError):
            continue
        part = row.get("Part") if row.get("Part") in ("I", "II") else None
        it = items.get(aime_id(year, part, n))
        if it is None or jaccard(tokens(row.get("Question") or ""), tokens(it.statement)) < MATCH_THRESHOLD:
            continue
        sols, seen = [], set()
        for body in list(row.get("Solution") or []):
            cleaned = clean_zuom_solution(str(body), it.answer)
            if not cleaned:
                continue
            key = re.sub(r"\s+", " ", cleaned[0])
            if key in seen:
                continue
            seen.add(key)
            sols.append(Solution(body=cleaned[0], author=cleaned[1] or "AoPS Wiki contributors",
                                 source_url=it.source_url))
        if sols:
            it.solutions = sols
            it.confidence = max(it.confidence, 0.95)
            replaced += 1
    return replaced


# --------------------------------------------------------------------------- AMC 12 #21-25


def amc12_items(f: Fetcher) -> Iterator[Item]:
    for line in f.get_text(AMC12_JSONL).splitlines():
        if not line.strip():
            continue
        r = json.loads(line)
        m = re.fullmatch(r"(\d{4})([AB]?)-P(\d+)", r["problem_id"])
        if not m:
            continue
        year, letter, n = int(m.group(1)), m.group(2), int(m.group(3))
        if n < 21:
            continue
        season = None if year < 2002 else (letter or None)
        # This dataset fences Asymptote as ```asy ... ```; use the [asy] form the rest of the bank uses.
        stmt = re.sub(r"```asy\s*(.*?)```", r"[asy]\1[/asy]", r["question"].strip(), flags=re.S)
        choices = parse_choices(stmt)
        flags = []
        if FIGURE_WORDS.search(stmt) and "[asy]" not in stmt:
            flags += ["figure_missing", "needs_review"]
        if not choices:
            flags.append("no_choices")
        c = Contest("AMC 12", year, season, range(n, n + 1))
        yield Item(
            id=c.item_id(n), source="hf", contest="AMC 12", year=year, season=season, number=n,
            statement=stmt, answer=r["answer"].strip(), answer_format="choice", choices=choices,
            asy=extract_asy(stmt), source_url=aops_url("AMC 12", year, season, n),
            attribution="Problem © MAA. Text via edev2000/amc12-full.",
            confidence=0.9, flags=flags,
        )


# --------------------------------------------------------------------------- entry point


@dataclass
class SeedResult:
    aime: list[Item]
    amc: list[Item]
    solutions: SolutionReport


def collect(f: Fetcher) -> SeedResult:
    items = {it.id: it for it in gneubig_items(f)}
    for it in matharena_aime_items(f):
        items.setdefault(it.id, it)
    for it in items.values():
        it.source_url = aops_url("AIME", it.year, it.season, it.number)
    rep = attach_prompt48(items, _hf_parquet(f, PROMPT48))
    rep.full = attach_zuom(items, _hf_parquet(f, ZUOM))
    aime = sorted(items.values(), key=lambda i: (i.year, i.season or "", i.number))
    amc = sorted(amc12_items(f), key=lambda i: (i.year, i.season or "", i.number))
    return SeedResult(aime=aime, amc=amc, solutions=rep)
