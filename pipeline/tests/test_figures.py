from aime_pipeline.extract.figures import PagePicker, drawing_regions, normalize_hint


def make_pdf(content: str, w: int = 612, h: int = 792) -> bytes:
    """A one-page PDF whose page draws `content` (PDF operators)."""
    stream = content.encode()
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {w} {h}] /Contents 4 0 R "
        f"/Resources << /Font << /F1 5 0 R >> >> >>".encode(),
        b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out, offsets = b"%PDF-1.4\n", []
    for k, o in enumerate(objs, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % k + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    out += b"".join(b"%010d 00000 n \n" % o for o in offsets)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
    return out


# Two separate drawings (a triangle near the top, a square lower down), a rule, a page frame.
PAGE = """
1 w
100 600 m 250 600 l 175 720 l h S
300 200 m 400 200 l 400 300 l 300 300 l h S
72 400 m 540 400 l S
5 5 m 607 5 l 607 787 l 5 787 l h S
BT /F1 10 Tf 255 595 Td (B) Tj ET
"""


def test_finds_each_drawing_and_skips_rules_and_frames():
    regions = drawing_regions(make_pdf(PAGE), 1)
    assert len(regions) == 2
    tri, sq = regions  # reading order: top first
    assert abs(tri[0] - 100 / 612) < 0.01 and abs(tri[1] - (1 - 720 / 792)) < 0.01
    assert tri[2] > 255 / 612  # the label "B" beside the triangle is included
    assert abs(sq[0] - 300 / 612) < 0.01 and abs(sq[3] - (1 - 200 / 792)) < 0.01


def test_answer_sheet_pages_are_skipped():
    pdf = make_pdf(PAGE + "BT /F1 10 Tf 100 100 Td (PUT LABEL HERE) Tj ET")
    assert drawing_regions(pdf, 1) == []


def test_hint_conventions():
    assert normalize_hint([100, 200, 300, 400]) == (0.1, 0.2, 0.3, 0.4)
    assert normalize_hint([0.5, 0.1, 0.2, 0.3]) == (0.2, 0.1, 0.5, 0.3)
    assert normalize_hint(None) is None and normalize_hint([1, 2]) is None


def test_picker_uses_hint_then_reading_order():
    top, bottom = (0.1, 0.1, 0.4, 0.3), (0.5, 0.6, 0.7, 0.8)
    p = PagePicker([top, bottom], set())
    assert p.pick((0.5, 0.65, 0.7, 0.75)) == bottom  # a wrong-ish AI box still picks the nearer drawing
    assert p.pick(None) == top
    assert p.pick(None) is None
