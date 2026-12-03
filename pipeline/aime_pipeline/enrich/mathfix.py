"""Repair math markup that doesn't render, with a model, and only keep repairs that provably help.

The loop, for every statement and solution the app's own renderer can't display cleanly:
  1. the model gets the text and the renderer's complaint, and returns the same text with the
     markup fixed (delimiters paired, math wrapped, specials escaped), nothing else changed;
  2. the reply is accepted only if it renders cleanly through the same checker AND its content
     matches the original once markup is ignored (checked here, not trusted to the model);
  3. accepted repairs go to work/enrich/mathfix.jsonl, keyed by problem id and a hash of the
     original text, so `build` applies them and a changed source text simply isn't patched.

Whatever still doesn't render is handled by the build: broken solutions are dropped when the
problem has another, and broken statements are hidden from Shuffle (needs_review).
"""
from __future__ import annotations

import difflib
import hashlib
import json
import re
from pathlib import Path

from ..model import Item

FIX_TASK = "mathfix"
MIN_SAME = 0.97  # content similarity required once markup is stripped


def text_hash(text: str) -> str:
    return hashlib.sha1(text.encode()).hexdigest()[:12]


def parts(it: Item) -> list[tuple[str, str]]:
    """(where, text) as the checker names them."""
    return [("statement", it.statement)] + [(f"solution {i + 1}", s.body) for i, s in enumerate(it.solutions)]


def to_rows(items: list[Item]) -> list[dict]:
    return [{"id": it.id, "statement": it.statement, "choices": it.choices or {},
             "solutions": [{"body": s.body} for s in it.solutions]} for it in items]


def broken_parts(items: list[Item], failures: list[dict]) -> list[tuple[Item, str, str, str]]:
    """(item, where, text, complaint) for every failing statement or solution."""
    by_id = {it.id: it for it in items}
    seen, out = set(), []
    for f in failures:
        it = by_id.get(f["id"])
        if not it or (f["id"], f["where"]) in seen:
            continue
        text = dict(parts(it)).get(f["where"])
        if text is None:  # an answer choice: judged with the statement
            text, f = it.statement, {**f, "where": "statement"}
            if (it.id, "statement") in seen:
                continue
        seen.add((it.id, f["where"]))
        out.append((it, f["where"], text, f.get("kind", "")))
    return out


_MARKUP = re.compile(r"\$|\\[()\[\]]|[\s{}\\]")


def content(text: str) -> str:
    """The text with math delimiters, braces, backslashes and spacing removed."""
    return _MARKUP.sub("", text)


def same_content(before: str, after: str) -> bool:
    a, b = content(before), content(after)
    if not a:
        return False
    return difflib.SequenceMatcher(None, a, b, autojunk=False).ratio() >= MIN_SAME


def messages(text: str, complaint: str) -> list[dict]:
    return [
        {"role": "system", "content":
            "You repair LaTeX markup in math competition text so it displays correctly. The text is "
            "Markdown with math in $...$ (inline) or $$...$$ (display), rendered by KaTeX.\n"
            "Fix ONLY markup: pair every $ delimiter, put any math that sits outside delimiters inside "
            "them, remove math delimiters nested inside math, escape # % _ & inside \\text{}, close "
            "unclosed braces or environments, and replace commands KaTeX lacks with standard ones.\n"
            "Do NOT change, add, remove, or reorder any words, numbers, symbols, or steps. Do not solve "
            "anything or fix the mathematics. Keep [asy] blocks and line breaks as they are.\n"
            'Reply with JSON only: {"text": "<the full repaired text>"}'},
        {"role": "user", "content": f"The renderer reported: {complaint}\n\nText:\n{text}"},
    ]


def load_fixes(work: Path) -> dict[tuple[str, str], str]:
    """(problem id, hash of the original text) -> repaired text, for accepted repairs."""
    p = work / "enrich" / f"{FIX_TASK}.jsonl"
    out: dict[tuple[str, str], str] = {}
    if p.exists():
        for line in p.open(encoding="utf-8"):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if r.get("ok"):
                out[(r["id"], r["h"])] = r["text"]
    return out


def apply_fixes(items: list[Item], work: Path) -> int:
    fixes = load_fixes(work)
    if not fixes:
        return 0
    n = 0
    for it in items:
        if (t := fixes.get((it.id, text_hash(it.statement)))) is not None:
            it.statement, n = t, n + 1
        for s in it.solutions:
            if (t := fixes.get((it.id, text_hash(s.body)))) is not None:
                s.body, n = t, n + 1
    return n


def main(a, work: Path, client=None) -> None:
    from ..build import bundle
    from .ai import Runner

    paths = sorted(work.glob("*.jsonl"))
    items, _ = bundle.merge(paths)
    bundle.apply_corrections(items)
    apply_fixes(items, work)  # only what's still broken after earlier repairs
    failures = bundle.mathcheck(to_rows(items))
    if isinstance(failures, str):
        raise SystemExit(failures)
    todo = broken_parts(items, failures)
    if a.limit:
        todo = todo[:a.limit]
    print(f"{len(todo)} statements/solutions don't render cleanly.", flush=True)
    if a.estimate:
        chars = sum(len(t) for _, _, t, _ in todo)
        tok_in, tok_out = chars / 3.5 + 250 * len(todo), chars / 3.5
        print(f"~${(tok_in * a.price_in + tok_out * a.price_out) / 1e6:.2f} "
              f"at ${a.price_in}/M in, ${a.price_out}/M out")
        return
    if not todo:
        return

    r = Runner(a, work, client)
    replies: list[tuple[Item, str, str, str, str]] = []

    def one(job) -> str:
        it, where, text, complaint = job
        data, m = r.ask(messages(text, complaint))
        new = str(data.get("text") or "")
        with r.lock:
            replies.append((it, where, text, new, m))
        return f"{it.id} {where}: repair proposed"

    try:
        r.run("Math repair", todo, one)
    finally:
        _judge(replies, r)


def _judge(replies, r) -> None:
    """Keep a reply only if its content is unchanged and it now renders cleanly."""
    from ..build import bundle

    if not replies:
        return
    same = [x for x in replies if x[3] and same_content(x[2], x[3])]
    rows = [{"id": str(k), "statement": new, "choices": {}, "solutions": []}
            for k, (_, _, _, new, _) in enumerate(same)]
    failures = bundle.mathcheck(rows)
    still = set() if isinstance(failures, str) else {int(f["id"]) for f in failures}
    good = {id(x) for k, x in enumerate(same) if k not in still}
    out = []
    for x in replies:
        it, where, text, new, m = x
        reason = "ok" if id(x) in good else ("still broken" if x in same else "changed the content")
        out.append({"id": it.id, "where": where, "h": text_hash(text), "ok": reason == "ok",
                    "text": new if reason == "ok" else None, "why": reason, "model": m})
    r.save(FIX_TASK, out)
    ok = sum(1 for o in out if o["ok"])
    print(f"Accepted {ok} of {len(out)} repairs "
          f"({sum(1 for o in out if o['why'] == 'still broken')} still broken, "
          f"{sum(1 for o in out if o['why'] == 'changed the content')} changed the text and were refused).",
          flush=True)
