#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <--fetch|ffmpeg-9.1.tar.xz> <output-dir>" >&2
  exit 2
fi

if [[ $1 == --fetch ]]; then
  cache="${FFMPEG_SOURCE_DIR:-artifacts/ffmpeg-source}"
  "${PYTHON:-python3}" "$(dirname "$0")/fetch_source.py" --output-dir "$cache"
  set -- "$cache/ffmpeg-9.1.tar.xz" "$2"
fi
source "$(dirname "$0")/prepare.sh"
(
  cd "$SOURCE_DIR"
  ./configure "${PROFILE[@]}"
  "$MAKE_BIN" -j"$BUILD_JOBS" ffmpeg
)
# 先在临时目录验证实际产物，保留原有可用版本直到验证通过。
install -m 0755 "$SOURCE_DIR/ffmpeg" "$WORK/out/ffmpeg"
"$PYTHON" "$ROOT/scripts/ffmpeg/verify_runtime.py" --exe "$WORK/out/ffmpeg"
mv -f "$WORK/out/ffmpeg" "$OUTPUT_DIR/ffmpeg"
