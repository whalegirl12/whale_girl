#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
VERSION=$(node -p "require('$ROOT/scripts/platform-version').resolvePlatform('linux').version")
OUT=${WHALE_OUT_DIR:-$ROOT/artifacts/linux}
NAME="whale-linux-server-$VERSION"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$OUT"
node "$ROOT/scripts/package-payload.js" stage linux-server "$STAGE/$NAME" "$ROOT"
node "$ROOT/scripts/platform-version.js" linux --stage "$STAGE/$NAME/package.json"
find "$STAGE/$NAME" -type d -name __pycache__ -prune -exec rm -rf {} +
sh "$ROOT/installer/linux/archive-pair.sh" "$STAGE" "$OUT" "$NAME"
