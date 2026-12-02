"""Polite, cached HTTP fetching.

Every response body is stored under raw_cache/ keyed by URL hash, so reruns never
hit the network again. Requests to the same host are spaced by `min_interval`.

Only the statuses a caller lists in `missing` mean "this page doesn't exist" (the
call returns None and the miss is cached). Anything else that isn't a 200 raises
FetchError and is never cached, so a block or an outage can't be mistaken for an
empty archive.
"""

from __future__ import annotations

import hashlib
import json
import re
import time
from collections.abc import Collection
from pathlib import Path
from urllib.parse import urlparse

import httpx

USER_AGENT = "aime-shuffler-pipeline/0.1 (personal study tool; low request rate)"
CACHE_DIR = Path(__file__).resolve().parent.parent / "raw_cache"

NOT_FOUND = frozenset({404})
# S3 answers 403, not 404, for a key that doesn't exist in a bucket you can't list.
S3_NOT_FOUND = frozenset({403, 404})


def not_found_for(url: str) -> frozenset[int]:
    return S3_NOT_FOUND if urlparse(url).netloc.endswith(".s3.amazonaws.com") else NOT_FOUND


class FetchError(RuntimeError):
    def __init__(self, url: str, status: int, body: str = "", blocked_by: str | None = None):
        host = urlparse(url).netloc
        if blocked_by:
            msg = (
                f"{host} refused the request ({status}, {blocked_by}). This is the site blocking "
                f"automated access, not a missing page. Nothing was cached. URL: {url}"
            )
        else:
            msg = f"{status} for {url}: {body[:200]}"
        super().__init__(msg)
        self.url, self.status, self.blocked_by = url, status, blocked_by


def detect_block(r: httpx.Response) -> str | None:
    """Recognize Cloudflare blocks and bot checks."""
    if r.status_code not in (403, 429, 503):
        return None
    if r.headers.get("cf-mitigated") == "challenge":
        return "Cloudflare bot check"
    body = r.text[:2000]
    if m := re.search(r"error code: (10\d\d)", body):
        return f"Cloudflare error {m.group(1)}"
    if "cloudflare" in r.headers.get("server", "").lower():
        return "Cloudflare"
    return None


class Fetcher:
    def __init__(
        self,
        min_interval: float = 1.0,
        cache_dir: Path = CACHE_DIR,
        timeout: float = 60,
        transport: httpx.BaseTransport | None = None,
    ):
        self.min_interval = min_interval
        self.cache_dir = cache_dir
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self._last: dict[str, float] = {}
        self.client = httpx.Client(
            headers={"User-Agent": USER_AGENT}, follow_redirects=True, timeout=timeout, transport=transport
        )

    def _paths(self, url: str) -> tuple[Path, Path]:
        h = hashlib.sha256(url.encode()).hexdigest()[:24]
        host = urlparse(url).netloc.replace(":", "_")
        d = self.cache_dir / host
        return d / f"{h}.bin", d / f"{h}.json"

    def cached(self, url: str) -> bool:
        return self._paths(url)[1].exists()

    def get(self, url: str, *, missing: Collection[int] = ()) -> bytes | None:
        """Body of a 200 response; None if the status is in `missing`; FetchError otherwise."""
        body_p, meta_p = self._paths(url)
        if meta_p.exists():
            meta = json.loads(meta_p.read_text())
            if meta.get("missing"):
                return None
            if meta.get("status") == 200 and body_p.exists():
                return body_p.read_bytes()
            # Anything else is a miss recorded by an older version, which also stored
            # 403 blocks as misses: fetch it again.

        host = urlparse(url).netloc
        wait = self._last.get(host, 0) + self.min_interval - time.monotonic()
        if wait > 0:
            time.sleep(wait)
        for attempt in range(4):
            try:
                r = self.client.get(url)
                break
            except httpx.TransportError:
                if attempt == 3:
                    raise
                time.sleep(2**attempt)
        self._last[host] = time.monotonic()

        blocked = detect_block(r)
        if blocked:
            raise FetchError(url, r.status_code, blocked_by=blocked)
        body_p.parent.mkdir(parents=True, exist_ok=True)
        if r.status_code in missing:
            meta_p.write_text(json.dumps({"url": url, "status": r.status_code, "missing": True}))
            return None
        if r.status_code != 200:
            raise FetchError(url, r.status_code, r.text)
        body_p.write_bytes(r.content)
        meta_p.write_text(
            json.dumps({"url": url, "status": 200, "content_type": r.headers.get("content-type")})
        )
        return r.content

    def get_text(self, url: str, **kw) -> str | None:
        b = self.get(url, **kw)
        return None if b is None else b.decode("utf-8", errors="replace")
