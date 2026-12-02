"""Discover tournament PDF sets (problems + solutions) and write manifests.

Each discoverer returns PdfSet records. `aime-pipeline discover` writes them to
manifests/<source>.json, which is committed so later stages are deterministic.

ARML is not crawled: its site answers scripts with a bot-check challenge. Put
ARML PDFs in pipeline/local_pdfs/arml/ and list them in manifests/arml.json by
hand (same shape, `problems_url` may be a local path).
"""

from __future__ import annotations

import json
import re
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Callable, Iterator
from urllib.parse import urljoin

from bs4 import BeautifulSoup

from ..fetch import NOT_FOUND, S3_NOT_FOUND, Fetcher

MANIFEST_DIR = Path(__file__).resolve().parents[2] / "manifests"


@dataclass
class PdfSet:
    source: str  # hmmt | pumac | bmt | smt | cmimc | mpfg | arml
    contest: str  # display name
    year: int
    season: str | None  # feb / nov for HMMT
    round: str  # algnt, geo, team, guts, individual, ...
    problems_url: str
    solutions_url: str | None = None
    answers_url: str | None = None

    @property
    def key(self) -> str:
        parts = [self.source, str(self.year), self.season or "", self.round]
        return "-".join(p for p in parts if p)


# --------------------------------------------------------------------------- HMMT

HMMT_S3 = "https://hmmt-archive.s3.amazonaws.com/tournaments"
HMMT_ROUNDS = {
    "feb": ["alg", "algnt", "comb", "geo", "team", "team1", "team2", "guts"],
    "nov": ["gen", "gen1", "gen2", "theme", "team", "guts"],
}


def discover_hmmt(f: Fetcher, years: range = range(1998, 2027)) -> Iterator[PdfSet]:
    for y in years:
        for season, rounds in HMMT_ROUNDS.items():
            if season == "nov" and y < 2008:
                continue
            for r in rounds:
                base = f"{HMMT_S3}/{y}/{season}/{r}"
                if f.get(f"{base}/problems.pdf", missing=S3_NOT_FOUND) is None:
                    continue
                sol = f"{base}/solutions.pdf"
                yield PdfSet(
                    source="hmmt",
                    contest=f"HMMT {'February' if season == 'feb' else 'November'}",
                    year=y,
                    season=season,
                    round=r,
                    problems_url=f"{base}/problems.pdf",
                    solutions_url=sol if f.get(sol, missing=S3_NOT_FOUND) is not None else None,
                )


# --------------------------------------------------------------------------- PUMaC

PUMAC_URL = "https://pumac.princeton.edu/archives"
PUMAC_SUBJECTS = {
    "algebra": "alg",
    "combinatorics": "combo",
    "geometry": "geo",
    "number theory": "nt",
    "individual finals": "finals",
}


def parse_pumac(html: str, base: str = PUMAC_URL) -> Iterator[PdfSet]:
    """Walk headings in order: year (h1 'YYYY'), division (h2), subject (h3), then links."""
    s = BeautifulSoup(html, "html.parser")
    year = division = subject = None
    pending: dict[str, str] = {}

    def flush():
        nonlocal pending
        if year and subject and "problems" in pending:
            yield PdfSet(
                source="pumac", contest="PUMaC", year=year, season=None, round=subject,
                problems_url=pending["problems"], solutions_url=pending.get("solutions"),
            )
        pending = {}

    for el in s.find_all(["h1", "h2", "h3", "a"]):
        text = el.get_text(" ", strip=True)
        low = text.lower()
        if el.name == "h1" and re.fullmatch(r"(19|20)\d\d", text):
            yield from flush()
            year, division, subject = int(text), None, None
        elif el.name == "h2":
            yield from flush()
            subject = None
            if "division a" in low:
                division = "A"
            elif "division b" in low:
                division = "B"
            elif "team" in low:
                division, subject = "team", "team"
            else:
                division = None  # results, power round, live round...
        elif el.name == "h3" and low in PUMAC_SUBJECTS:
            yield from flush()
            subject = PUMAC_SUBJECTS[low] if division == "A" else None
        elif el.name == "a" and el.get("href", "").lower().endswith(".pdf") and subject:
            kind = "solutions" if "sol" in low else "problems" if "problem" in low else None
            if kind and kind not in pending:
                pending[kind] = urljoin(base, el["href"])
    yield from flush()


def discover_pumac(f: Fetcher) -> Iterator[PdfSet]:
    yield from parse_pumac(f.get_text(PUMAC_URL))


# --------------------------------------------------------------------------- BMT

BMT_ROUNDS = ["individual", "general", "algebra", "discrete", "geometry", "team", "guts", "calculus"]


def discover_bmt(f: Fetcher, years: range = range(2012, 2027)) -> Iterator[PdfSet]:
    for y in years:
        page = f"https://berkeley.mt/archives/bmt-{y}/"
        html = f.get_text(page, missing=NOT_FOUND)
        if not html:
            continue
        hrefs = {urljoin(page, a["href"]) for a in BeautifulSoup(html, "html.parser").find_all("a", href=True)}
        found = False
        for r in BMT_ROUNDS:
            if r == "calculus":
                continue  # not AIME material
            p = next((h for h in hrefs if h.endswith(f"/{r}-problems.pdf")), None)
            if p:
                found = True
                sol = next((h for h in hrefs if h.endswith(f"/{r}-solutions.pdf")), None)
                yield PdfSet("bmt", "BMT", y, None, r, p, sol)
        if not found:
            yield from _bmt_legacy(y, hrefs)


# Pre-2019 BMT files look like IS2014.pdf / IS2014A.pdf or ALSP18.pdf / ALSP18A.pdf,
# where the "A" twin holds answers and solutions. TB = tiebreaker, skipped.
BMT_LEGACY_PREFIX = [
    ("individual", ("IS", "IND")),
    ("team", ("TS", "TESP", "TE")),
    ("algebra", ("ANAS", "ALSP", "ALG")),
    ("geometry", ("GEOS", "GEOSP", "GEO")),
    ("discrete", ("DISS", "COSP", "DIS")),
    ("nt", ("NTSP", "NT")),
]


def _bmt_legacy(year: int, hrefs: set[str]) -> Iterator[PdfSet]:
    names = {h.rsplit("/", 1)[-1][:-4].upper(): h for h in hrefs if h.lower().endswith(".pdf")}
    # The answer/solution twin is the same stem plus "A" or "S".
    twins = {s for s in names if s[-1] in "AS" and s[:-1] in names}
    bases = {s for s in names if s not in twins}
    # A lone "...A" file with no base (e.g. GeoS2017A) holds problems and solutions.
    bases |= {s for s in names if s[-1] == "A" and s[:-1] not in names}
    for stem in sorted(bases):
        if "TB" in stem or stem.startswith(("POW", "CA", "RESULTS")):
            continue
        rnd = next((r for r, prefixes in BMT_LEGACY_PREFIX if stem.startswith(prefixes)), None)
        if not rnd:
            continue
        sol = names.get(stem + "A") or names.get(stem + "S")
        if sol is None and stem[-1] == "A":
            sol = names[stem]
        yield PdfSet("bmt", "BMT", year, None, rnd, names[stem], sol)


# --------------------------------------------------------------------------- SMT

SMT_BASE = "https://www.stanfordmathtournament.org"
SMT_ROUNDS = ["algebra", "discrete", "geometry", "general", "team", "guts"]


def discover_smt(f: Fetcher) -> Iterator[PdfSet]:
    index = f.get_text(f"{SMT_BASE}/past-tests/problems")
    years = sorted({int(m) for m in re.findall(r"/past-tests/SMT/(\d{4})", index)})
    for y in years:
        page = f"{SMT_BASE}/past-tests/SMT/{y}"
        html = f.get_text(page, missing=NOT_FOUND) or ""
        hrefs = {urljoin(page, a["href"]) for a in BeautifulSoup(html, "html.parser").find_all("a", href=True)}
        for r in SMT_ROUNDS:
            p = next((h for h in hrefs if re.search(rf"/{r}-problems\.pdf$", h)), None)
            if p:
                sol = next((h for h in hrefs if re.search(rf"/{r}-solutions\.pdf$", h)), None)
                yield PdfSet("smt", "SMT", y, None, r, p, sol)


# --------------------------------------------------------------------------- CMIMC

CMIMC_URL = "https://cmimc.com/archive"
CMIMC_ROUNDS = [("algnt", r"alg"), ("combo", r"comb"), ("geo", r"geo"), ("team", r"team")]


def discover_cmimc(f: Fetcher) -> Iterator[PdfSet]:
    html = f.get_text(CMIMC_URL)
    links = [
        (a.get_text(" ", strip=True).lower(), urljoin(CMIMC_URL, a["href"]))
        for a in BeautifulSoup(html, "html.parser").find_all("a", href=True)
    ]
    # Links come in (Problems, Solutions) pairs under /archive/cmimc{year}/...
    by_year: dict[int, list[tuple[str, str]]] = {}
    for text, url in links:
        m = re.search(r"/archive/cmimc(\d{4})/", url)
        if m and url.lower().endswith(".pdf"):
            by_year.setdefault(int(m.group(1)), []).append((text, url))
    for y, ls in sorted(by_year.items()):
        for i, (text, url) in enumerate(ls):
            if text != "problems":
                continue
            fname = url.rsplit("/", 1)[-1].lower()
            rnd = next((name for name, pat in CMIMC_ROUNDS if re.search(pat, fname)), None)
            if not rnd or "tcs" in fname or "intbee" in fname or "mathdash" in fname:
                continue
            sol = ls[i + 1][1] if i + 1 < len(ls) and ls[i + 1][0] == "solutions" else None
            yield PdfSet("cmimc", "CMIMC", y, None, rnd, url, sol)


# --------------------------------------------------------------------------- Math Prize for Girls

MPFG_BASE = "https://mathprize.atfoundation.org/resources/past-tests"


def discover_mpfg(f: Fetcher, years: range = range(2009, 2027)) -> Iterator[PdfSet]:
    for y in years:
        page = f"https://mathprize.atfoundation.org/experience/past-events/{y}"
        html = f.get_text(page, missing=NOT_FOUND)
        hrefs = []
        if html:
            hrefs = [urljoin(page, a["href"]) for a in BeautifulSoup(html, "html.parser").find_all("a", href=True)]

        def pick(word: str) -> str | None:
            cands = [h for h in hrefs if h.lower().endswith(".pdf") and word in h.lower() and "olympiad" not in h.lower()]
            if cands:
                return cands[0]
            guess = f"{MPFG_BASE}/{y}/mathprize{y}{word}.pdf"
            return guess if f.get(guess, missing=NOT_FOUND) is not None else None

        p = pick("problems")
        if p:
            yield PdfSet("mpfg", "Math Prize for Girls", y, None, "main", p, pick("solutions"), pick("answers"))


DISCOVERERS: dict[str, Callable[[Fetcher], Iterator[PdfSet]]] = {
    "mpfg": discover_mpfg,
    "hmmt": discover_hmmt,
    "cmimc": discover_cmimc,
    "pumac": discover_pumac,
    "bmt": discover_bmt,
    "smt": discover_smt,
}


def write_manifest(source: str, sets: list[PdfSet]) -> Path:
    MANIFEST_DIR.mkdir(exist_ok=True)
    p = MANIFEST_DIR / f"{source}.json"
    p.write_text(json.dumps([asdict(s) for s in sets], indent=1) + "\n")
    return p


def read_manifest(source: str) -> list[PdfSet]:
    p = MANIFEST_DIR / f"{source}.json"
    return [PdfSet(**d) for d in json.loads(p.read_text())] if p.exists() else []
