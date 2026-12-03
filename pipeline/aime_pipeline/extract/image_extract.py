"""Tournament PDFs -> problems with any OpenAI-compatible vision model.

The Claude path (pdf_extract.py) sends PDFs natively through the Batch API. This one
renders each PDF page to an image and sends the pages to an OpenAI-style chat
completions endpoint, so it works with:

    gemini      https://generativelanguage.googleapis.com/v1beta/openai   GEMINI_API_KEY (has a free tier)
    openai      https://api.openai.com/v1                                 OPENAI_API_KEY
    openrouter  https://openrouter.ai/api/v1                              OPENROUTER_API_KEY
    local       $LOCAL_BASE_URL (e.g. http://192.168.1.20:11434/v1)       LOCAL_API_KEY (optional)

Usage:
    export GEMINI_API_KEY=...
    uv run aime-pipeline extract-images --provider gemini --list-models
    uv run aime-pipeline extract-images --provider gemini --model <model> --sources mpfg --limit 2
    uv run aime-pipeline extract-images --provider gemini --model <model>            # everything

Each PDF set's result is saved in work/extracted/<key>.json as soon as it arrives, so an
interrupted run picks up where it stopped. work/<source>.jsonl is rewritten at the end
from every saved result.
"""

from __future__ import annotations

import base64
import io
import json
import os
import re
import time
from pathlib import Path

import httpx

from ..fetch import Fetcher
from ..model import write_jsonl
from ..sources.tournaments import DISCOVERERS, PdfSet, read_manifest
from ..pdfium_lock import PDFIUM
from .pdf_extract import SCHEMA, SYSTEM, WORK, _load, to_items

PROVIDERS = {
    "gemini": ("https://generativelanguage.googleapis.com/v1beta/openai", "GEMINI_API_KEY"),
    "openai": ("https://api.openai.com/v1", "OPENAI_API_KEY"),
    "openrouter": ("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
    "local": (None, "LOCAL_API_KEY"),
}
MAX_PAGES = 30  # per request; solutions pages beyond this are dropped (problems pages always go)
RENDER_SCALE = 1.6  # ~1300 px wide for a letter page: enough for subscripts, small enough to send


def endpoint(provider: str) -> tuple[str, str | None]:
    base, key_env = PROVIDERS[provider]
    if provider == "local":
        base = os.environ.get("LOCAL_BASE_URL")
        if not base:
            raise SystemExit("Set LOCAL_BASE_URL, e.g. http://192.168.1.20:11434/v1")
    key = os.environ.get(key_env)
    if provider != "local" and not key:
        raise SystemExit(f"Set {key_env} first (export {key_env}=...)")
    return base.rstrip("/"), key


def render_pages(pdf: bytes, scale: float = RENDER_SCALE) -> list[str]:
    """Each page as a base64 PNG."""
    with PDFIUM:
        import pypdfium2 as pdfium

        out = []
        doc = pdfium.PdfDocument(pdf)
        try:
            for i in range(len(doc)):
                page = doc[i]
                bitmap = page.render(scale=scale)
                img = bitmap.to_pil().convert("RGB")  # a copy, independent of pdfium's buffer
                bitmap.close()
                page.close()
                buf = io.BytesIO()
                img.save(buf, format="PNG", optimize=True)
                out.append(base64.b64encode(buf.getvalue()).decode())
        finally:
            doc.close()  # free pdfium memory while still holding the lock
        return out


def build_messages(s: PdfSet, problem_pages: list[str], solution_pages: list[str]) -> list[dict]:
    room = max(MAX_PAGES - len(problem_pages), 0)
    content: list[dict] = [{
        "type": "text",
        "text": f"{s.contest} {s.year}{' ' + s.season if s.season else ''}, round: {s.round}. "
                f"Pages 1-{len(problem_pages)} below are the problems PDF"
                + (f"; the next {min(len(solution_pages), room)} are the solutions PDF." if solution_pages else ".")
                + " figure_page counts pages of the problems PDF only. Extract every problem.",
    }]
    for k, png in enumerate(problem_pages, 1):
        content += [{"type": "text", "text": f"Problems PDF, page {k}"},
                    {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{png}"}}]
    for k, png in enumerate(solution_pages[:room], 1):
        content += [{"type": "text", "text": f"Solutions PDF, page {k}"},
                    {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{png}"}}]
    schema = json.dumps(SCHEMA)
    return [
        {"role": "system", "content": SYSTEM + "\n\nReply with one JSON object only, matching this JSON Schema:\n" + schema},
        {"role": "user", "content": content},
    ]


# LaTeX commands whose first letter is also a JSON escape (\b \f \n \r \t \u). Written with a
# single backslash they parse as control characters (\frac -> form feed + "rac"), so they're
# repaired before parsing. Plain JSON escapes such as "\n" before ordinary text are left alone.
LATEX_COMMANDS = set("""
frac dfrac tfrac binom dbinom tbinom beta bar boxed big Big bigg bmod bot bullet backslash because bf
theta tau times text textbf textit textrm tan tanh to top triangle tilde therefore tfrac
neq ne nu nabla not ni neg nmid newline nless ngtr nleq ngeq
right rho rightarrow Rightarrow rangle rfloor rceil rm Re
underline unit uparrow upsilon cup cap
""".split())
_ESCAPE = re.compile(r'\\(.)([A-Za-z]*)', re.S)


def repair_latex_escapes(t: str) -> str:
    def fix(m: re.Match) -> str:
        c, rest = m.group(1), m.group(2)
        if c in '"\\/':
            return m.group(0)  # \" \\ \/ are real escapes
        if c in "bfnrt" and (c + rest) not in LATEX_COMMANDS and not any((c + rest).startswith(w) for w in LATEX_COMMANDS if len(w) > 2):
            return m.group(0)  # a real \n, \t... before ordinary text
        if c == "u" and re.fullmatch(r"[0-9a-fA-F]{4}.*", m.string[m.start(1) + 1:m.start(1) + 5] + "x") and (c + rest) not in LATEX_COMMANDS:
            return m.group(0)  # \uXXXX
        return "\\\\" + c + rest  # escape the backslash so LaTeX survives
    return _ESCAPE.sub(fix, t)


def parse_json(text: str) -> dict:
    """The model's JSON, tolerating ```json fences and text around the object."""
    t = text.strip()
    m = re.search(r"```(?:json)?\s*(.*?)```", t, re.S)
    if m:
        t = m.group(1)
    if not t.lstrip().startswith("{"):
        start, end = t.find("{"), t.rfind("}")
        if start < 0 or end <= start:
            raise ValueError("no JSON object in the reply")
        t = t[start:end + 1]
    data = json.loads(repair_latex_escapes(t))
    problems = []
    for p in data.get("problems", []):
        if not isinstance(p, dict) or "number" not in p or "statement" not in p:
            continue
        problems.append({
            "number": int(p["number"]),
            "statement": str(p["statement"]),
            "answer": str(p.get("answer") or ""),
            "solution": str(p.get("solution") or ""),
            "is_proof": bool(p.get("is_proof", False)),
            "depends_on_previous": bool(p.get("depends_on_previous", False)),
            "has_figure": bool(p.get("has_figure", False)),
            "figure_page": p.get("figure_page"),
            "figure_bbox": p.get("figure_bbox"),
            "guts_set": p.get("guts_set"),
        })
    return {"problems": problems, "notes": str(data.get("notes") or "")}


def call(client: httpx.Client, base: str, key: str | None, model: str, messages: list[dict], provider: str,
         tries: int = 4) -> str:
    headers = {"content-type": "application/json"}
    if key:
        headers["authorization"] = f"Bearer {key}"
    if provider == "openrouter":
        headers["X-Title"] = "AIME Shuffler pipeline"
    body = {"model": model, "messages": messages, "response_format": {"type": "json_object"}}
    # OpenAI's newer models only accept max_completion_tokens; most other servers still use max_tokens.
    limit_key = "max_completion_tokens" if provider == "openai" else "max_tokens"
    body[limit_key] = 32000
    last = None
    for attempt in range(tries):
        r = client.post(f"{base}/chat/completions", json=body, headers=headers)
        if r.status_code == 429 or r.status_code >= 500:  # rate limit or server busy: back off and retry
            last = r
            wait = float(r.headers.get("retry-after") or 0) or min(30, 5 * 2**attempt)
            if attempt == tries - 1:
                break
            print(f"    {r.status_code} ({reason(r)}), retrying in {wait:.0f}s", flush=True)
            time.sleep(wait)
            continue
        if r.status_code == 400 and ("max_tokens" in r.text or "max_completion_tokens" in r.text):
            other = "max_tokens" if limit_key == "max_completion_tokens" else "max_completion_tokens"
            if other not in body:  # the server wants the other name: swap once and retry
                body[other] = body.pop(limit_key)
                limit_key = other
                continue
        if r.status_code == 400 and "response_format" in r.text and "response_format" in body:
            body.pop("response_format")  # some servers don't support JSON mode; the prompt still asks for JSON
            continue
        if r.status_code != 200:
            raise RuntimeError(f"{provider} answered {r.status_code}: {r.text[:300]}")
        msg = r.json()["choices"][0]["message"]
        return msg.get("content") or ""
    raise ProviderBusy(last.status_code if last is not None else 0, reason(last) if last is not None else "")


class ProviderBusy(RuntimeError):
    def __init__(self, status: int, why: str):
        super().__init__(f"{status}: {why}")
        self.status, self.why = status, why


def reason(r: httpx.Response) -> str:
    """The provider's own error message (Gemini: "The model is overloaded...")."""
    try:
        j = r.json()
        j = j[0] if isinstance(j, list) and j else j
        return str((j.get("error") or {}).get("message") or j)[:200]
    except Exception:
        return r.text[:200]


def list_models(provider: str) -> None:
    base, key = endpoint(provider)
    r = httpx.get(f"{base}/models", headers={"authorization": f"Bearer {key}"} if key else {}, timeout=30)
    r.raise_for_status()
    rows = r.json().get("data") or r.json().get("models") or []
    for m in sorted({(x.get("id") or x.get("name") or "").removeprefix("models/") for x in rows}):
        print(m)


def damaged(saved: dict) -> bool:
    """True when a result saved by an older parser turned LaTeX into control characters
    (\\frac -> form feed, \\binom -> backspace, \\times/\\theta/\\text -> tab)."""
    for p in saved.get("problems", []):
        for field in ("statement", "answer", "solution"):
            v = str(p.get(field) or "")
            if "\x0c" in v or "\x08" in v or re.search(r"\t(?:imes|heta|au|ext|o\b|an|riangle|frac)", v):
                return True
    return False


# Rough per-page token counts for a page image at RENDER_SCALE (about 1300x1700 px): Gemini bills
# large images as 768x768 tiles of 258 tokens, so about 6 tiles; output is the transcription
# plus any model reasoning.
TOKENS_IN_PER_PAGE = 1600
TOKENS_OUT_PER_PAGE = 900


def estimate(a, sets: list[PdfSet], f: Fetcher) -> None:
    import pypdfium2 as pdfium

    pages = todo = 0
    for s in sets:
        if (WORK / "extracted" / f"{s.key}.json").exists():
            continue
        todo += 1
        for url in {s.problems_url, s.solutions_url} - {None}:
            b = _load(f, url)
            if b:
                pages += min(len(pdfium.PdfDocument(b)), MAX_PAGES)
    tin, tout = pages * TOKENS_IN_PER_PAGE, pages * TOKENS_OUT_PER_PAGE
    cost = tin / 1e6 * a.price_in + tout / 1e6 * a.price_out
    print(f"{todo} rounds left, {pages} pages")
    print(f"about {tin / 1e6:.1f}M input + {tout / 1e6:.1f}M output tokens")
    print(f"at ${a.price_in}/M in and ${a.price_out}/M out: about ${cost:.2f} ({cost * 100:.0f} cents)")
    print("Check your model's real prices and pass them with --price-in/--price-out.")


def run(a, client: httpx.Client | None = None, fetcher: Fetcher | None = None) -> None:
    if a.list_models:
        list_models(a.provider)
        return
    offline_only = getattr(a, "estimate", False) or getattr(a, "collect_only", False)  # no model calls
    if not a.model and not offline_only:
        raise SystemExit("Pick a model with --model (see --list-models).")
    base, key = endpoint(a.provider) if not offline_only else ("", None)
    # "--model a,b,c": when one model is overloaded, the next one takes the round.
    models = [m.strip() for m in (a.model or "").split(",") if m.strip()]
    names = a.sources.split(",") if a.sources else [*DISCOVERERS, "arml"]
    sets = [s for n in names for s in read_manifest(n)]
    if a.limit:
        sets = sets[: a.limit]
    f = fetcher or Fetcher(min_interval=0.5)
    if getattr(a, "estimate", False):
        estimate(a, sets, f)
        return
    client = client or httpx.Client(timeout=600)
    out_dir = WORK / "extracted"
    out_dir.mkdir(parents=True, exist_ok=True)

    import threading
    from concurrent.futures import ThreadPoolExecutor, as_completed

    stop = threading.Event()
    lock = threading.Lock()
    counts = {"done": 0, "failed": 0, "busy": 0, "offline": 0}

    def todo(s: PdfSet) -> bool:
        path = out_dir / f"{s.key}.json"
        if not path.exists():
            return True
        if path.with_suffix(".raw.txt").exists() or not damaged(json.loads(path.read_text())):
            return False  # already extracted on an earlier run
        print(f"{s.key}: saved result has broken LaTeX from an older version, redoing", flush=True)
        return True

    def one(i: int, s: PdfSet) -> str:
        """Extract one round. Returns done / skipped / failed / busy / offline."""
        if stop.is_set():
            return "skipped"
        tag = f"[{i}/{len(sets)}] {s.key}"
        try:
            probs = _load(f, s.problems_url)
            sols = _load(f, s.solutions_url) if s.solutions_url and s.solutions_url != s.problems_url else None
        except httpx.TransportError as e:  # no internet / DNS hiccup: retried on the next run
            print(f"{tag}: couldn't download the PDF ({e})", flush=True)
            return "offline"
        if not probs:
            print(f"{tag}: problems PDF missing, skipped", flush=True)
            return "skipped"
        try:
            messages = build_messages(s, render_pages(probs), render_pages(sols) if sols else [])
            text, used, last_busy = None, None, None
            for m in models:
                try:
                    # Busy models in a list are skipped right away; only the last one is retried.
                    tries = 4 if m == models[-1] else 1
                    text, used = call(client, base, key, m, messages, a.provider, tries=tries), m
                    break
                except ProviderBusy as e:
                    if m != models[-1]:
                        print(f"    {s.key}: {m} is busy, switching to {models[models.index(m) + 1]}", flush=True)
                    last_busy = e
            if text is None:
                raise last_busy
            data = parse_json(text)
        except httpx.TransportError as e:
            print(f"{tag}: couldn't reach {a.provider} ({e})", flush=True)
            return "offline"
        except ProviderBusy as e:
            print(f"{tag}: FAILED, {a.provider} busy ({e})", flush=True)
            return "busy"
        except Exception as e:  # retried on the next run
            print(f"{tag}: FAILED {e}", flush=True)
            return "failed"
        data["_provider"] = f"{a.provider}:{used}"
        path = out_dir / f"{s.key}.json"
        # Keep the reply verbatim so parser fixes can be re-applied without calling the model again.
        path.with_suffix(".raw.txt").write_text(json.dumps({"provider": data["_provider"], "text": text}))
        path.write_text(json.dumps(data, ensure_ascii=False, indent=1))
        print(f"{tag}: {len(data['problems'])} problems", flush=True)
        time.sleep(a.delay)
        return "done"

    pending = [] if getattr(a, "collect_only", False) else [(i, s) for i, s in enumerate(sets, 1) if todo(s)]
    workers = max(1, getattr(a, "workers", 1) or 1)
    if pending:
        print(f"{len(pending)} rounds to extract with {workers} at a time. Ctrl-C stops and keeps what's finished.", flush=True)
    def job(i: int, s: PdfSet) -> None:
        if stop.is_set():
            return
        r = one(i, s)
        with lock:  # tally here, so the next round in line already sees a stop
            if r == "done":
                counts["done"] += 1
                counts["busy"] = counts["offline"] = 0
            elif r == "failed":
                counts["failed"] += 1
            elif r in ("busy", "offline"):
                counts["failed"] += 1
                counts[r] += 1
            if (counts["busy"] >= 3 or counts["offline"] >= 3) and not stop.is_set():
                why = "the model kept answering 'busy'" if counts["busy"] >= 3 else "the connection kept failing (check the internet)"
                print(f"\nStopping: {why}. Run the same command again later; finished rounds are kept.", flush=True)
                stop.set()

    pool = ThreadPoolExecutor(max_workers=workers)
    try:
        for fut in as_completed([pool.submit(job, i, s) for i, s in pending]):
            fut.result()
    except KeyboardInterrupt:
        print("\nStopping: letting the rounds in progress finish, then saving everything...", flush=True)
        stop.set()
    finally:
        pool.shutdown(wait=True, cancel_futures=True)
    done, failed = counts["done"], counts["failed"]

    # Rebuild work/<source>.jsonl from every saved result (this run's and earlier ones).
    per_source: dict[str, list] = {}
    all_sets = [s for n in [*DISCOVERERS, "arml"] for s in read_manifest(n)]
    for s in all_sets:
        path = out_dir / f"{s.key}.json"
        if path.exists():
            data = json.loads(path.read_text())
            raw = path.with_suffix(".raw.txt")
            if raw.exists():  # re-parse with the current parser
                r = json.loads(raw.read_text())
                data = {**parse_json(r["text"]), "_provider": r["provider"]}
            items = to_items(s, data, _load(f, s.problems_url))
            for it in items:
                if "_provider" in data:
                    it.attribution = (it.attribution or "") + f" Transcribed by {data['_provider']}."
            per_source.setdefault(s.source, []).extend(items)
    for src, items in per_source.items():
        n = write_jsonl(WORK / f"{src}.jsonl", items)
        print(f"{src}: {n} problems -> work/{src}.jsonl")
    print(f"done: {done} new sets, {failed} failed (rerun to retry them)")
