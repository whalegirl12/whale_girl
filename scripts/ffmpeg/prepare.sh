#!/usr/bin/env bash
# Windows 交叉编译与 Unix 原生构建共用源码校验和转码组件清单。
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCK="$ROOT/scripts/ffmpeg/source.lock.json"
SOURCE_ARCHIVE="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUTPUT_DIR="$2"
MAKE_BIN="${MAKE_BIN:-make}"
BUILD_JOBS="${FFMPEG_BUILD_JOBS:-4}"

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

PYTHON="${PYTHON:-python3}"
EXPECTED_VERSION="$("$PYTHON" - "$LOCK" "$SOURCE_ARCHIVE" <<'PY'
import hashlib, json, sys
from pathlib import Path

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
archive = Path(sys.argv[2])
if archive.stat().st_size != lock["size"] or hashlib.sha256(archive.read_bytes()).hexdigest() != lock["sha256"]:
    sys.exit("FFmpeg archive does not match source.lock.json")
print(lock["version"])
PY
)"

WORK="$(mktemp -d "$OUTPUT_DIR/build.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/out"
tar -xJf "$SOURCE_ARCHIVE" -C "$WORK/src"

SOURCE_DIR="$WORK/src/ffmpeg-$EXPECTED_VERSION"
RELEASE="$(tr -d '\r\n' < "$SOURCE_DIR/RELEASE")"
if [[ "$RELEASE" != "$EXPECTED_VERSION" ]]; then
  echo "FFmpeg RELEASE is '$RELEASE', expected '$EXPECTED_VERSION'" >&2
  exit 1
fi

PROFILE=(
  --enable-static
  --disable-shared
  --disable-gpl
  --disable-version3
  --disable-nonfree
  --disable-autodetect
  --disable-x86asm
  --disable-everything
  --disable-network
  --disable-avdevice
  --disable-doc
  --disable-debug
  --disable-ffplay
  --disable-ffprobe
  --enable-ffmpeg
  --enable-protocol=file
  --enable-demuxer=hevc
  --enable-parser=hevc
  --enable-decoder=hevc
  --enable-encoder=mjpeg
  --enable-muxer=image2
  --enable-swscale
  --enable-filter=scale,format
)
