import json
from types import SimpleNamespace

import httpx

from aime_pipeline.build import bundle
from aime_pipeline.enrich import ai
from aime_pipeline.model import Item, Solution, write_jsonl


def aime(n, year=2010, sol=True):
    return Item(id=f"aime-{year}-I-{n:02d}", source="hf", contest="AIME", year=year, season="I", number=n,
                statement=f"AIME {year} problem {n} statement", answer=f"{n:03d}", answer_format="integer_0_999",
                solutions=[Solution(body="x")] if sol else [])


def bank(tmp_path):
    items = [aime(n, y) for y in (2010, 2011, 2012) for n in range(1, 16)]
    items.append(aime(5, 1999, sol=False))  # needs an AI solution
    amc = Item(id="amc12-2005-A-23", source="hf", contest="AMC 12", year=2005, season="A", number=23,
               statement="Pick one.", answer="C", answer_format="choice", choices={"A": "1", "B": "2", "C": "3"})
    hm = [Item(id=f"hmmt-2015-feb-geo-{n:02d}", source="hmmt", contest="HMMT February", year=2015, season="feb",
               round="geo", number=n, statement=f"Geometry problem {n}", answer="7", answer_format="integer")
          for n in range(1, 11)]
    write_jsonl(tmp_path / "hf.jsonl", items + [amc])
    write_jsonl(tmp_path / "hmmt.jsonl", hm)
    return tmp_path


def fake_model(request: httpx.Request) -> httpx.Response:
    body = json.loads(request.content)
    system, user = body["messages"][0]["content"], body["messages"][1]["content"]
    ids = [line[1:-1] for line in user.splitlines() if line.startswith("[") and line.endswith("]")]
    ids += [line[1:line.index("]")] for line in user.splitlines() if line.startswith("[") and "] (" in line]
    if "classify" in system:
        out = {"results": [{"id": i, "topics": ["geometry"] if "hmmt" in i else ["Algebra", "nt"]} for i in ids]}
    elif "ladder" in system:
        out = {"results": [{"id": i, "position": 12 if "hmmt" in i else int(i[-2:]), "why": "w"} for i in ids]}
    elif "multiple-choice" in system:
        out = {"solution": "So $\\boxed{\\textbf{(C)}}$.", "answer": "(C)"}
    else:
        out = {"solution": "Thus $\\boxed{5}$.", "answer": "5"}
    return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(out)}}]})


def args(**kw):
    d = dict(provider="openai", model="m", tasks=None, workers=3, delay=0, limit=None, estimate=False,
             price_in=1.0, price_out=1.0)
    return SimpleNamespace(**{**d, **kw})


def test_enrich_then_build(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "k")
    work = bank(tmp_path)
    client = httpx.Client(transport=httpx.MockTransport(fake_model))
    ai.main(args(), work, client)
    assert len(ai.load_results(work, "topics")) == 57
    assert len(ai.load_results(work, "difficulty")) == 10
    sols = ai.load_results(work, "solutions")
    assert sols["aime-1999-I-05"]["ok"] and sols["amc12-2005-A-23"]["ok"]

    # A second run has nothing left to do.
    assert all(not v for v in ai.todo(ai.load_items(work), work, ai.TASKS, None).values())

    out = bundle.build(sorted(work.glob("*.jsonl")), tmp_path / "dist")
    import sqlite3
    c = sqlite3.connect(out)
    topics, flags, d = c.execute("SELECT topics, flags, difficulty FROM problem WHERE id='hmmt-2015-feb-geo-01'").fetchone()
    assert json.loads(topics) == ["Geometry"] and "difficulty_ai" in json.loads(flags)
    # Problem 1 of the round would be rated 3.5 from its position; the AI put it near #12 (5.36).
    assert d > 4.8
    assert json.loads(c.execute("SELECT topics FROM problem WHERE id='aime-2010-I-01'").fetchone()[0]) == ["Algebra", "Number Theory"]
    author = c.execute("SELECT author FROM solution WHERE problem_id='aime-1999-I-05'").fetchone()[0]
    assert author.startswith("AI-written")


def test_changed_statement_is_redone(tmp_path):
    it = aime(3)
    r = {it.id: {"id": it.id, "h": ai.statement_hash(it), "topics": ["Algebra"]}}
    assert ai.current(r, it)
    it.statement += " (corrected)"
    assert ai.current(r, it) is None


def test_answer_checks():
    a = aime(80)
    a.answer = "080 or 081"
    assert ai.answer_matches(a, "81") and ai.answer_matches(a, "$080$") and not ai.answer_matches(a, "82")
    amc = Item(id="x", source="hf", contest="AMC 12", year=2005, number=21, statement="s", answer="D",
               answer_format="choice", choices={"D": "\\frac{1}{4m}"})
    assert ai.answer_matches(amc, "\\textbf{(D)}") and ai.answer_matches(amc, "D") and not ai.answer_matches(amc, "B")


def test_rating_scale_and_topics():
    assert ai.position_to_rating(1) == 3.0 and ai.position_to_rating(15) == 6.0
    assert ai.position_to_rating(99) == ai.position_to_rating(16)
    assert ai.clean_topics(["combo", "NT", "Geometry"]) == ["Combinatorics", "Number Theory"]
    assert ai.clean_topics("algebra") == ["Algebra"] and ai.clean_topics(["calculus"]) == []
    assert round(ai.spearman([1, 2, 3, 4], [10, 20, 30, 40]), 6) == 1.0


def test_check_corrects_a_steady_lean(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "k")
    work = bank(tmp_path)
    # 45 more real AIME problems so check has something to rate besides the ladder.
    extra = [aime(n, y) for y in (2013, 2014, 2015) for n in range(1, 16)]
    write_jsonl(work / "aime_extra.jsonl", extra)

    def leaning(request):  # rates every AIME problem 3 positions too easy, tournament ones at 8
        body = json.loads(request.content)
        user = body["messages"][1]["content"]
        ids = [l[1:l.index("]")] for l in user.splitlines() if l.startswith("[") and "] (" in l]
        out = {"results": [{"id": i, "position": 8 if "hmmt" in i else int(i[-2:]) - 3} for i in ids]}
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(out)}}]})

    client = httpx.Client(transport=httpx.MockTransport(leaning))
    ai.main(args(tasks="check,difficulty", check_size=40), work, client)
    cal = ai.calibration(work)
    assert cal is not None and cal[1] == 40
    assert abs(ai.calibrated(4, cal) - 7) < 0.01  # an AI "#4" is really a #7
    out = bundle.build(sorted(work.glob("*.jsonl")), tmp_path / "dist")
    import sqlite3
    d = sqlite3.connect(out).execute("SELECT difficulty FROM problem WHERE id='hmmt-2015-feb-geo-10'").fetchone()[0]
    # AI said #8, corrected to #11 (rating 5.14); blended 3:1 with the round prior for #10 (7.0) -> 5.61
    assert abs(d - 5.61) < 0.02
