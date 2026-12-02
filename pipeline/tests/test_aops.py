from pathlib import Path

from aime_pipeline.sources import aops_wiki as A

FX = Path(__file__).parent / "fixtures"


def test_parse_problem_page():
    p = A.parse_problem_page((FX / "aops_problem_synthetic.wiki").read_text(), "u")
    assert p.statement.startswith("Let $N$ be the number")
    assert "[asy]" in p.statement
    assert len(p.solutions) == 2  # video solution dropped
    s1, s2 = p.solutions
    assert s1.author == "alice, bob"
    assert "~" not in s1.body and r"\boxed{019}" in s1.body
    assert "$$\\binom{19}{1} = 19.$$" in s2.body
    assert "**Note.**" in s2.body and "**positive**" in s2.body
    assert "stars and bars" in s2.body and "[[" not in s2.body


def test_choices_and_answer_key():
    p = A.parse_problem_page((FX / "aops_amc_synthetic.wiki").read_text())
    assert A.parse_choices(p.statement) == {"A": "4", "B": "5", "C": "6", "D": "7", "E": "8"}
    assert A.parse_answer_key((FX / "aops_answer_key_synthetic.wiki").read_text()) == ["019", "220", "007"]


def test_titles_and_ids():
    cs = {(c.contest, c.year, c.season): c for c in A.contests(2026)}
    assert cs[("AIME", 1990, None)].page_prefix == "1990 AIME Problems"
    assert cs[("AIME", 2019, "I")].item_id(7) == "aime-2019-I-07"
    assert cs[("AMC 12", 2021, "Fall A")].page_prefix == "2021 Fall AMC 12A Problems"
    assert cs[("AMC 12", 2021, "Fall A")].item_id(23) == "amc12-2021-FA-23"
    assert cs[("AMC 12", 2001, None)].answer_key_page == "2001 AMC 12 Answer Key"
    assert list(cs[("AHSME", 1985, None)].numbers) == [26, 27, 28, 29, 30]
    # 1983-1999: 17 AIMEs, 2000-2026: 54 -> 71 AIMEs
    assert sum(1 for c in cs.values() if c.contest == "AIME") == 71


def test_redirect():
    assert A.parse_redirect("#REDIRECT [[2002 AMC 10A Problems/Problem 25]]") == "2002 AMC 10A Problems/Problem 25"
    assert A.page_url("2019 AIME I Problems/Problem 7").endswith("title=2019_AIME_I_Problems/Problem_7&action=raw")
