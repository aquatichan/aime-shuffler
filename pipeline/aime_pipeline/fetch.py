"""Polite, cached HTTP fetching.

Every response body is stored under raw_cache/ keyed by URL hash, so reruns never
hit the network again. Requests to the same host are spaced by `min_interval`.
"""

from __future__ import annotations

import hashlib
import json
import time
from pathlib import Path
from urllib.parse import urlparse

import httpx

USER_AGENT = "aime-shuffler-pipeline/0.1 (personal study tool; low request rate)"
CACHE_DIR = Path(__file__).resolve().parent.parent / "raw_cache"


class FetchError(RuntimeError):
    def __init__(self, url: str, status: int, body: str = ""):
        super().__init__(f"{status} for {url}: {body[:200]}")
        self.url, self.status = url, status


class Fetcher:
    def __init__(self, min_interval: float = 1.0, cache_dir: Path = CACHE_DIR, timeout: float = 60):
        self.min_interval = min_interval
        self.cache_dir = cache_dir
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self._last: dict[str, float] = {}
        self.client = httpx.Client(
            headers={"User-Agent": USER_AGENT}, follow_redirects=True, timeout=timeout
        )

    def _paths(self, url: str) -> tuple[Path, Path]:
        h = hashlib.sha256(url.encode()).hexdigest()[:24]
        host = urlparse(url).netloc.replace(":", "_")
        d = self.cache_dir / host
        return d / f"{h}.bin", d / f"{h}.json"

    def cached(self, url: str) -> bool:
        return self._paths(url)[1].exists()

    def get(self, url: str, *, allow_404: bool = False) -> bytes | None:
        body_p, meta_p = self._paths(url)
        if meta_p.exists():
            meta = json.loads(meta_p.read_text())
            if meta["status"] == 404:
                return None
            return body_p.read_bytes()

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
                time.sleep(2 ** attempt)
        self._last[host] = time.monotonic()

        body_p.parent.mkdir(parents=True, exist_ok=True)
        if r.status_code in (403, 404) and allow_404:
            # Remember misses (S3 answers 403 for missing keys) so discovery is cheap on rerun.
            meta_p.write_text(json.dumps({"url": url, "status": 404}))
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
