"""Find diagrams in a PDF page from its drawing objects, instead of trusting an AI's box.

Contest PDFs are mostly made with LaTeX, so a diagram is stored as vector paths (or an
embedded image). Grouping nearby path/image objects gives each diagram's exact region.
The AI's rough box (in whatever convention it used) only picks which region is meant
when a page has several.
"""

from __future__ import annotations

from dataclasses import dataclass

from ..pdfium_lock import PDFIUM

# Box = (x0, y0, x1, y1) as fractions of the page, origin top-left.
Box = tuple[float, float, float, float]


def _union(a: Box, b: Box) -> Box:
    return (min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3]))


def _near(a: Box, b: Box, gap: float) -> bool:
    return not (a[2] + gap < b[0] or b[2] + gap < a[0] or a[3] + gap < b[1] or b[3] + gap < a[1])


def _merge(boxes: list[Box], gap: float) -> list[Box]:
    """Union boxes that touch or nearly touch, until nothing changes."""
    merged = True
    while merged:
        merged = False
        out: list[Box] = []
        for b in boxes:
            for k, c in enumerate(out):
                if _near(b, c, gap):
                    out[k] = _union(b, c)
                    merged = True
                    break
            else:
                out.append(b)
        boxes = out
    return boxes


def drawing_regions(pdf: bytes, page_number: int) -> list[Box]:
    """Diagram regions on a page (1-based page number), top to bottom.

    Vector drawings (paths) are preferred; embedded images (logos, scans) are only used
    when a page has no vector drawing. Regions touching the page edge are decorations."""
    import pypdfium2 as pdfium

    with PDFIUM:
        doc = pdfium.PdfDocument(pdf)
        try:
            return _regions(doc, page_number)
        finally:
            doc.close()  # free pdfium memory while still holding the lock


def _regions(doc, page_number: int) -> list[Box]:
    import pypdfium2.raw as R

    if not 1 <= page_number <= len(doc):
        return []
    page = doc[page_number - 1]
    W, H = page.get_size()
    text = page.get_textpage().get_text_range().lower()
    if "label here" in text or "answer sheet" in text:
        return []  # answer sheets: their boxes are for stickers and answers, not diagrams
    paths: list[Box] = []
    images: list[Box] = []
    labels: list[Box] = []  # short text runs, which may be point labels next to a drawing
    forms: list = []  # matrices of the enclosing form containers, by nesting level

    for o in page.get_objects(max_depth=8):
        level = getattr(o, "level", 0)
        del forms[level:]
        bounds = getattr(o, "get_bounds", None) or getattr(o, "get_pos")  # renamed across pypdfium2 versions
        left, bottom, right, top = bounds()
        # Objects inside a form report coordinates in the form's space: map them to the page.
        corners = [(left, bottom), (left, top), (right, bottom), (right, top)]
        for m in reversed(forms):
            corners = [m.on_point(x, y) for x, y in corners]
        xs, ys = [c[0] for c in corners], [c[1] for c in corners]
        if o.type == R.FPDF_PAGEOBJ_FORM:
            forms.append(o.get_matrix())
            continue
        b = (min(xs) / W, 1 - max(ys) / H, max(xs) / W, 1 - min(ys) / H)
        if o.type == R.FPDF_PAGEOBJ_TEXT:
            if b[2] - b[0] < 0.05 and b[3] - b[1] < 0.04:
                labels.append(b)
            continue
        if o.type not in (R.FPDF_PAGEOBJ_PATH, R.FPDF_PAGEOBJ_IMAGE):
            continue
        w, h = b[2] - b[0], b[3] - b[1]
        if (w > 0.9 and h > 0.9) or (h < 0.004 and w > 0.15) or (w < 0.004 and h > 0.15):
            continue  # full-page background or a horizontal/vertical rule
        (paths if o.type == R.FPDF_PAGEOBJ_PATH else images).append(b)

    def keep(regions: list[Box]) -> list[Box]:
        out = []
        for b in regions:
            w, h = b[2] - b[0], b[3] - b[1]
            if w < 0.06 or h < 0.04 or w * h > 0.6:
                continue  # too small to be a diagram, or most of the page
            if b[0] < 0.03 or b[2] > 0.97 or b[1] < 0.02 or b[3] > 0.98:
                continue  # touches the page edge: crop marks, frames, footers
            out.append(b)
        return out

    # A wide image in the top half of the first page is the tournament's logo banner.
    images = [b for b in images if not (page_number == 1 and b[3] < 0.55 and b[2] - b[0] > 0.5)]
    regions = keep(_merge(paths, 0.015)) or keep(_merge(images, 0.015))
    # Pull in point labels (A, B, 37.5°) sitting on or just outside each drawing.
    # Test against the drawing itself, not the growing box, so words of a sentence don't chain in.
    for k, r in enumerate(regions):
        grown = r
        for t in labels:
            if _near(t, r, 0.015):
                grown = _union(grown, t)
        regions[k] = grown
    return sorted(regions, key=lambda b: (b[1], b[0]))


def normalize_hint(bbox) -> Box | None:
    """The AI's box in page fractions, whatever convention it used (0-1 or 0-1000;
    [x0, y0, x1, y1] or Gemini's [ymin, xmin, ymax, xmax]). Returns None if unusable.
    Order can't be known for sure, so only its center is used, and only loosely."""
    try:
        v = [float(x) for x in bbox][:4]
    except (TypeError, ValueError):
        return None
    if len(v) != 4:
        return None
    if max(v) > 1.5:
        v = [x / 1000 for x in v] if max(v) <= 1000 else None
        if v is None:
            return None
    x0, y0, x1, y1 = v
    return (min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1))


@dataclass
class PagePicker:
    """Hands out regions on one page to the problems that have a figure there."""
    regions: list[Box]
    used: set[int]

    def pick(self, hint: Box | None) -> Box | None:
        free = [k for k in range(len(self.regions)) if k not in self.used]
        if not free:
            return None
        if hint is not None:
            hx, hy = (hint[0] + hint[2]) / 2, (hint[1] + hint[3]) / 2
            alt = (hy, hx)  # in case the hint was [ymin, xmin, ...]
            def dist(k: int, p=(hx, hy)) -> float:
                r = self.regions[k]
                cx, cy = (r[0] + r[2]) / 2, (r[1] + r[3]) / 2
                return min((cx - p[0]) ** 2 + (cy - p[1]) ** 2, (cx - alt[0]) ** 2 + (cy - alt[1]) ** 2)
            k = min(free, key=dist)
        else:
            k = free[0]  # reading order
        self.used.add(k)
        return self.regions[k]
