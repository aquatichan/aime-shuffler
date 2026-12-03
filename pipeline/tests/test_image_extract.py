import io
import json
from types import SimpleNamespace

import httpx
import pypdfium2 as pdfium

from aime_pipeline.extract import image_extract as X
from aime_pipeline.sources.tournaments import PdfSet


def tiny_pdf(pages=2) -> bytes:
    doc = pdfium.PdfDocument.new()
    for _ in range(pages):
        doc.new_page(200, 260)
    buf = io.BytesIO()
    doc.save(buf)
    return buf.getvalue()


def test_parse_json_tolerates_fences_and_fills_defaults():
    reply = 'Here you go:\n```json\n{"problems":[{"number":"3","statement":"Find $x$.","answer":7}],"notes":""}\n```'
    data = X.parse_json(reply)
    p = data["problems"][0]
    assert p["number"] == 3 and p["answer"] == "7" and p["is_proof"] is False and p["figure_bbox"] is None


def test_render_and_messages():
    pages = X.render_pages(tiny_pdf(2))
    assert len(pages) == 2
    s = PdfSet("mpfg", "Math Prize for Girls", 2019, None, "main", "u")
    msgs = X.build_messages(s, pages, pages * 20)  # more solution pages than fit
    images = [c for c in msgs[1]["content"] if c["type"] == "image_url"]
    assert len(images) == X.MAX_PAGES
    assert "JSON Schema" in msgs[0]["content"]


def test_run_end_to_end_with_mock_server(tmp_path, monkeypatch):
    pdf = tiny_pdf(1)
    s = PdfSet("mpfg", "Math Prize for Girls", 2019, None, "main", "https://example.org/p.pdf")
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: [s] if name == "mpfg" else [])
    monkeypatch.setattr(X, "_load", lambda f, url: pdf if url else None)
    monkeypatch.setenv("GEMINI_API_KEY", "k")
    import aime_pipeline.extract.pdf_extract as P
    monkeypatch.setattr(P, "WORK", tmp_path)

    calls = []

    def handler(req: httpx.Request):
        calls.append(json.loads(req.content))
        reply = {"problems": [{"number": 9, "statement": "Compute $1+1$.", "answer": "2", "solution": "It is $2$."}], "notes": ""}
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(reply)}}]})

    client = httpx.Client(transport=httpx.MockTransport(handler))
    a = SimpleNamespace(provider="gemini", model="m", list_models=False, sources="mpfg", limit=None, delay=0)
    X.run(a, client=client, fetcher=object())
    assert calls[0]["model"] == "m" and calls[0]["response_format"] == {"type": "json_object"}
    lines = (tmp_path / "mpfg.jsonl").read_text().splitlines()
    item = json.loads(lines[0])
    assert item["id"] == "mpfg-2019-main-09" and item["answer"] == "2" and "gemini:m" in item["attribution"]
    # A second run reuses the saved result instead of calling the model again.
    X.run(a, client=client, fetcher=object())
    assert len(calls) == 1


def test_stops_after_three_busy_rounds(tmp_path, monkeypatch, capsys):
    pdf = tiny_pdf(1)
    sets = [PdfSet("mpfg", "Math Prize for Girls", y, None, "main", f"https://example.org/{y}.pdf") for y in range(2010, 2016)]
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: sets if name == "mpfg" else [])
    monkeypatch.setattr(X, "_load", lambda f, url: pdf if url else None)
    monkeypatch.setattr(X.time, "sleep", lambda s: None)
    monkeypatch.setenv("GEMINI_API_KEY", "k")
    calls = []

    def handler(req):
        calls.append(1)
        return httpx.Response(503, json=[{"error": {"code": 503, "message": "The model is overloaded. Please try again later."}}])

    a = SimpleNamespace(provider="gemini", model="m", list_models=False, sources="mpfg", limit=None, delay=0)
    X.run(a, client=httpx.Client(transport=httpx.MockTransport(handler)), fetcher=object())
    out = capsys.readouterr().out
    assert "The model is overloaded" in out and "Stopping" in out
    assert len(calls) == 3 * 4  # three rounds x four tries, then it stops instead of trying all six


def test_falls_back_to_next_model(tmp_path, monkeypatch):
    pdf = tiny_pdf(1)
    s = PdfSet("mpfg", "Math Prize for Girls", 2019, None, "main", "https://example.org/p.pdf")
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: [s] if name == "mpfg" else [])
    monkeypatch.setattr(X, "_load", lambda f, url: pdf if url else None)
    monkeypatch.setattr(X.time, "sleep", lambda s: None)
    monkeypatch.setenv("GEMINI_API_KEY", "k")
    import aime_pipeline.extract.pdf_extract as P
    monkeypatch.setattr(P, "WORK", tmp_path)

    def handler(req):
        if json.loads(req.content)["model"] == "busy-model":
            return httpx.Response(503, json={"error": {"message": "high demand"}})
        reply = {"problems": [{"number": 1, "statement": "x", "answer": "1"}], "notes": ""}
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(reply)}}]})

    a = SimpleNamespace(provider="gemini", model="busy-model, calm-model", list_models=False, sources="mpfg", limit=None, delay=0)
    X.run(a, client=httpx.Client(transport=httpx.MockTransport(handler)), fetcher=object())
    item = json.loads((tmp_path / "mpfg.jsonl").read_text().splitlines()[0])
    assert "gemini:calm-model" in item["attribution"]


def test_latex_backslashes_survive_json():
    raw = ('{"problems":[{"number":1,"statement":"Find $\\frac{1}{2}+\\sqrt{3}\\times\\binom{4}{2}$ if '
           '$a\\neq b$ and $\\theta\\to 0$.\\nThen \\textbf{compute} $\\left(\\right)$, $\\underline{x}$.",'
           '"answer":"\\dfrac{3}{7}","solution":"Already escaped: \\\\frac{1}{3}. Unicode: \\u00e9."}],"notes":""}')
    p = X.parse_json(raw)["problems"][0]
    assert "\\frac{1}{2}" in p["statement"] and "\\sqrt{3}" in p["statement"] and "\\times" in p["statement"]
    assert "\\binom{4}{2}" in p["statement"] and "\\neq" in p["statement"] and "\\theta" in p["statement"]
    assert "\\to 0" in p["statement"] and "\\textbf{compute}" in p["statement"] and "\\right)" in p["statement"]
    assert "\\underline{x}" in p["statement"]
    assert "\nThen" in p["statement"]  # a real newline stays a newline
    assert p["answer"] == "\\dfrac{3}{7}"
    assert "\\frac{1}{3}" in p["solution"] and "é" in p["solution"]
    assert "\x0c" not in p["statement"] and "\x08" not in p["statement"]


def test_damaged_detection():
    assert X.damaged({"problems": [{"statement": "Find \x0crac{1}{2}"}]})
    assert X.damaged({"problems": [{"statement": "a\times b"}]})
    assert not X.damaged({"problems": [{"statement": "Find \\frac{1}{2}.\nThen go."}]})


def test_token_limit_parameter_names():
    seen = []

    def handler(req):
        body = json.loads(req.content)
        seen.append(sorted(k for k in body if "tokens" in k))
        if "max_tokens" in body:
            return httpx.Response(400, json={"error": {"message": "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."}})
        return httpx.Response(200, json={"choices": [{"message": {"content": "{}"}}]})

    client = httpx.Client(transport=httpx.MockTransport(handler))
    X.call(client, "http://x/v1", "k", "m", [], "openai")
    assert seen == [["max_completion_tokens"]]
    seen.clear()
    X.call(client, "http://x/v1", "k", "m", [], "openrouter")  # starts with max_tokens, swaps on the 400
    assert seen == [["max_tokens"], ["max_completion_tokens"]]


def test_network_errors_skip_rounds_then_stop(tmp_path, monkeypatch, capsys):
    sets = [PdfSet("hmmt", "HMMT February", y, "feb", "geo", f"https://example.org/{y}.pdf") for y in range(2010, 2016)]
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: sets if name == "hmmt" else [])
    monkeypatch.setattr(X.time, "sleep", lambda s: None)
    monkeypatch.setenv("OPENAI_API_KEY", "k")

    def offline(f, url):
        raise httpx.ConnectError("[Errno 8] nodename nor servname provided, or not known")

    monkeypatch.setattr(X, "_load", offline)
    a = SimpleNamespace(provider="openai", model="m", list_models=False, sources="hmmt", limit=None, delay=0)
    X.run(a, client=httpx.Client(transport=httpx.MockTransport(lambda r: httpx.Response(500))), fetcher=object())
    out = capsys.readouterr().out
    assert out.count("couldn't download") == 3 and "check the internet" in out


def test_parallel_workers_and_collect_only(tmp_path, monkeypatch):
    pdf = tiny_pdf(1)
    sets = [PdfSet("cmimc", "CMIMC", y, None, "geo", f"https://example.org/{y}.pdf") for y in range(2016, 2024)]
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: sets if name == "cmimc" else [])
    monkeypatch.setattr(X, "_load", lambda f, url: pdf if url else None)
    monkeypatch.setenv("OPENAI_API_KEY", "k")
    import aime_pipeline.extract.pdf_extract as P
    monkeypatch.setattr(P, "WORK", tmp_path)
    reply = {"problems": [{"number": 1, "statement": "x", "answer": "1"}], "notes": ""}
    ok = httpx.Client(transport=httpx.MockTransport(
        lambda r: httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(reply)}}]})))
    a = SimpleNamespace(provider="openai", model="m", list_models=False, sources="cmimc", limit=None, delay=0, workers=4)
    X.run(a, client=ok, fetcher=object())
    assert len(list((tmp_path / "extracted").glob("*.raw.txt"))) == 8
    (tmp_path / "cmimc.jsonl").unlink()
    never = httpx.Client(transport=httpx.MockTransport(lambda r: (_ for _ in ()).throw(AssertionError("called"))))
    a.collect_only = True
    X.run(a, client=never, fetcher=object())
    assert len((tmp_path / "cmimc.jsonl").read_text().splitlines()) == 8


def test_collect_only_needs_no_model_or_key(tmp_path, monkeypatch):
    pdf = tiny_pdf(1)
    s = PdfSet("hmmt", "HMMT February", 2015, "feb", "geo", "https://example.org/p.pdf")
    monkeypatch.setattr(X, "WORK", tmp_path)
    monkeypatch.setattr(X, "read_manifest", lambda name: [s] if name == "hmmt" else [])
    monkeypatch.setattr(X, "_load", lambda f, url: pdf if url else None)
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    import aime_pipeline.extract.pdf_extract as P
    monkeypatch.setattr(P, "WORK", tmp_path)
    (tmp_path / "extracted").mkdir()
    (tmp_path / "extracted" / f"{s.key}.json").write_text(json.dumps(
        {"problems": [{"number": 1, "statement": "x", "answer": "3"}], "notes": "", "_provider": "openai:m"}))
    a = SimpleNamespace(provider="openai", model=None, list_models=False, sources=None, limit=None, delay=0, collect_only=True)
    X.run(a, client=object(), fetcher=object())
    assert len((tmp_path / "hmmt.jsonl").read_text().splitlines()) == 1
