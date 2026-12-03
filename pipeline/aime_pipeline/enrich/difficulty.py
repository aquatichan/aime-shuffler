"""Difficulty priors on the AoPS competition-rating scale.

AIME position n maps linearly onto 3.0 (n=1) .. 6.0 (n=15), so the bands are:
    A1 (AIME #1-5 level)  : < 4.0
    A2 (AIME #6-10 level) : 4.0 .. 5.0
    A3 (AIME #11-15 level): >= 5.0

Tournament problems get a prior from their position inside the round. The
pairwise LLM calibration described in the plan (stage 4) refines these later;
until then every tournament item carries the `difficulty_prior` flag.
"""

from __future__ import annotations

import re

from ..model import Item

KEEP_RANGE = (2.8, 6.3)

# (source, round regex) -> (rating of first problem, rating of last problem, expected round length)
ROUND_PRIORS: list[tuple[str, str, float, float, int]] = [
    ("hmmt", r"^(alg|algnt|comb|geo)$", 3.5, 7.0, 10),
    ("hmmt", r"^team\d?$", 4.0, 7.5, 10),
    ("hmmt", r"^guts", 3.0, 7.0, 36),
    ("hmmt", r"^(gen\d?|theme)$", 2.0, 4.5, 10),  # November
    ("pumac", r"^(alg|combo|geo|nt)$", 3.5, 6.5, 8),
    ("pumac", r"^team$", 3.0, 6.0, 15),
    ("pumac", r"^finals$", 5.0, 7.0, 3),  # mostly proofs, filtered by flag
    ("smt", r"^(algebra|discrete|geometry)$", 2.0, 5.5, 10),
    ("smt", r"^(general|team)$", 2.0, 5.0, 15),
    ("smt", r"^guts", 1.5, 5.5, 36),
    ("bmt", r"^(algebra|discrete|geometry|nt)$", 2.0, 5.5, 10),
    ("bmt", r"^(individual|general)$", 1.5, 5.0, 25),
    ("bmt", r"^team$", 2.5, 5.5, 15),
    ("bmt", r"^guts", 1.5, 5.5, 36),
    ("cmimc", r"^(algnt|combo|geo)$", 3.0, 6.5, 10),
    ("cmimc", r"^team$", 3.0, 6.5, 15),
    ("mpfg", r".*", 1.5, 5.5, 20),
    ("arml", r"^individual$", 2.0, 5.0, 10),
    ("arml", r"^team$", 2.5, 5.5, 10),
]


def band(d: float) -> str:
    return "A1" if d < 4.0 else "A2" if d < 5.0 else "A3"


def aoPS_prior(it: Item) -> float:
    n = it.number
    if it.contest == "AIME":
        return 3.0 + (n - 1) * 3.0 / 14
    if it.contest == "AMC 12":  # #21-25, roughly AIME #1-5
        return 3.0 + (n - 21) * 0.2
    if it.contest == "AHSME":  # #26-30, slightly easier than modern AMC 12 finals
        return 2.8 + (n - 26) * 0.2
    raise ValueError(it.contest)


def tournament_prior(it: Item, round_len: int | None) -> float | None:
    rnd = (it.round or "").lower()
    for src, pat, lo, hi, default_len in ROUND_PRIORS:
        if src == it.source and re.search(pat, rnd):
            n_total = max(round_len or default_len, 2)
            q = min(max((it.number - 1) / (n_total - 1), 0.0), 1.0)
            return lo + q * (hi - lo)
    return None


AI_WEIGHT = 0.75  # an AI rating (enrich --tasks difficulty) outweighs the position-in-round guess


def apply(items: list[Item], report: "Counter | None" = None, ai: "dict[str, float] | None" = None) -> list[Item]:
    """Fill difficulty/band and drop items outside the AIME window. Returns kept items.
    If `report` is given, counts (source, reason) for every dropped item and (source, "kept").
    `ai` maps problem id -> AI rating on the same scale; it replaces most of the prior."""
    from collections import Counter

    report = report if report is not None else Counter()
    lengths: dict[tuple, int] = {}
    for it in items:
        k = (it.source, it.year, it.season, (it.round or "").split("-")[0])
        lengths[k] = max(lengths.get(k, 0), it.number)

    kept = []
    for it in items:
        if it.source in ("aops", "hf"):
            d = aoPS_prior(it)
        else:
            skip = [f for f in ("proof", "depends_on_previous", "no_answer") if f in it.flags]
            if skip:
                report[(it.source, skip[0])] += 1
                continue
            k = (it.source, it.year, it.season, (it.round or "").split("-")[0])
            d = tournament_prior(it, lengths.get(k))
            rated = (ai or {}).get(it.id)
            if rated is not None:
                d = rated if d is None else AI_WEIGHT * rated + (1 - AI_WEIGHT) * d
            if d is None:
                report[(it.source, f"no difficulty rule for round '{it.round}'")] += 1
                continue
            if not (KEEP_RANGE[0] <= d <= KEEP_RANGE[1]):
                report[(it.source, "too easy" if d < KEEP_RANGE[0] else "too hard")] += 1
                continue
            it.flags = [f for f in it.flags if f not in ("difficulty_prior", "difficulty_ai")]
            it.flags.append("difficulty_ai" if rated is not None else "difficulty_prior")
        it.difficulty = round(d, 2)
        it.band = band(d)
        kept.append(it)
        report[(it.source, "kept")] += 1
    return kept
