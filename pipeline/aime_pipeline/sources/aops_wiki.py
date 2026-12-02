"""AoPS Wiki: AIME, AMC 12 #21-25 and AHSME #26-30, with every written solution.

Pulls raw wikitext through MediaWiki's `action=raw`, one page per problem, plus
the contest's Answer Key page. Rate limited to 1 request/second and cached.

AoPS's Cloudflare blocks datacenter IPs (error 1007), so run this stage from a
normal home connection, e.g. on your Mac:

    uv run aime-pipeline aops --out work/aops.jsonl

robots.txt for artofproblemsolving.com allows `/` with
`Content-Signal: search=yes, ai-train=no, use=reference`. This tool builds a
private study bank and does not train models on the content.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Callable, Iterator
from urllib.parse import quote

from ..fetch import NOT_FOUND, Fetcher
from ..model import Item, Solution, classify_answer, extract_asy

BASE = "https://artofproblemsolving.com/wiki/index.php"


@dataclass(frozen=True)
class Contest:
    contest: str  # AIME | AMC 12 | AHSME
    year: int
    season: str | None  # I / II / A / B / Fall A / Fall B / None
    numbers: range

    @property
    def page_prefix(self) -> str:
        y = self.year
        if self.contest == "AIME":
            return f"{y} AIME {self.season} Problems" if self.season else f"{y} AIME Problems"
        if self.contest == "AHSME":
            return f"{y} AHSME Problems"
        # AMC 12
        if self.season is None:
            return f"{y} AMC 12 Problems"
        if self.season.startswith("Fall"):
            return f"{y} Fall AMC 12{self.season[-1]} Problems"
        return f"{y} AMC 12{self.season} Problems"

    @property
    def answer_key_page(self) -> str:
        return self.page_prefix.replace(" Problems", " Answer Key")

    def item_id(self, n: int) -> str:
        if self.contest == "AIME":
            return f"aime-{self.year}-{self.season}-{n:02d}" if self.season else f"aime-{self.year}-{n:02d}"
        if self.contest == "AHSME":
            return f"ahsme-{self.year}-{n:02d}"
        s = (self.season or "").replace("Fall ", "F")
        return f"amc12-{self.year}-{s}-{n:02d}" if s else f"amc12-{self.year}-{n:02d}"


def contests(last_year: int = 2026) -> list[Contest]:
    out: list[Contest] = []
    for y in range(1983, last_year + 1):
        if y < 2000:
            out.append(Contest("AIME", y, None, range(1, 16)))
        else:
            out += [Contest("AIME", y, s, range(1, 16)) for s in ("I", "II")]
    for y in range(1974, 2000):
        out.append(Contest("AHSME", y, None, range(26, 31)))
    for y in range(2000, last_year + 1):
        if y < 2002:
            out.append(Contest("AMC 12", y, None, range(21, 26)))
        else:
            out += [Contest("AMC 12", y, s, range(21, 26)) for s in ("A", "B")]
        if y == 2021:
            out += [Contest("AMC 12", y, s, range(21, 26)) for s in ("Fall A", "Fall B")]
    return out


def page_url(title: str) -> str:
    return f"{BASE}?title={quote(title.replace(' ', '_'), safe='/()')}&action=raw"


def human_url(title: str) -> str:
    return f"https://artofproblemsolving.com/wiki/index.php/{quote(title.replace(' ', '_'), safe='/()')}"


# --------------------------------------------------------------------------- parsing

REDIRECT_RE = re.compile(r"^\s*#REDIRECT\s*\[\[([^\]]+)\]\]", re.I)
HEADING_RE = re.compile(r"^(={2,4})\s*(.*?)\s*\1\s*$", re.M)
DROP_SECTION_RE = re.compile(r"video|see also|related|external links|^vid", re.I)
AUTHOR_LINE_RE = re.compile(r"^\s*(?:-|—|–)?\s*~\s*(\S.*)$")


def parse_redirect(wikitext: str) -> str | None:
    m = REDIRECT_RE.match(wikitext)
    return m.group(1).strip() if m else None


def split_sections(wikitext: str) -> list[tuple[str, str]]:
    """[(heading, body)], the text before the first heading gets heading ''."""
    out: list[tuple[str, str]] = []
    pos, heading = 0, ""
    for m in HEADING_RE.finditer(wikitext):
        out.append((heading, wikitext[pos : m.start()]))
        heading, pos = m.group(2), m.end()
    out.append((heading, wikitext[pos:]))
    return [(h, b.strip()) for h, b in out if b.strip() or h]


def wiki_to_markdown(s: str) -> str:
    """Convert the AoPS wikitext subset to Markdown + KaTeX-style math."""
    s = re.sub(r"<!--.*?-->", "", s, flags=re.S)
    s = re.sub(r"\{\{[^{}]*\}\}", "", s)  # templates: {{AIME box ...}}, {{MAA Notice}}
    s = re.sub(r"\[\[(?:File|Image):[^\]]*\]\]", "", s, flags=re.I)
    s = re.sub(r"\[\[Category:[^\]]*\]\]", "", s, flags=re.I)
    s = re.sub(r"\[\[[^\]|]*\|([^\]]*)\]\]", r"\1", s)  # [[Page|text]]
    s = re.sub(r"\[\[([^\]]*)\]\]", r"\1", s)  # [[Page]]
    s = re.sub(r"\[(https?://\S+)\s+([^\]]+)\]", r"[\2](\1)", s)  # [url text]
    s = re.sub(r"<math>(.*?)</math>", r"$\1$", s, flags=re.S)
    s = re.sub(r"<cmath>(.*?)</cmath>", r"\n$$\1$$\n", s, flags=re.S)
    s = re.sub(r"</?center>", "", s)
    s = re.sub(r"<br\s*/?>", "\n", s)
    s = re.sub(r"'''(.*?)'''", r"**\1**", s)
    s = re.sub(r"''(.*?)''", r"*\1*", s)
    s = re.sub(r"\n{3,}", "\n\n", s)
    return s.strip()


def split_author(body: str) -> tuple[str, str | None]:
    """AoPS solutions end with a signature line like '~username'."""
    lines = body.rstrip().splitlines()
    authors = []
    while lines:
        m = AUTHOR_LINE_RE.match(lines[-1])
        if not m:
            break
        authors.insert(0, m.group(1).strip())
        lines.pop()
    return "\n".join(lines).rstrip(), (", ".join(authors) or None)


@dataclass
class ParsedPage:
    statement: str
    solutions: list[Solution]


def parse_problem_page(wikitext: str, url: str | None = None) -> ParsedPage:
    sections = split_sections(wikitext)
    statement = ""
    solutions: list[Solution] = []
    for heading, body in sections:
        h = heading.lower()
        if not h and not statement and body:
            statement = body  # some old pages have no "== Problem ==" heading
        elif h.startswith("problem"):
            statement = body
        elif "solution" in h and not DROP_SECTION_RE.search(h):
            text, author = split_author(wiki_to_markdown(body))
            if text and not re.fullmatch(r"https?://\S+", text):
                solutions.append(Solution(body=text, author=author, source_url=url))
        elif h and not DROP_SECTION_RE.search(h) and solutions and h.startswith(("note", "remark")):
            solutions[-1].body += f"\n\n**{heading}.** " + wiki_to_markdown(body)
    return ParsedPage(statement=wiki_to_markdown(statement), solutions=solutions)


CHOICE_RE = re.compile(
    r"\\(?:textbf|mathrm|text)\s*\{\s*\(([A-E])\)\s*\}\s*(.*?)(?=\\(?:textbf|mathrm|text)\s*\{\s*\([A-E]\)|\$\s*$|\Z)",
    re.S,
)


def parse_choices(statement: str) -> dict[str, str]:
    """Pull '$\\textbf{(A) } 5 \\qquad \\textbf{(B) } 6 ...$' into {'A': '5', ...}."""
    # Normalize every label to "\textbf{(A)}" followed by the value. Some pages put the
    # value inside the label's braces: "\text{(E) more than }4", "\mathrm{(A) \ 0 }".
    s = re.sub(
        r"\\(textbf|mathrm|text)\s*\{\s*\(([A-E])\)((?:[^{}]|\{[^{}]*\})*)\}",
        lambda m: f"\\{m.group(1)}{{({m.group(2)})}} {m.group(3)} ",
        statement,
    )
    out: dict[str, str] = {}
    for letter, val in CHOICE_RE.findall(s):
        v = re.sub(r"\\(?:text|mathrm|textbf)\s*\{([^{}]*)\}", r"\1", val)
        v = re.sub(r"\\q?quad|\\ |~|\$", " ", v)
        v = re.sub(r"\s+", " ", v).strip()
        if v and letter not in out:
            out[letter] = v
    return out if len(out) == 5 else {}


ANSWER_LINE_RE = re.compile(r"^#\s*(\S+)", re.M)


def parse_answer_key(wikitext: str) -> list[str]:
    """Answer Key pages are a numbered list: '# 080' or '# B'."""
    return [a.strip().strip(".") for a in ANSWER_LINE_RE.findall(wiki_to_markdown(wikitext))]


# --------------------------------------------------------------------------- crawl


def fetch_page(f: Fetcher, title: str, max_redirects: int = 3) -> tuple[str, str] | None:
    for _ in range(max_redirects + 1):
        text = f.get_text(page_url(title), missing=NOT_FOUND)
        if text is None:
            return None
        target = parse_redirect(text)
        if not target:
            return title, text
        title = target
    return None


class AoPSEmpty(RuntimeError):
    """Pages that must exist came back as "not found"."""


def crawl(
    f: Fetcher,
    only: set[str] | None = None,
    last_year: int = 2026,
    log: Callable[[str], None] = lambda m: print(m, flush=True),
    max_empty_contests: int = 3,
) -> Iterator[Item]:
    """Yields one Item per problem page and logs one line per contest.

    Stops with AoPSEmpty after `max_empty_contests` contests in a row with no pages:
    real AoPS pages for these contests exist, so a run of empties means the site
    isn't serving the wiki to this client, and walking ~1,600 pages would only waste time.
    """
    empty_run = 0
    for c in contests(last_year):
        if only and c.contest not in only:
            continue
        key: list[str] = []
        got = fetch_page(f, c.answer_key_page)
        if got:
            key = parse_answer_key(got[1])
        found = 0
        for n in c.numbers:
            got = fetch_page(f, f"{c.page_prefix}/Problem {n}")
            if not got:
                continue
            title, text = got
            url = human_url(title)
            page = parse_problem_page(text, url)
            if not page.statement:
                continue
            found += 1
            ans = key[n - 1] if len(key) >= n else None
            flags = [] if ans else ["needs_review", "no_answer"]
            yield Item(
                id=c.item_id(n),
                source="aops",
                contest=c.contest,
                year=c.year,
                season=c.season,
                number=n,
                statement=page.statement,
                answer=ans,
                answer_format=classify_answer(ans) if c.contest == "AIME" else "choice",
                choices={} if c.contest == "AIME" else parse_choices(page.statement),
                solutions=page.solutions,
                asy=extract_asy(page.statement),
                source_url=url,
                attribution="Problem © MAA. Solutions by AoPS Wiki contributors.",
                flags=flags,
            )
        key_note = "answer key ok" if key else "NO answer key"
        log(f"{c.page_prefix.replace(' Problems', '')}: {found}/{len(c.numbers)} problems, {key_note}")
        empty_run = empty_run + 1 if found == 0 else 0
        if empty_run >= max_empty_contests:
            raise AoPSEmpty(
                f"{max_empty_contests} contests in a row returned no AoPS pages (last: {c.page_prefix}). "
                "AoPS isn't serving the wiki to this script. Check a page in a browser and with curl."
            )
