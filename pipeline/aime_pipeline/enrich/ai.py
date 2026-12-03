"""AI enrichment: topic tags, difficulty ratings, and solutions for problems that have none.

    uv run aime-pipeline enrich --provider openai --model <model> --estimate
    uv run aime-pipeline enrich --provider openai --model <model> --tasks topics,difficulty,solutions --workers 6
    uv run aime-pipeline enrich --provider openai --model <model> --tasks check    # how well the ratings work

Results go to work/enrich/<task>.jsonl, one line per problem as soon as it arrives, so a stopped
run continues where it left off. Each line keeps a hash of the problem statement: if a problem
is re-transcribed later, its old result is ignored and the problem is done again.
`aime-pipeline build` reads these files; nothing in work/<source>.jsonl is changed.

Tasks
- topics: one or two of Algebra / Number Theory / Combinatorics / Geometry, 15 problems per request.
- difficulty: each tournament problem is placed against 15 real AIME problems, one from each
  position #1-#15 ("this fits between #7 and #8"). The position maps to the same rating scale
  as real AIME problems. 5 problems per request.
- solutions: AIME and AMC 12 problems with no solution get a worked solution. It is kept only
  if its final answer equals the official answer; up to two tries.
- check: rates real AIME problems (not the anchors) the same way as `difficulty`, prints how
  well the result matches their real positions, and saves the pairs to work/enrich/check.jsonl.
  `build` uses them to correct a steady lean (e.g. the AI rating everything 2 positions too easy).
  Each run checks problems not checked before; --check-size sets how many (default 60).
"""

from __future__ import annotations

import hashlib
import json
import random
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

import httpx

from ..model import Item, read_jsonl

TOPICS = ["Algebra", "Number Theory", "Combinatorics", "Geometry"]
TASKS = ["topics", "difficulty", "solutions"]
TOPIC_BATCH, RATE_BATCH = 15, 5


def statement_hash(it: Item) -> str:
    return hashlib.sha1(it.statement.encode()).hexdigest()[:12]


def load_items(work: Path) -> list[Item]:
    """Every problem in work/*.jsonl; the same id in several files counts once (last file wins)."""
    by_id: dict[str, Item] = {}
    for p in sorted(work.glob("*.jsonl"), key=lambda p: (p.stem != "hf", p.name)):
        for it in read_jsonl(p):
            by_id[it.id] = it
    return list(by_id.values())


def load_results(work: Path, task: str) -> dict[str, dict]:
    """Saved results for one task, by problem id (later lines replace earlier ones)."""
    p = work / "enrich" / f"{task}.jsonl"
    out: dict[str, dict] = {}
    if p.exists():
        for line in p.open(encoding="utf-8"):
            if line.strip():
                try:
                    r = json.loads(line)
                    out[r["id"]] = r
                except (ValueError, KeyError):
                    continue  # a line cut off by a crash
    return out


def current(results: dict[str, dict], it: Item) -> dict | None:
    """The saved result for this problem, if it was made from the same statement."""
    r = results.get(it.id)
    return r if r and r.get("h") == statement_hash(it) else None


# ---------------------------------------------------------------- what needs doing

def is_aops(it: Item) -> bool:
    return it.contest in ("AIME", "AMC 12", "AHSME")


def rateable(it: Item) -> bool:
    """Tournament problems that could be in the bank (proofs and chained guts answers never are)."""
    return not is_aops(it) and bool(it.answer) and not {"proof", "depends_on_previous", "no_answer"} & set(it.flags)


def solvable(it: Item) -> bool:
    return is_aops(it) and not it.solutions and bool(it.answer)


def anchors(items: list[Item]) -> list[Item]:
    """One real AIME problem per position #1-#15: 2005 or later, text only, answer verified.
    Fixed by a seed so every run compares against the same 15."""
    rng = random.Random(15)
    out = []
    for n in range(1, 16):
        pool = sorted((i for i in items if i.contest == "AIME" and i.number == n and i.year >= 2005
                       and i.solutions and not i.asy and not i.figures and "needs_review" not in i.flags
                       and len(i.statement) < 900), key=lambda i: i.id)
        if pool:
            out.append(rng.choice(pool))
    return out


# ---------------------------------------------------------------- prompts

def topics_messages(batch: list[Item]) -> list[dict]:
    listing = "\n\n".join(f"[{it.id}]\n{it.statement}" for it in batch)
    return [
        {"role": "system", "content":
            "You classify competition math problems. For each problem give its main topic, one of: "
            + ", ".join(TOPICS) + ". Add a second topic only if the problem truly needs both "
            "(e.g. a counting problem whose core is divisibility). Probability, counting, games and "
            "combinatorial geometry with no measurement are Combinatorics; sequences, polynomials, "
            "functional equations, inequalities, logs and complex numbers are Algebra; coordinate and "
            "trigonometry problems about figures are Geometry. Reply with JSON only: "
            '{"results": [{"id": "...", "topics": ["Algebra"]}]}'},
        {"role": "user", "content": listing},
    ]


def rate_messages(anchor_items: list[Item], batch: list[Item]) -> list[dict]:
    ladder = "\n\n".join(f"AIME #{a.number} ({a.year}{' ' + a.season if a.season else ''}):\n{a.statement}"
                         for a in anchor_items)
    listing = "\n\n".join(f"[{it.id}] ({it.contest}{', ' + it.round if it.round else ''})\n{it.statement}"
                          for it in batch)
    return [
        {"role": "system", "content":
            "You judge how hard competition math problems are for a strong high-school student. "
            "Below is a ladder of 15 real AIME problems, from #1 (easiest) to #15 (hardest).\n\n"
            + ladder + "\n\n"
            "For each new problem, work out how you would solve it, then say where it fits on the ladder "
            "as a number: 7.5 means between #7 and #8 in difficulty. Use 0 for problems easier than #1 "
            "(routine for a good AMC 10 student) and 16 for problems harder than #15 (olympiad level). "
            "Judge by the ideas and the length of the work needed, not by the topic or how long the "
            "statement is. Ignore the answer format. Reply with JSON only: "
            '{"results": [{"id": "...", "position": 7.5, "why": "one short sentence"}]}'},
        {"role": "user", "content": listing},
    ]


def solve_messages(it: Item) -> list[dict]:
    if it.answer_format == "choice" and it.choices:
        kind = ("This is a multiple-choice problem. End with the letter of the correct choice, as "
                "\\boxed{\\textbf{(C)}}, and put just the letter in \"answer\".")
    else:
        kind = "The answer is an integer from 0 to 999. End with \\boxed{...} and put just the number in \"answer\"."
    return [
        {"role": "system", "content":
            "You write solutions to competition math problems for students, in the style of a good "
            "Art of Problem Solving wiki solution: the key idea first, then each step with its reason, "
            "no filler. Use Markdown with LaTeX in $...$ and $$...$$. " + kind + " Reply with JSON only: "
            '{"solution": "...", "answer": "..."}'},
        {"role": "user", "content": it.statement},
    ]


# ---------------------------------------------------------------- reading replies

def load_json(text: str) -> dict:
    from ..extract.image_extract import repair_latex_escapes

    t = text.strip()
    m = re.search(r"```(?:json)?\s*(.*?)```", t, re.S)
    if m:
        t = m.group(1)
    start, end = t.find("{"), t.rfind("}")
    if start < 0 or end <= start:
        raise ValueError("no JSON object in the reply")
    return json.loads(repair_latex_escapes(t[start:end + 1]))


def clean_topics(v) -> list[str]:
    names = {t.lower(): t for t in TOPICS} | {"nt": "Number Theory", "combo": "Combinatorics",
                                               "combinatorics": "Combinatorics", "geo": "Geometry"}
    out = []
    for t in v if isinstance(v, list) else [v]:
        name = names.get(str(t).strip().lower())
        if name and name not in out:
            out.append(name)
    return out[:2]


def position_to_rating(p: float) -> float:
    """Same scale as real AIME problems: #1 = 3.0 ... #15 = 6.0."""
    p = min(max(float(p), 0.0), 16.0)
    return round(3.0 + (p - 1) * 3.0 / 14, 2)


def answer_matches(it: Item, given: str) -> bool:
    """Does the model's final answer equal the official one?"""
    given = str(given or "").strip().strip("$").strip()
    if it.answer_format == "choice" and it.choices:
        m = re.search(r"\(?\b([A-E])\b\)?", given.replace("\\textbf", ""))
        if m:
            return m.group(1) == it.answer
        return any(given == v for k, v in it.choices.items() if k == it.answer)
    accepted = re.findall(r"\d+", it.answer or "")  # "080 or 081" accepts either
    got = re.sub(r"[^\d]", "", given)
    return bool(got) and any((got.lstrip("0") or "0") == (a.lstrip("0") or "0") for a in accepted)


def calibration(work: Path) -> "tuple[tuple[float, float, float], int] | None":
    """(mean_ai, mean_real, scale) fitted on `check` results: the AI's positions are shifted and
    stretched so that on real AIME problems they have the same average and spread as the true
    numbers. None until at least 20 problems have been checked."""
    rows = list(load_results(work, "check").values())
    if len(rows) < 20:
        return None
    xs = [float(r["position"]) for r in rows]
    ys = [float(r["actual"]) for r in rows]
    mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
    sx = (sum((x - mx) ** 2 for x in xs) / len(xs)) ** 0.5
    sy = (sum((y - my) ** 2 for y in ys) / len(ys)) ** 0.5
    return (mx, my, (sy / sx) if sx else 1.0), len(rows)


def calibrated(position: float, cal) -> float:
    """An AI position corrected with `calibration()`; unchanged when there is none."""
    if not cal:
        return position
    (mx, my, k), _ = cal
    return min(max(my + k * (position - mx), 0.0), 16.0)


def spearman(xs: list[float], ys: list[float]) -> float:
    def ranks(v):
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        i = 0
        while i < len(order):
            j = i
            while j + 1 < len(order) and v[order[j + 1]] == v[order[i]]:
                j += 1
            for k in range(i, j + 1):
                r[order[k]] = (i + j) / 2
            i = j + 1
        return r
    rx, ry = ranks(xs), ranks(ys)
    n = len(xs)
    mx, my = sum(rx) / n, sum(ry) / n
    cov = sum((a - mx) * (b - my) for a, b in zip(rx, ry))
    sx = sum((a - mx) ** 2 for a in rx) ** 0.5
    sy = sum((b - my) ** 2 for b in ry) ** 0.5
    return cov / (sx * sy) if sx and sy else 0.0


# ---------------------------------------------------------------- running

class Runner:
    """Sends jobs to the model from several threads; appends results to work/enrich/<task>.jsonl."""

    def __init__(self, a, work: Path, client: httpx.Client | None = None):
        from ..extract.image_extract import endpoint

        self.a = a
        self.work = work
        self.models = [m.strip() for m in (a.model or "").split(",") if m.strip()]
        if not self.models:
            raise SystemExit("Pick a model with --model.")
        self.base, self.key = endpoint(a.provider)
        self.client = client or httpx.Client(timeout=600)
        self.lock = threading.Lock()
        self.stop = threading.Event()
        self.streak = 0
        (work / "enrich").mkdir(parents=True, exist_ok=True)

    def ask(self, messages: list[dict]) -> tuple[dict, str]:
        from ..extract.image_extract import ProviderBusy, call

        last = None
        for m in self.models:
            try:
                return load_json(call(self.client, self.base, self.key, m, messages, self.a.provider,
                                      tries=4 if m == self.models[-1] else 1)), m
            except ProviderBusy as e:
                last = e
        raise last

    def save(self, task: str, rows: list[dict]) -> None:
        with self.lock, (self.work / "enrich" / f"{task}.jsonl").open("a", encoding="utf-8") as f:
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")

    def run(self, label: str, jobs: list, fn) -> None:
        """fn(job) -> short progress text. Stops after 3 failures in a row that look like the
        provider or the network, not the problem."""
        from ..extract.image_extract import ProviderBusy

        if not jobs:
            print(f"{label}: nothing to do", flush=True)
            return
        workers = max(1, self.a.workers or 1)
        print(f"{label}: {len(jobs)} requests, {workers} at a time. Ctrl-C stops and keeps what's finished.",
              flush=True)
        done = [0]

        def one(job):
            if self.stop.is_set():
                return
            try:
                msg = fn(job)
                with self.lock:
                    self.streak = 0
                    done[0] += 1
                    print(f"  [{done[0]}/{len(jobs)}] {msg}", flush=True)
            except (ProviderBusy, httpx.TransportError) as e:
                with self.lock:
                    self.streak += 1
                    print(f"  failed ({e}); will be retried on the next run", flush=True)
                    if self.streak >= 3 and not self.stop.is_set():
                        print("\nStopping: the provider or the connection kept failing. Run the same command "
                              "later; finished work is kept.", flush=True)
                        self.stop.set()
            except Exception as e:  # a bad reply for this job only
                with self.lock:
                    print(f"  failed ({type(e).__name__}: {str(e)[:200]}); will be retried on the next run",
                          flush=True)
            time.sleep(self.a.delay or 0)

        pool = ThreadPoolExecutor(max_workers=workers)
        try:
            for fut in as_completed([pool.submit(one, j) for j in jobs]):
                fut.result()
        except KeyboardInterrupt:
            print("\nStopping: letting the requests in progress finish...", flush=True)
            self.stop.set()
            raise
        finally:
            pool.shutdown(wait=True, cancel_futures=True)


def chunks(xs: list, n: int) -> list[list]:
    return [xs[i:i + n] for i in range(0, len(xs), n)]


def todo(items: list[Item], work: Path, tasks: list[str], limit: int | None) -> dict[str, list[Item]]:
    out = {}
    if "topics" in tasks:
        done = load_results(work, "topics")
        out["topics"] = [i for i in items if not current(done, i)]
    if "difficulty" in tasks:
        done = load_results(work, "difficulty")
        out["difficulty"] = [i for i in items if rateable(i) and not current(done, i)]
    if "solutions" in tasks:
        done = load_results(work, "solutions")
        # Problems whose two tries both missed are not retried unless asked.
        out["solutions"] = [i for i in items if solvable(i) and not current(done, i)]
    if limit:
        out = {k: v[:limit] for k, v in out.items()}
    return out


def estimate(jobs: dict[str, list[Item]], a) -> None:
    # Rough token counts per request, from the prompt sizes above.
    per = {"topics": (len(jobs.get("topics", [])) / TOPIC_BATCH, 3500, 400),
           "difficulty": (len(jobs.get("difficulty", [])) / RATE_BATCH, 6000, 2500),
           "solutions": (len(jobs.get("solutions", [])) * 1.3, 400, 3000)}
    total = 0.0
    for task, (n, tin, tout) in per.items():
        if task not in jobs:
            continue
        cost = n * (tin * a.price_in + tout * a.price_out) / 1e6
        total += cost
        print(f"{task:<11} {len(jobs[task]):>5} problems  ~{n:,.0f} requests  ~${cost:,.2f}")
    print(f"total       ~${total:,.2f} at ${a.price_in}/M in, ${a.price_out}/M out "
          "(set --price-in/--price-out to your model's prices; reasoning models can cost 2-3x more)")


def report_check(work: Path) -> None:
    rows = list(load_results(work, "check").values())
    if len(rows) < 5:
        return
    real = [float(r["actual"]) for r in rows]
    ai_pos = [float(r["position"]) for r in rows]
    rho = spearman(real, ai_pos)
    miss = sum(abs(x - y) for x, y in zip(real, ai_pos)) / len(rows)
    lean = sum(ai_pos) / len(rows) - sum(real) / len(rows)
    print(f"\nAll checks so far, {len(rows)} real AIME problems: rank correlation {rho:.2f} (1 = perfect order), "
          f"average miss {miss:.1f} positions, AI leans {abs(lean):.1f} positions {'easy' if lean < 0 else 'hard'}.")
    cal = calibration(work)
    if cal:
        fixed = [calibrated(p, cal) for p in ai_pos]
        miss2 = sum(abs(x - y) for x, y in zip(real, fixed)) / len(rows)
        print(f"With the correction build applies: average miss {miss2:.1f} positions.")
    else:
        print(f"Check {20 - len(rows)} more to turn on the correction (run check again).")
    print("Roughly: a correlation above 0.7 is useful.")


def main(a, work: Path, client: httpx.Client | None = None) -> None:
    tasks = [t.strip() for t in (a.tasks or ",".join(TASKS)).split(",") if t.strip()]
    for t in tasks:
        if t not in TASKS + ["check"]:
            raise SystemExit(f"Unknown task {t!r}; use {', '.join(TASKS)} or check")
    items = load_items(work)
    by_id = {i.id: i for i in items}
    ladder = anchors(items)
    if ("difficulty" in tasks or "check" in tasks) and len(ladder) < 15:
        raise SystemExit("Not enough AIME problems with solutions for the rating ladder; run `seed` first.")
    jobs = todo(items, work, tasks, a.limit)
    if a.estimate:
        estimate(jobs, a)
        return
    r = Runner(a, work, client)

    def do_topics(batch: list[Item]) -> str:
        data, m = r.ask(topics_messages(batch))
        rows = []
        for res in data.get("results", []):
            it = by_id.get(str(res.get("id")))
            t = clean_topics(res.get("topics"))
            if it in batch and t:
                rows.append({"id": it.id, "h": statement_hash(it), "topics": t, "model": m})
        r.save("topics", rows)
        return f"topics for {len(rows)}/{len(batch)} problems"

    def do_rate(batch: list[Item], save: bool = True, sink: dict | None = None) -> str:
        data, m = r.ask(rate_messages(ladder, batch))
        rows = []
        for res in data.get("results", []):
            it = by_id.get(str(res.get("id")))
            try:
                pos = float(res.get("position"))
            except (TypeError, ValueError):
                continue
            if it in batch:
                rows.append({"id": it.id, "h": statement_hash(it), "position": pos,
                             "rating": position_to_rating(pos), "why": str(res.get("why") or "")[:300], "model": m})
        if save:
            r.save("difficulty", rows)
        if sink is not None:
            with r.lock:
                sink.update({x["id"]: x["position"] for x in rows})
        return "rated " + ", ".join(f"{x['id']} ~#{x['position']:g}" for x in rows)

    def do_solve(it: Item) -> str:
        tries = []
        for _ in range(2):
            data, m = r.ask(solve_messages(it))
            sol, ans = str(data.get("solution") or ""), str(data.get("answer") or "")
            tries.append(ans)
            if sol and answer_matches(it, ans):
                r.save("solutions", [{"id": it.id, "h": statement_hash(it), "ok": True, "solution": sol,
                                      "answer": ans, "model": m}])
                return f"{it.id}: solved, answer {ans} matches"
        r.save("solutions", [{"id": it.id, "h": statement_hash(it), "ok": False, "answers": tries}])
        return f"{it.id}: answers {', '.join(tries) or '(none)'} don't match {it.answer}; left without a solution"

    try:
        if "topics" in tasks:
            r.run("Topics", chunks(jobs["topics"], TOPIC_BATCH), do_topics)
        if "difficulty" in tasks and not r.stop.is_set():
            r.run("Difficulty", chunks(jobs["difficulty"], RATE_BATCH), do_rate)
        if "solutions" in tasks and not r.stop.is_set():
            r.run("Solutions", jobs["solutions"], do_solve)
        if "check" in tasks and not r.stop.is_set():
            used = {x.id for x in ladder} | set(load_results(work, "check"))
            pool = sorted((i for i in items if i.contest == "AIME" and i.year >= 2005 and i.id not in used
                           and not i.figures and "needs_review" not in i.flags), key=lambda i: i.id)
            size = getattr(a, "check_size", None) or 60
            sample = random.Random(len(used)).sample(pool, min(size, len(pool)))
            got: dict[str, float] = {}
            r.run("Check", chunks(sample, RATE_BATCH), lambda b: do_rate(b, save=False, sink=got))
            r.save("check", [{"id": k, "h": statement_hash(by_id[k]), "actual": by_id[k].number, "position": v}
                             for k, v in got.items()])
            report_check(work)
    except KeyboardInterrupt:
        pass
    print("\nDone for now. Next: uv run aime-pipeline build")
