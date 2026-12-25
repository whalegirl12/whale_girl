#!/usr/bin/env python3
"""Fetch the locked FFmpeg source archive with bounded parallel Range requests."""

from __future__ import annotations

import argparse
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, wait
from dataclasses import dataclass
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time
from typing import Callable, Iterable
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


DEFAULT_JOBS = 32
DEFAULT_TIMEOUT = 60
DEFAULT_RETRIES = 4
CONTENT_RANGE_RE = re.compile(r"^bytes (\d+)-(\d+)/(\d+)$")
TRANSIENT_HTTP = {408, 425, 429, 500, 502, 503, 504}
USER_AGENT = "whale-ffmpeg-source/1"


class FetchError(RuntimeError):
    """Base error for a source download failure."""


class MirrorError(FetchError):
    """The current mirror could not provide a complete, valid archive."""


class IntegrityError(FetchError):
    """The downloaded bytes do not match the source lock."""


@dataclass(frozen=True)
class SourceSpec:
    version: str
    archive: str
    official_url: str
    mirrors: tuple[str, ...]
    size: int
    sha256: str

    @property
    def urls(self) -> tuple[str, ...]:
        ordered: list[str] = []
        for url in (*self.mirrors, self.official_url):
            if url and url not in ordered:
                ordered.append(url)
        return tuple(ordered)


def load_lock(path: Path) -> SourceSpec:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise FetchError(f"无法读取源码锁 {path}: {exc}") from exc
    try:
        version = str(data["version"])
        archive = str(data["archive"])
        official_url = str(data["official_url"])
        mirrors = tuple(str(url) for url in data.get("mirrors", []))
        size = int(data["size"])
        sha256 = str(data["sha256"]).lower()
    except (KeyError, TypeError, ValueError) as exc:
        raise FetchError(f"源码锁缺少必需字段: {path}") from exc
    if not re.fullmatch(r"[0-9a-f]{64}", sha256):
        raise FetchError(f"源码锁的 sha256 非法: {sha256!r}")
    if size <= 0:
        raise FetchError(f"源码锁的 size 非法: {size!r}")
    if Path(archive).name != archive:
        raise FetchError(f"源码锁的 archive 必须是纯文件名: {archive!r}")
    return SourceSpec(version, archive, official_url, mirrors, size, sha256)


def split_ranges(size: int, jobs: int) -> list[tuple[int, int]]:
    if size <= 0:
        raise ValueError("size must be positive")
    if jobs <= 0 or jobs > DEFAULT_JOBS:
        raise ValueError(f"jobs must be in 1..{DEFAULT_JOBS}")
    count = min(jobs, size)
    base, extra = divmod(size, count)
    ranges: list[tuple[int, int]] = []
    start = 0
    for index in range(count):
        length = base + (1 if index < extra else 0)
        end = start + length - 1
        ranges.append((start, end))
        start = end + 1
    return ranges


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def _retry_delay(value: str | None, attempt: int) -> float:
    if value:
        try:
            return max(0.0, float(value))
        except ValueError:
            pass
    return min(4.0, 0.5 * (2 ** (attempt - 1)))


def _raise_for_http(exc: HTTPError, attempt: int, sleep: Callable[[float], None]) -> None:
    if exc.code in TRANSIENT_HTTP:
        sleep(_retry_delay(exc.headers.get("Retry-After") if exc.headers else None, attempt))
        return
    raise MirrorError(f"HTTP {exc.code}") from exc


def _request_with_retry(
    opener: Callable[..., object],
    request: Request,
    *,
    timeout: int,
    retries: int,
    sleep: Callable[[float], None],
) -> object:
    for attempt in range(1, retries + 1):
        try:
            return opener(request, timeout=timeout)
        except HTTPError as exc:
            try:
                _raise_for_http(exc, attempt, sleep)
            except MirrorError:
                raise
            if attempt == retries:
                raise MirrorError(f"HTTP {exc.code}，重试耗尽") from exc
        except (URLError, TimeoutError, ConnectionError, OSError) as exc:
            if attempt == retries:
                raise MirrorError(f"网络失败，重试耗尽: {exc}") from exc
            sleep(_retry_delay(None, attempt))
    raise MirrorError("请求重试耗尽")


def _probe_mirror(
    url: str,
    expected_size: int,
    *,
    opener: Callable[..., object],
    timeout: int,
    retries: int,
    sleep: Callable[[float], None],
) -> None:
    request = Request(
        url,
        method="HEAD",
        headers={"Accept-Encoding": "identity", "User-Agent": USER_AGENT},
    )
    response = _request_with_retry(
        opener, request, timeout=timeout, retries=retries, sleep=sleep
    )
    with response:
        status = getattr(response, "status", response.getcode())
        if status != 200:
            raise MirrorError(f"HEAD 返回 HTTP {status}")
        raw_length = response.headers.get("Content-Length")
        if raw_length is None:
            raise MirrorError("HEAD 缺少 Content-Length")
        try:
            actual_size = int(raw_length)
        except ValueError as exc:
            raise MirrorError(f"HEAD 的 Content-Length 非法: {raw_length!r}") from exc
        if actual_size != expected_size:
            raise MirrorError(
                f"镜像长度 {actual_size} 与锁定长度 {expected_size} 不一致"
            )


def _fetch_range_once(
    url: str,
    start: int,
    end: int,
    total: int,
    *,
    opener: Callable[..., object],
    timeout: int,
) -> bytes:
    expected = end - start + 1
    request = Request(
        url,
        headers={
            "Range": f"bytes={start}-{end}",
            "Accept-Encoding": "identity",
            "User-Agent": USER_AGENT,
        },
    )
    response = opener(request, timeout=timeout)
    with response:
        status = getattr(response, "status", response.getcode())
        if status != 206:
            raise MirrorError(
                f"Range {start}-{end} 返回 HTTP {status}，镜像不支持可靠分片"
            )
        content_range = response.headers.get("Content-Range", "")
        match = CONTENT_RANGE_RE.fullmatch(content_range.strip())
        if not match:
            raise MirrorError(f"Range {start}-{end} 的 Content-Range 非法: {content_range!r}")
        got_start, got_end, got_total = (int(part) for part in match.groups())
        if (got_start, got_end, got_total) != (start, end, total):
            raise MirrorError(
                f"Range {start}-{end} 返回了 {content_range!r}，与请求不一致"
            )
        data = response.read()
        if len(data) != expected:
            raise MirrorError(
                f"Range {start}-{end} 长度 {len(data)}，应为 {expected}"
            )
        return data


def _fetch_range(
    url: str,
    start: int,
    end: int,
    total: int,
    *,
    opener: Callable[..., object],
    timeout: int,
    retries: int,
    sleep: Callable[[float], None],
) -> bytes:
    for attempt in range(1, retries + 1):
        try:
            return _fetch_range_once(
                url, start, end, total, opener=opener, timeout=timeout
            )
        except HTTPError as exc:
            if exc.code not in TRANSIENT_HTTP:
                raise MirrorError(f"Range {start}-{end} 返回 HTTP {exc.code}") from exc
            delay = _retry_delay(
                exc.headers.get("Retry-After") if exc.headers else None, attempt
            )
        except MirrorError:
            raise
        except (
            URLError,
            TimeoutError,
            ConnectionError,
            OSError,
            http.client.HTTPException,
        ):
            delay = _retry_delay(None, attempt)
        if attempt == retries:
            raise MirrorError(f"Range {start}-{end} 重试耗尽")
        sleep(delay)
    raise MirrorError(f"Range {start}-{end} 重试耗尽")


def _download_from_mirror(
    url: str,
    spec: SourceSpec,
    *,
    jobs: int,
    opener: Callable[..., object],
    timeout: int,
    retries: int,
    sleep: Callable[[float], None],
) -> bytes:
    _probe_mirror(
        url,
        spec.size,
        opener=opener,
        timeout=timeout,
        retries=retries,
        sleep=sleep,
    )
    ranges = split_ranges(spec.size, jobs)
    executor = ThreadPoolExecutor(max_workers=jobs, thread_name_prefix="ffmpeg-range")
    pending: dict[Future[bytes], tuple[int, int]] = {}
    results: dict[int, bytes] = {}
    try:
        for index, (start, end) in enumerate(ranges):
            future = executor.submit(
                _fetch_range,
                url,
                start,
                end,
                spec.size,
                opener=opener,
                timeout=timeout,
                retries=retries,
                sleep=sleep,
            )
            pending[future] = (index, start)
        while pending:
            done, _ = wait(pending, return_when=FIRST_COMPLETED)
            for future in done:
                index, _ = pending.pop(future)
                results[index] = future.result()
    except Exception:
        for future in pending:
            future.cancel()
        raise
    finally:
        executor.shutdown(wait=True, cancel_futures=True)

    body = bytearray(spec.size)
    for index, (start, end) in enumerate(ranges):
        data = results[index]
        if len(data) != end - start + 1:
            raise MirrorError(f"Range {start}-{end} 分片长度不一致")
        body[start : end + 1] = data
    return bytes(body)


def _write_atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    except Exception:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


def fetch_source(
    spec: SourceSpec,
    output_dir: Path,
    *,
    jobs: int = DEFAULT_JOBS,
    timeout: int = DEFAULT_TIMEOUT,
    retries: int = DEFAULT_RETRIES,
    opener: Callable[..., object] = urlopen,
    sleep: Callable[[float], None] = time.sleep,
) -> Path:
    if jobs != DEFAULT_JOBS and jobs > DEFAULT_JOBS:
        raise FetchError(f"并发数最高 {DEFAULT_JOBS}")
    output = output_dir / spec.archive
    if output.is_file() and output.stat().st_size == spec.size:
        if sha256_file(output) == spec.sha256:
            print(f"[ffmpeg-source] 命中已校验缓存 {output}")
            return output
        print(f"[ffmpeg-source] 丢弃损坏缓存 {output}")
    elif output.exists():
        print(f"[ffmpeg-source] 丢弃不完整缓存 {output}")

    errors: list[str] = []
    for url in spec.urls:
        print(f"[ffmpeg-source] {url}，{jobs} 路 Range")
        try:
            data = _download_from_mirror(
                url,
                spec,
                jobs=jobs,
                opener=opener,
                timeout=timeout,
                retries=retries,
                sleep=sleep,
            )
        except MirrorError as exc:
            errors.append(f"{url}: {exc}")
            print(f"[ffmpeg-source] 切换镜像：{exc}", file=sys.stderr)
            continue

        digest = hashlib.sha256(data).hexdigest()
        if digest != spec.sha256:
            message = f"{url}: SHA-256 {digest} 与锁定值不一致"
            errors.append(message)
            print(f"[ffmpeg-source] 拒绝下载：{message}", file=sys.stderr)
            continue
        _write_atomic(output, data)
        print(f"[ffmpeg-source] 已校验 {output} sha256={digest}")
        return output

    detail = "\n".join(f"  - {item}" for item in errors) or "  - 无可用镜像"
    raise IntegrityError(f"FFmpeg {spec.version} 源码下载失败\n{detail}")


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--lock",
        type=Path,
        default=Path(__file__).with_name("source.lock.json"),
        help="源码锁文件",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("artifacts") / "ffmpeg-source",
        help="下载目录",
    )
    parser.add_argument("--jobs", type=int, default=DEFAULT_JOBS)
    parser.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT)
    args = parser.parse_args(list(argv) if argv is not None else None)
    try:
        spec = load_lock(args.lock)
        fetch_source(
            spec,
            args.output_dir,
            jobs=args.jobs,
            timeout=args.timeout,
        )
    except FetchError as exc:
        print(f"[ffmpeg-source] 失败：{exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
