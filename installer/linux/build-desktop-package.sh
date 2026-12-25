#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
VERSION=$(node -p "require('$ROOT/scripts/platform-version').resolvePlatform('linux').version")
OUT=${WHALE_OUT_DIR:-$ROOT/artifacts/linux}
BUNDLE="$ROOT/launcher_flutter/build/linux/x64/release/bundle"
NAME="whale-linux-desktop-$VERSION"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

if [ ! -d "$BUNDLE" ]; then
  echo "Flutter Linux bundle is missing. Run: (cd launcher_flutter && flutter build linux --release)" >&2
  exit 1
fi
mkdir -p "$OUT"
node "$ROOT/scripts/package-payload.js" stage linux-desktop "$STAGE/$NAME" "$ROOT"
mkdir -p "$STAGE/$NAME/launcher_flutter/build/linux/x64/release"
cp -a "$BUNDLE" "$STAGE/$NAME/launcher_flutter/build/linux/x64/release/"
node "$ROOT/scripts/platform-version.js" linux --stage "$STAGE/$NAME/package.json"
find "$STAGE/$NAME" -type d -name __pycache__ -prune -exec rm -rf {} +
sh "$ROOT/installer/linux/archive-pair.sh" "$STAGE" "$OUT" "$NAME"
