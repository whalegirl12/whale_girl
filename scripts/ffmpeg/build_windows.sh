#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <ffmpeg-9.1.tar.xz> <output-dir>" >&2
  exit 2
fi

PYTHON="${PYTHON:-python}"
source "$(dirname "$0")/prepare.sh"
PREFIX="x86_64-w64-mingw32-"
VERIFY="$ROOT/scripts/ffmpeg/verify_windows_exe.py"

CONFIGURE_ARGS=(
  --target-os=mingw32
  --arch=x86_64
  "--cross-prefix=$PREFIX"
  "${PROFILE[@]}"
  --extra-ldflags=-static
)

printf '%s\n' "${CONFIGURE_ARGS[@]}" > "$OUTPUT_DIR/configure-args.txt"

(
  cd "$SOURCE_DIR"
  ./configure "${CONFIGURE_ARGS[@]}"
  "$MAKE_BIN" -j"$BUILD_JOBS" ffmpeg.exe
  "${PREFIX}strip" --strip-all ffmpeg.exe
)

cp "$SOURCE_DIR/ffmpeg.exe" "$WORK/out/ffmpeg.exe"
"$PYTHON" "$VERIFY" \
  --exe "$WORK/out/ffmpeg.exe" \
  --machine x64 \
  --system-dlls-only \
  --json > "$WORK/out/pe.json"

TOOLCHAIN="$("${PREFIX}gcc" --version | head -n 1)"
"$PYTHON" - "$LOCK" "$WORK/out" "$OUTPUT_DIR" "$TOOLCHAIN" "$BUILD_JOBS" <<'PY'
import hashlib
import json
from pathlib import Path
import shutil
import sys

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
work = Path(sys.argv[2])
output = Path(sys.argv[3])
toolchain = sys.argv[4]
build_jobs = int(sys.argv[5])

exe = work / "ffmpeg.exe"
pe = json.loads((work / "pe.json").read_text(encoding="utf-8"))
configure_args = [
    line for line in (output / "configure-args.txt").read_text(encoding="utf-8").splitlines()
    if line
]
record = {
    "schema": 1,
    "version": lock["version"],
    "source": {
        "archive": lock["archive"],
        "official_url": lock["official_url"],
        "size": lock["size"],
        "sha256": lock["sha256"],
        "license": lock["license"],
    },
    "configureArgs": configure_args,
    "toolchain": toolchain,
    "buildJobs": build_jobs,
    "executable": {
        "file": "ffmpeg.exe",
        "size": exe.stat().st_size,
        "sha256": hashlib.sha256(exe.read_bytes()).hexdigest(),
        "machine": pe["machine"],
        "imports": pe["imports"],
    },
}
shutil.copy2(exe, output / "ffmpeg.exe")
(output / "build-info.json").write_text(
    json.dumps(record, ensure_ascii=False, indent=2) + "\n",
    encoding="utf-8",
)
print(
    f"[ffmpeg-build] FFmpeg {record['version']} "
    f"{record['executable']['size']} bytes "
    f"sha256={record['executable']['sha256']}"
)
PY
