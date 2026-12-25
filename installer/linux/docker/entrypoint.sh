#!/bin/sh
set -eu

PROFILE=${WHALE_LINUX_PROFILE:-server-headless}
case "$PROFILE" in
  server-headless|server-browser) ;;
  *) echo "Container profile must be server-headless or server-browser." >&2; exit 1 ;;
esac

CONFIG_HOME=${WHALE_CONFIG_HOME:-/config}
DATA_HOME=${WHALE_DATA_HOME:-/data}
RUNTIME_HOME=${XDG_RUNTIME_DIR:-/run/whale-girl}
export WHALE_CONFIG_HOME="$CONFIG_HOME" WHALE_DATA_HOME="$DATA_HOME"
export HOME="$DATA_HOME"
export XDG_RUNTIME_DIR="$RUNTIME_HOME"
install -d -m 0700 "$CONFIG_HOME" "$DATA_HOME" "$RUNTIME_HOME"

if [ "$(id -u)" -eq 0 ]; then
  PUID=${PUID:-1000}
  PGID=${PGID:-1000}
  for numeric_id in "$PUID" "$PGID"; do
    case "$numeric_id" in
      0*|*[!0-9]*)
        echo "PUID and PGID must be positive decimal IDs without leading zeros." >&2
        exit 1
        ;;
    esac
  done
  if ! getent group "$PGID" >/dev/null 2>&1; then groupadd -g "$PGID" whale; fi
  if ! getent passwd "$PUID" >/dev/null 2>&1; then
    useradd --uid "$PUID" --gid "$PGID" --home-dir "$DATA_HOME" --shell /bin/bash whale
  fi
  # Only mount roots are adjusted. Existing account/database trees are never
  # recursively rewritten by the container entrypoint.
  chown "$PUID:$PGID" "$CONFIG_HOME" "$DATA_HOME" "$RUNTIME_HOME"
  exec setpriv --reuid="$PUID" --regid="$PGID" --init-groups "$0" "$@"
fi

if [ ! -f "$CONFIG_HOME/config.json" ]; then
  python3 -B -m bridge_linux.cli init --profile "$PROFILE" --force >/dev/null
fi
exec python3 -B -m bridge_linux.supervisor
