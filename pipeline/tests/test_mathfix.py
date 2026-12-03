import json
import shutil
from types import SimpleNamespace

import httpx
import pytest

from aime_pipeline.build import bundle
from aime_pipeline.enrich import mathfix
from aime_pipeline.model import Item, Solution, write_jsonl

needs_checker = pytest.mark.skipif(
    not shutil.which("node") or not (bundle.MATHCHECK / "node_modules" / "jsdom").exists(),
    reason="math checker not set up (node + app/scripts/check-math.sh)")


def test_content_guard_ignores_markup_only():
    assert mathfix.same_content(r"so $x=\frac{1}{2}, and $y$ is", r"so $x=\frac{1}{2}$, and $y$ is")
    assert mathfix.same_content(r"\text{# of games}", r"\text{\# of games}")
    assert not mathfix.same_content(r"so $x=\frac{1}{2}$", r"so $x=\frac{1}{3}$ and more words added")
    assert not mathfix.same_content("", "anything")


def test_fixes_apply_only_to_the_text_they_were_made_from(tmp_path):
    it = Item(id="p-1", source="hmmt", contest="HMMT February", year=2015, season="feb", round="guts", number=1,
              statement="What is $x?", solutions=[Solution(body="old $y.")])
    (tmp_path / "enrich").mkdir()
    rows = [{"id": "p-1", "h": mathfix.text_hash("What is $x?"), "ok": True, "text": "What is $x$?"},
            {"id": "p-1", "h": mathfix.text_hash("something else"), "ok": True, "text": "nope"},
            {"id": "p-1", "h": mathfix.text_hash("old $y."), "ok": False, "text": None}]
    (tmp_path / "enrich" / "mathfix.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    assert mathfix.apply_fixes([it], tmp_path) == 1
    assert it.statement == "What is $x$?" and it.solutions[0].body == "old $y."


@needs_checker
def test_fixmath_keeps_only_honest_repairs_that_render(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "k")
    broken = r"The rate of wins is $\frac{1}{2$ here."
    cheat = r"Since $\sqrt{2$ holds, done."
    write_jsonl(tmp_path / "hmmt.jsonl", [
        Item(id="hmmt-2015-feb-guts-01", source="hmmt", contest="HMMT February", year=2015, season="feb", round="guts", number=1,
             statement=broken, answer="1", answer_format="integer"),
        Item(id="hmmt-2015-feb-guts-02", source="hmmt", contest="HMMT February", year=2015, season="feb", round="guts", number=2,
             statement="Fine $x$.", answer="1", answer_format="integer",
             solutions=[Solution(body=cheat)]),
    ])

    def model(request: httpx.Request) -> httpx.Response:
        user = json.loads(request.content)["messages"][1]["content"]
        if "rate of wins" in user:  # an honest markup repair
            text = broken.replace("{2$", "{2}$")
        else:  # "repairs" by rewriting the content: must be refused
            text = r"The answer is $(3,3)$, and the final count is $42$, so we are done here."
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps({"text": text})}}]})

    a = SimpleNamespace(provider="openai", model="m", workers=1, delay=0, limit=None, estimate=False,
                        price_in=1, price_out=1)
    mathfix.main(a, tmp_path, httpx.Client(transport=httpx.MockTransport(model)))
    rows = [json.loads(l) for l in (tmp_path / "enrich" / "mathfix.jsonl").read_text().splitlines()]
    assert {r["where"]: r["why"] for r in rows} == {"statement": "ok", "solution 1": "changed the content"}

    out = bundle.build(sorted(tmp_path.glob("*.jsonl")), tmp_path / "dist")
    import sqlite3
    db = sqlite3.connect(out)
    st, flags = db.execute("SELECT statement, flags FROM problem WHERE id='hmmt-2015-feb-guts-01'").fetchone()
    assert r"\frac{1}{2}$" in st and "math_broken" not in flags


@needs_checker
def test_gate_hides_broken_statements_and_drops_broken_extra_solutions():
    it = Item(id="x-1", source="hmmt", contest="HMMT February", year=2015, number=1,
              statement=r"Find $\frac{1}{2$ now.",
              solutions=[Solution(body="Fine $x$."), Solution(body=r"Bad $\sqrt{2$ here.")])
    ok = Item(id="x-2", source="hmmt", contest="HMMT February", year=2015, number=2, statement="Fine $y$.")
    bundle.drop_unrenderable([it, ok])
    assert "needs_review" in it.flags and "math_broken" in it.flags
    assert [s.body for s in it.solutions] == ["Fine $x$."]
    assert "needs_review" not in ok.flags
