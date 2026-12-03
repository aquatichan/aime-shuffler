from aime_pipeline.model import Item
from aime_pipeline.sources import hf_seed as H
from aime_pipeline.sources.aops_wiki import parse_choices


def seed_items():
    return {
        "aime-1984-04": Item(id="aime-1984-04", source="hf", contest="AIME", year=1984, number=4,
                             statement="Let $S$ be a list of positive integers, not necessarily distinct, in which the number 68 appears.",
                             answer="649"),
        "aime-1984-05": Item(id="aime-1984-05", source="hf", contest="AIME", year=1984, number=5,
                             statement="Determine the value of $ab$ if $\\log_8a+\\log_4b^2=5$ and $\\log_8b+\\log_4a^2=7$.",
                             answer="512"),
    }


def row(q, sol, year="1984", typ="AIME", prob="Problem 4"):
    return {"Year": year, "Type": typ, "Problem": prob, "Question": q, "Solution": sol}


def test_solution_attached_by_text_not_label():
    items = seed_items()
    # Labeled problem 4, but the text is problem 5 and the boxed answer is problem 5's.
    rep = H.attach_prompt48(items, [row(items["aime-1984-05"].statement, "So $ab=\\boxed{512}$.")])
    assert rep.attached == 1
    assert items["aime-1984-05"].solutions and not items["aime-1984-04"].solutions


def test_solution_with_wrong_answer_is_dropped():
    items = seed_items()
    rep = H.attach_prompt48(items, [row(items["aime-1984-04"].statement, "Thus $\\boxed{144}$.")])
    assert rep.wrong_answer == 1 and not items["aime-1984-04"].solutions


def test_gap_rows_are_added_but_flagged():
    items = seed_items()
    rep = H.attach_prompt48(items, [row("A frog jumps around a completely different hexagon with seven lily pads.",
                                        "The answer is $\\boxed{37}$.", prob="Problem 9")])
    assert rep.gap_ids == ["aime-1984-09"]
    gap = items["aime-1984-09"]
    assert gap.answer == "037" and "unverified_answer" in gap.flags and "needs_review" in gap.flags


def test_boxed_answer_handles_nesting_and_choices():
    assert H.boxed_answer("x = \\boxed{\\textbf{(B)}\\ 25}") == "25"
    assert H.boxed_answer("first \\boxed{3}, final \\boxed{060}") == "060"
    assert H.boxed_answer("no box") is None


def test_alternative_answers():
    assert H.clean_answer("080 or 081 (both were accepted)") == "080 or 081"
    assert H.answer_format("080 or 081") == "integer_0_999"
    assert H.clean_answer("515") == "515"


def test_edev_choice_formats():
    plain = "\\textbf{(A)}\\ 23 \\qquad \\textbf{(B)}\\ 55 \\qquad \\textbf{(C)}\\ 99 \\qquad \\textbf{(D)}\\ 111 \\qquad \\textbf{(E)}\\ 671"
    assert parse_choices(plain)["D"] == "111"
    inside = "$\\text{(A) }1\n\\qquad\n\\text{(B) }2\n\\qquad\n\\text{(C) }3\n\\qquad\n\\text{(D) }4\n\\qquad\n\\text{(E) more than }4$"
    assert parse_choices(inside)["E"] == "more than 4"
    mathrm = "$\\mathrm{(A) \\ 0 } \\qquad \\mathrm{(B) \\ 1 } \\qquad \\mathrm{(C) \\ 2 } \\qquad \\mathrm{(D) \\ 3 } \\qquad \\mathrm{(E) \\ \\mathrm{infinitely \\ many} }$"
    assert parse_choices(mathrm) == {"A": "0", "B": "1", "C": "2", "D": "3", "E": "infinitely many"}


def test_aops_links():
    assert H.aops_url("AIME", 2019, "I", 7).endswith("/2019_AIME_I_Problems/Problem_7")
    assert H.aops_url("AMC 12", 2001, None, 25).endswith("/2001_AMC_12_Problems/Problem_25")
    assert H.aops_url("AMC 12", 2022, "A", 23).endswith("/2022_AMC_12A_Problems/Problem_23")


def test_notes_mention_only_named_problems():
    from aime_pipeline.extract.pdf_extract import notes_mention
    notes = "Page 2 was blurry. Problem 7's figure is unclear; check #12 and problems 3, 4."
    assert notes_mention(notes, 7) and notes_mention(notes, 12) and notes_mention(notes, 3) and notes_mention(notes, 4)
    assert not notes_mention(notes, 2) and not notes_mention(notes, 1)
    assert notes_mention("Problems 5-8 have unreadable fractions", 6)
    assert not notes_mention("", 1)


def test_two_builds_in_the_same_minute(tmp_path):
    from pathlib import Path
    from aime_pipeline.build import bundle
    from aime_pipeline.model import write_jsonl
    src = tmp_path / "hf.jsonl"
    write_jsonl(src, [Item(id="aime-2020-I-01", source="hf", contest="AIME", year=2020, season="I", number=1,
                           statement="S", answer="001", answer_format="integer_0_999")])
    bundle.build([src], tmp_path / "dist")
    bundle.build([src], tmp_path / "dist")  # used to fail: table meta already exists


def test_corrections_file(tmp_path):
    import json
    from aime_pipeline.build import bundle
    f = tmp_path / "c.json"
    f.write_text(json.dumps({"x-1": {"statement": "fixed", "why": "broken source"}}))
    it = Item(id="x-1", source="hf", contest="AIME", year=2000, number=1, statement="broken")
    assert bundle.apply_corrections([it], f) == ["corrected x-1.statement"] and it.statement == "fixed"
    assert bundle.CORRECTIONS.exists()  # the real file ships with the pipeline


def test_repair_solution_closes_math_the_scrape_left_open():
    from aime_pipeline.sources.hf_seed import repair_solution, math_is_balanced
    assert repair_solution(r"we get $\log_zw=060.", "060") == r"we get $\log_zw=060$."
    assert repair_solution(r"so $11+46=\textbf{057}. Done and dusted here.", "057") \
        == r"so $11+46=\textbf{057}$. Done and dusted here."
    # display math closed with \] is already fine: no $ may be pushed inside it
    assert repair_solution(r"\[= 10 \cdot \frac{3}{2} = 015\]", "015") == r"\[= 10 \cdot \frac{3}{2} = 015\]"
    assert math_is_balanced(r"By the Triangle Inequality, $AD=20$ and \[x=1\]")
    assert not math_is_balanced(r"then $x = 3 and more words here")


def test_clean_zuom_solution_strips_heading_and_signature():
    from aime_pipeline.sources.hf_seed import clean_zuom_solution
    body, author = clean_zuom_solution(r"Solution 2 By the Triangle Inequality, $AD = 20$, so the answer is $020$. ~someone", "020")
    assert body.startswith("By the Triangle Inequality") and author == "someone"
    # an opener that can't be closed safely is dropped rather than left to swallow the rest
    assert "$" not in clean_zuom_solution(r"Then $x = {3 and so on", "003")[0]


def test_attach_zuom_matches_by_number_and_text():
    from aime_pipeline.sources.hf_seed import attach_zuom
    it = Item(id="aime-2006-II-02", source="hf", contest="AIME", year=2006, season="II", number=2,
              statement="The lengths of the sides of a triangle with positive area are log 75 and log 12",
              answer="893", answer_format="integer_0_999")
    rows = [
        {"Year": 2006, "Part": "II", "Problem Number": 2,
         "Question": "The lengths of the sides of a triangle with positive area are log 75 and log 12",
         "Solution": ["By the Triangle Inequality, $n < 900$, giving $893$.", "By the Triangle Inequality, $n < 900$, giving $893$."]},
        {"Year": 2006, "Part": "II", "Problem Number": 2, "Question": "Something unrelated entirely about dice",
         "Solution": ["Wrong problem $1$."]},
    ]
    assert attach_zuom({it.id: it}, rows) == 1
    assert len(it.solutions) == 1 and "Triangle Inequality" in it.solutions[0].body
