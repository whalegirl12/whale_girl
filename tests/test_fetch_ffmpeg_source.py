import contextlib
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "ffmpeg"))

import fetch_source as ffetch  # noqa: E402


class _RangeServer:
    def __init__(
        self,
        payload: bytes,
        *,
        corrupt_starts=(),
        throttle_once_starts=(),
        reject_range=False,
        delay=0.0,
    ):
        self.payload = payload
        self.corrupt_starts = set(corrupt_starts)
        self.throttle_once_starts = set(throttle_once_starts)
        self.reject_range = reject_range
        self.delay = delay
        self.lock = threading.Lock()
        self.active = 0
        self.max_active = 0
        self.gets = []
        self.heads = 0
        self.throttled = set()

    @contextlib.contextmanager
    def serve(self):
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, _fmt, *_args):
                return

            def do_HEAD(self):
                with outer.lock:
                    outer.heads += 1
                self.send_response(200)
                self.send_header("Content-Length", str(len(outer.payload)))
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()

            def do_GET(self):
                header = self.headers.get("Range", "")
                if not header.startswith("bytes=") or "-" not in header:
                    self.send_error(400)
                    return
                start_text, end_text = header[6:].split("-", 1)
                start, end = int(start_text), int(end_text)
                with outer.lock:
                    outer.gets.append((start, end))
                    outer.active += 1
                    outer.max_active = max(outer.max_active, outer.active)
                try:
                    if outer.delay:
                        time.sleep(outer.delay)
                    if outer.reject_range:
                        body = outer.payload
                        self.send_response(200)
                        self.send_header("Content-Length", str(len(body)))
                        self.end_headers()
                        self.wfile.write(body)
                        return
                    with outer.lock:
                        throttle = (
                            start in outer.throttle_once_starts
                            and start not in outer.throttled
                        )
                        if throttle:
                            outer.throttled.add(start)
                    if throttle:
                        self.send_response(429)
                        self.send_header("Retry-After", "0")
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    body = bytearray(outer.payload[start : end + 1])
                    if start in outer.corrupt_starts and body:
                        body[0] ^= 0xFF
                    self.send_response(206)
                    self.send_header(
                        "Content-Range", f"bytes {start}-{end}/{len(outer.payload)}"
                    )
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                finally:
                    with outer.lock:
                        outer.active -= 1

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        thread = threading.Thread(
            target=server.serve_forever,
            kwargs={"poll_interval": 0.02},
            daemon=True,
        )
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_address[1]}/ffmpeg.tar.xz"
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)


def _payload(size=128 * 1024):
    return bytes((index * 37 + 11) & 0xFF for index in range(size))


def _spec(payload, *urls):
    return ffetch.SourceSpec(
        version="9.1",
        archive="ffmpeg-9.1.tar.xz",
        official_url=urls[-1],
        mirrors=tuple(urls[:-1]),
        size=len(payload),
        sha256=hashlib.sha256(payload).hexdigest(),
    )


class FetchFfmpegSourceTests(unittest.TestCase):
    def test_lock_and_range_split_cover_exact_file(self):
        spec = ffetch.load_lock(ROOT / "scripts" / "ffmpeg" / "source.lock.json")
        self.assertEqual(spec.version, "9.1")
        self.assertEqual(spec.size, 12_557_532)
        self.assertEqual(
            spec.sha256,
            "1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433",
        )
        ranges = ffetch.split_ranges(spec.size, 32)
        self.assertEqual(len(ranges), 32)
        self.assertEqual(ranges[0][0], 0)
        self.assertEqual(ranges[-1][1], spec.size - 1)
        for left, right in zip(ranges, ranges[1:]):
            self.assertEqual(left[1] + 1, right[0])
        with self.assertRaises(ValueError):
            ffetch.split_ranges(spec.size, 33)

    def test_downloads_with_32_exact_ranges_and_verifies_hash(self):
        payload = _payload()
        server = _RangeServer(payload, delay=0.01)
        with server.serve() as url, tempfile.TemporaryDirectory() as temp:
            output = ffetch.fetch_source(_spec(payload, url), Path(temp), jobs=32)
            self.assertEqual(output.read_bytes(), payload)
            self.assertEqual(len(server.gets), 32)
            self.assertEqual(len(set(server.gets)), 32)
            self.assertGreaterEqual(server.max_active, 8)
            self.assertEqual(server.heads, 1)

    def test_hash_failure_discards_mirror_and_restarts_from_next_one(self):
        payload = _payload()
        corrupt = _RangeServer(payload, corrupt_starts={0})
        healthy = _RangeServer(payload)
        with corrupt.serve() as bad_url, healthy.serve() as good_url, tempfile.TemporaryDirectory() as temp:
            output = ffetch.fetch_source(
                _spec(payload, bad_url, good_url), Path(temp), jobs=32
            )
            self.assertEqual(output.read_bytes(), payload)
            self.assertEqual(len(corrupt.gets), 32)
            self.assertEqual(len(healthy.gets), 32)

    def test_retry_after_only_retries_the_affected_range(self):
        payload = _payload()
        ranges = ffetch.split_ranges(len(payload), 32)
        throttled_start = ranges[1][0]
        server = _RangeServer(payload, throttle_once_starts={throttled_start})
        sleeps = []
        with server.serve() as url, tempfile.TemporaryDirectory() as temp:
            output = ffetch.fetch_source(
                _spec(payload, url),
                Path(temp),
                jobs=32,
                sleep=sleeps.append,
            )
            self.assertEqual(output.read_bytes(), payload)
            self.assertEqual(sleeps, [0.0])
            self.assertEqual(server.gets.count(ranges[1]), 2)

    def test_rejects_mirror_that_ignores_range_requests(self):
        payload = _payload()
        server = _RangeServer(payload, reject_range=True)
        with server.serve() as url, tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "ffmpeg-9.1.tar.xz"
            with self.assertRaises(ffetch.IntegrityError):
                ffetch.fetch_source(_spec(payload, url), Path(temp), jobs=32)
            self.assertFalse(output.exists())

    def test_corrupt_mirror_never_leaves_unverified_file(self):
        payload = _payload()
        server = _RangeServer(payload, corrupt_starts={0})
        with server.serve() as url, tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "ffmpeg-9.1.tar.xz"
            with self.assertRaises(ffetch.IntegrityError):
                ffetch.fetch_source(_spec(payload, url), Path(temp), jobs=32)
            self.assertFalse(output.exists())

    def test_verified_cache_skips_network(self):
        payload = _payload()
        with tempfile.TemporaryDirectory() as temp:
            cached = Path(temp) / "ffmpeg-9.1.tar.xz"
            cached.write_bytes(payload)

            def no_network(*_args, **_kwargs):
                raise AssertionError("unexpected network request")

            result = ffetch.fetch_source(
                _spec(payload, "https://example.invalid/source"), Path(temp), opener=no_network
            )
            self.assertEqual(result, cached)


if __name__ == "__main__":
    unittest.main()
