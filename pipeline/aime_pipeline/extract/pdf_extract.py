"""Turn tournament PDFs into Items with Claude (native PDF input, structured output).

Flow:
    aime-pipeline extract --dry-run            # token count + cost estimate, no spend
    aime-pipeline extract --submit             # one Message Batch for all manifests
    aime-pipeline extract --collect <batch_id> # results -> work/<source>.jsonl + figures

Needs ANTHROPIC_API_KEY (or an `ant auth login` profile).
"""

from __future__ import annotations

import base64
import json
import re
from pathlib import Path

from ..pdfium_lock import PDFIUM
from ..fetch import Fetcher, not_found_for
from ..model import Item, Solution, classify_answer, extract_asy, write_jsonl
from ..sources.tournaments import DISCOVERERS, PdfSet, read_manifest

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "work"
ASSETS = WORK / "assets"
MAX_PDF_BYTES = 30 * 1024 * 1024

# Batch pricing is half the list price. $/1M tokens (input, output).
PRICES = {
    "claude-opus-5-5": (4.00, 20.00),
    "claude-sonnet-5-5": (2.00, 10.00),
    "claude-haiku-5-5": (0.10, 0.50),
}

SYSTEM = """You transcribe math competition papers into structured data for a private study app.

You get the problems PDF and, when available, the solutions PDF (and sometimes an answer key) for one round of one tournament.
Return every problem in the round, in order.

Rules:
- Copy problem statements faithfully. Do not fix, simplify or reword them.
- Math goes in LaTeX: inline $...$, display $$...$$. Everything else is Markdown.
- `answer` is the official final answer exactly as the solutions or answer key state it, in LaTeX without dollar signs (e.g. 42, \\frac{3}{7}, 2\\sqrt{5}). Use an empty string if no official answer is given.
- `solution` is the official solution text, transcribed faithfully. Empty string if none.
- Number problems as the paper does. For Guts rounds, number problems 1..N across the whole round and put the set number in `guts_set`.
- `is_proof`: true when the problem asks for a proof or justification instead of a single answer.
- `depends_on_previous`: true when the problem uses another problem's answer (relay rounds, "let T = TNYWR", "the answer to problem 7", etc.).
- `has_figure`: true when the problem includes a diagram. Then give `figure_page` (1-based page in the problems PDF) and `figure_bbox` = [x0, y0, x1, y1] in fractions of the page width and height, origin top-left, tightly around the diagram only.
- Put any transcription doubts in `notes` (problem numbers + what is unclear)."""

SCHEMA = {
    "type": "object",
    "properties": {
        "problems": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "number": {"type": "integer"},
                    "statement": {"type": "string"},
                    "answer": {"type": "string"},
                    "solution": {"type": "string"},
                    "is_proof": {"type": "boolean"},
                    "depends_on_previous": {"type": "boolean"},
                    "has_figure": {"type": "boolean"},
                    "figure_page": {"type": ["integer", "null"]},
                    "figure_bbox": {"type": ["array", "null"], "items": {"type": "number"}},
                    "guts_set": {"type": ["integer", "null"]},
                },
                "required": [
                    "number", "statement", "answer", "solution", "is_proof",
                    "depends_on_previous", "has_figure", "figure_page", "figure_bbox", "guts_set",
                ],
                "additionalProperties": False,
            },
        },
        "notes": {"type": "string"},
    },
    "required": ["problems", "notes"],
    "additionalProperties": False,
}


def _pdf_block(data: bytes, title: str) -> dict:
    return {
        "type": "document",
        "source": {"type": "base64", "media_type": "application/pdf", "data": base64.b64encode(data).decode()},
        "title": title,
    }


def _load(f: Fetcher, url: str | None) -> bytes | None:
    if not url:
        return None
    if not url.startswith("http"):
        return (ROOT / url).read_bytes()  # local PDF (ARML)
    return f.get(url, missing=not_found_for(url))


def build_params(f: Fetcher, s: PdfSet, model: str) -> dict | None:
    probs = _load(f, s.problems_url)
    if not probs or len(probs) > MAX_PDF_BYTES:
        return None
    content: list[dict] = [_pdf_block(probs, "Problems")]
    seen = {s.problems_url}
    for url, title in ((s.solutions_url, "Solutions"), (s.answers_url, "Answer key")):
        if url and url not in seen:
            seen.add(url)
            b = _load(f, url)
            if b and len(b) <= MAX_PDF_BYTES:
                content.append(_pdf_block(b, title))
    content.append({
        "type": "text",
        "text": f"{s.contest} {s.year}{' ' + s.season if s.season else ''}, round: {s.round}. Extract every problem.",
    })
    return {
        "model": model,
        "max_tokens": 64000,
        "system": SYSTEM,
        "output_config": {"effort": "medium", "format": {"type": "json_schema", "schema": SCHEMA}},
        "messages": [{"role": "user", "content": content}],
    }


def _sets(sources: str | None, limit: int | None) -> list[PdfSet]:
    names = sources.split(",") if sources else [*DISCOVERERS, "arml"]
    out = [s for n in names for s in read_manifest(n)]
    return out[:limit] if limit else out


def main(a) -> None:
    import anthropic

    client = anthropic.Anthropic()
    f = Fetcher(min_interval=0.5)

    if a.collect:
        collect(client, f, a.collect, _sets(a.sources, None))
        return

    sets = _sets(a.sources, a.limit)
    reqs = []
    for s in sets:
        p = build_params(f, s, a.model)
        if p is None:
            print(f"skip {s.key}: PDF missing or too large")
            continue
        reqs.append((s.key, p))

    if a.dry_run:
        pin, pout = PRICES.get(a.model, (4.0, 20.0))
        total_in = 0
        for key, p in reqs:
            n = client.messages.count_tokens(
                model=p["model"], system=p["system"], messages=p["messages"]
            ).input_tokens
            total_in += n
        # Output is roughly the transcription of the inputs plus thinking; assume 0.6x input.
        est_out = int(total_in * 0.6)
        cost = (total_in * pin + est_out * pout) / 1e6 / 2  # batch = 50%
        print(f"{len(reqs)} requests, {total_in:,} input tokens, ~{est_out:,} output tokens")
        print(f"estimated batch cost with {a.model}: ${cost:,.2f}")
        return

    if a.submit:
        from anthropic.types.message_create_params import MessageCreateParamsNonStreaming
        from anthropic.types.messages.batch_create_params import Request

        batch = client.messages.batches.create(
            requests=[Request(custom_id=k, params=MessageCreateParamsNonStreaming(**p)) for k, p in reqs]
        )
        (WORK / "batches.log").open("a").write(f"{batch.id}\t{a.model}\t{len(reqs)}\n")
        print(f"submitted batch {batch.id} with {len(reqs)} requests")
        print(f"collect later with: uv run aime-pipeline extract --collect {batch.id}")


# --------------------------------------------------------------------------- results


def item_id(s: PdfSet, number: int) -> str:
    parts = [s.source, str(s.year), s.season, s.round, f"{number:02d}"]
    return "-".join(p for p in parts if p)


def crop_figure(pdf: bytes, page: int, bbox: list[float], out: Path) -> bool:
    with PDFIUM:
        import pypdfium2 as pdfium

        try:
            doc = pdfium.PdfDocument(pdf)
            try:
                bitmap = doc[page - 1].render(scale=3)
                img = bitmap.to_pil().copy()
                bitmap.close()
            finally:
                doc.close()  # free pdfium memory while still holding the lock
            w, h = img.size
            x0, y0, x1, y1 = [max(0.0, min(1.0, v)) for v in bbox]
            pad = 0.01
            box = (int((x0 - pad) * w), int((y0 - pad) * h), int((x1 + pad) * w), int((y1 + pad) * h))
            if box[2] - box[0] < 20 or box[3] - box[1] < 20:
                return False
            out.parent.mkdir(parents=True, exist_ok=True)
            img.crop(box).save(out)
            return True
        except Exception:
            return False


def notes_mention(notes: str, number: int) -> bool:
    """True when the model's notes point at this problem ("Problem 7", "#7", "Q7", "problems 3, 7"),
    not just any 7 in the text such as "page 7"."""
    for m in re.finditer(r"(?:problems?|prob\.?|#|q)\s*((?:\d+\s*(?:,|and|&|-|–)\s*)*\d+)", notes, re.I):
        nums = set()
        for part in re.split(r"\s*(?:,|and|&)\s*", m.group(1)):
            if re.fullmatch(r"\d+\s*[-–]\s*\d+", part):
                a, b = map(int, re.split(r"\s*[-–]\s*", part))
                nums.update(range(a, b + 1))
            elif part.strip().isdigit():
                nums.add(int(part))
        if number in nums:
            return True
    return False


def figure_box(problems_pdf: bytes, page: int, bbox, pickers: dict) -> list[float] | None:
    """Where to crop a problem's figure. Diagram regions found in the PDF itself win; the
    model's box only says which region is meant. Pages with no drawing objects (scans)
    fall back to the model's box as given."""
    from .figures import PagePicker, drawing_regions, normalize_hint

    if page not in pickers:
        try:
            pickers[page] = PagePicker(drawing_regions(problems_pdf, page), set())
        except Exception:
            pickers[page] = PagePicker([], set())
    picker = pickers[page]
    hint = normalize_hint(bbox) if bbox else None
    if picker.regions:
        box = picker.pick(hint)
        return list(box) if box else None
    return list(hint) if hint else None


def to_items(s: PdfSet, data: dict, problems_pdf: bytes | None) -> list[Item]:
    items = []
    probs = sorted(data.get("problems", []), key=lambda p: p.get("number") or 0)
    pickers: dict = {}
    for p in probs:
        # Optional fields default sensibly, so results saved by older versions still load.
        p = {"answer": "", "solution": "", "is_proof": False, "depends_on_previous": False, "has_figure": False,
             "figure_page": None, "figure_bbox": None, "guts_set": None, **p}
        p["answer"] = str(p["answer"] or "")
        p["solution"] = str(p["solution"] or "")
        flags = []
        if p["is_proof"]:
            flags.append("proof")
        if p["depends_on_previous"]:
            flags.append("depends_on_previous")
        if not p["answer"]:
            flags.append("no_answer")
        if notes_mention(data.get("notes") or "", p["number"]):
            flags.append("needs_review")
        rnd = s.round if p.get("guts_set") is None else f"{s.round}-{p['guts_set']}"
        it = Item(
            id=item_id(s, p["number"]),
            source=s.source,
            contest=s.contest,
            year=s.year,
            season=s.season,
            round=rnd,
            number=p["number"],
            statement=p["statement"],
            answer=p["answer"] or None,
            answer_format=classify_answer(p["answer"]) if p["answer"] else None,
            solutions=[Solution(body=p["solution"], source_url=s.solutions_url or s.problems_url)] if p["solution"] else [],
            asy=extract_asy(p["statement"]),
            source_url=s.problems_url,
            attribution=f"Problem © {s.contest}. Official solutions from the tournament archive.",
            confidence=0.8 if s.year >= 2006 else 0.6,
            flags=flags,
        )
        if p["has_figure"] and problems_pdf:
            rel = f"assets/{it.id}.png"
            box = figure_box(problems_pdf, int(p["figure_page"]), p["figure_bbox"], pickers) if p["figure_page"] else None
            if box and crop_figure(problems_pdf, int(p["figure_page"]), box, WORK / rel):
                it.figures.append(rel)
            else:
                it.flags.append("figure_missing")
        items.append(it)
    return items


def collect(client, f: Fetcher, batch_id: str, sets: list[PdfSet]) -> None:
    by_key = {s.key: s for s in sets}
    per_source: dict[str, list[Item]] = {}
    raw_dir = WORK / "extracted"
    raw_dir.mkdir(parents=True, exist_ok=True)
    bad = []
    for r in client.messages.batches.results(batch_id):
        s = by_key.get(r.custom_id)
        if s is None:
            continue
        if r.result.type != "succeeded":
            bad.append((r.custom_id, r.result.type))
            continue
        msg = r.result.message
        if msg.stop_reason in ("refusal", "max_tokens"):
            bad.append((r.custom_id, msg.stop_reason))
            continue
        text = next((b.text for b in msg.content if b.type == "text"), "")
        (raw_dir / f"{r.custom_id}.json").write_text(text)
        data = json.loads(text)
        per_source.setdefault(s.source, []).extend(to_items(s, data, _load(f, s.problems_url)))
    for src, items in per_source.items():
        n = write_jsonl(WORK / f"{src}.jsonl", items)
        print(f"{src}: {n} problems -> work/{src}.jsonl")
    for key, why in bad:
        print(f"FAILED {key}: {why} (resubmit with --sources and --limit, or fix by hand)")
