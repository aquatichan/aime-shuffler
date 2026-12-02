import json
from pathlib import Path

import httpx
import pytest

from aime_pipeline.fetch import NOT_FOUND, S3_NOT_FOUND, Fetcher, FetchError
from aime_pipeline.sources import aops_wiki as A

FX = Path(__file__).parent / "fixtures"


def fetcher(tmp_path, handler) -> Fetcher:
    return Fetcher(min_interval=0, cache_dir=tmp_path, transport=httpx.MockTransport(handler))


def test_403_is_an_error_not_a_miss(tmp_path):
    f = fetcher(tmp_path, lambda req: httpx.Response(403, text="forbidden"))
    with pytest.raises(FetchError):
        f.get("https://example.org/a", missing=NOT_FOUND)
    assert not any(tmp_path.rglob("*.json"))  # nothing cached


def test_cloudflare_block_is_named(tmp_path):
    f = fetcher(tmp_path, lambda req: httpx.Response(403, text="error code: 1007", headers={"server": "cloudflare"}))
    with pytest.raises(FetchError) as e:
        f.get("https://artofproblemsolving.com/wiki/index.php?title=X&action=raw", missing=NOT_FOUND)
    assert e.value.blocked_by == "Cloudflare error 1007"
    assert "blocking automated access" in str(e.value)


def test_s3_403_counts_as_missing_and_is_cached(tmp_path):
    calls = []

    def handler(req):
        calls.append(req.url)
        return httpx.Response(403, text="<Error><Code>AccessDenied</Code></Error>")

    f = fetcher(tmp_path, handler)
    url = "https://hmmt-archive.s3.amazonaws.com/tournaments/2024/feb/x/problems.pdf"
    assert f.get(url, missing=S3_NOT_FOUND) is None
    assert f.get(url, missing=S3_NOT_FOUND) is None
    assert len(calls) == 1


def test_404_miss_and_200_are_cached(tmp_path):
    f = fetcher(tmp_path, lambda req: httpx.Response(404 if "missing" in str(req.url) else 200, text="ok"))
    assert f.get("https://example.org/missing", missing=NOT_FOUND) is None
    assert f.get("https://example.org/page") == b"ok"


def test_old_cache_entries_are_refetched(tmp_path):
    # Older versions stored 403 blocks as {"status": 404} with no body.
    f = fetcher(tmp_path, lambda req: httpx.Response(200, text="fresh"))
    url = "https://example.org/old"
    _, meta = f._paths(url)
    meta.parent.mkdir(parents=True)
    meta.write_text(json.dumps({"url": url, "status": 404}))
    assert f.get(url, missing=NOT_FOUND) == b"fresh"


def test_crawl_stops_when_aops_serves_nothing(tmp_path):
    f = fetcher(tmp_path, lambda req: httpx.Response(404, text="nope"))
    lines = []
    with pytest.raises(A.AoPSEmpty):
        list(A.crawl(f, only={"AIME"}, log=lines.append, max_empty_contests=3))
    assert len(lines) == 3 and lines[0] == "1983 AIME: 0/15 problems, NO answer key"


def test_crawl_yields_and_logs(tmp_path):
    page = (FX / "aops_problem_synthetic.wiki").read_text()
    key = "\n".join(f"# {n:03d}" for n in range(1, 16))

    def handler(req):
        title = req.url.params["title"]
        return httpx.Response(200, text=key if "Answer_Key" in title else page)

    lines = []
    items = []
    for it in A.crawl(fetcher(tmp_path, handler), only={"AIME"}, log=lines.append):
        items.append(it)
        if len(items) == 16:
            break
    assert [i.id for i in items[:2]] == ["aime-1983-01", "aime-1983-02"]
    assert items[14].answer == "015" and len(items[0].solutions) == 2
    assert lines == ["1983 AIME: 15/15 problems, answer key ok"]
