#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this installer as root." >&2
  exit 1
fi

SOURCE_ROOT=${WHALE_SOURCE_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
INSTALL_ROOT=${WHALE_INSTALL_ROOT:-/opt/whale-girl}
PORT=${WHALE_STREAM_PORT:-3001}

if ! command -v selkies >/dev/null 2>&1; then
  echo "Install the Selkies binary and its dependencies before enabling browser mode." >&2
  exit 1
fi

install -d -m 0755 /etc/whale-girl
install -d -m 0755 "$INSTALL_ROOT/installer/linux/selkies"
SOURCE_START="$SOURCE_ROOT/installer/linux/selkies/start.sh"
INSTALLED_START="$INSTALL_ROOT/installer/linux/selkies/start.sh"
if [ "$SOURCE_START" -ef "$INSTALLED_START" ]; then
  chmod 0755 "$INSTALLED_START"
else
  install -m 0755 "$SOURCE_START" "$INSTALLED_START"
fi

# The same supervisor must own streaming to share PrivateTmp, X11 and D-Bus.
install -d -m 0755 /etc/systemd/system/whale-girl.service.d
printf '%s\n' '[Service]' \
  'Environment=WHALE_LINUX_PROFILE=server-browser' \
  'Environment=WHALE_LINUX_BROWSER_DESKTOP=1' \
  'Environment=WHALE_STREAM_MANAGER=supervisor' \
  "Environment=WHALE_STREAM_PORT=$PORT" \
  >/etc/systemd/system/whale-girl.service.d/selkies.conf
systemctl daemon-reload
echo "Configured Supervisor visual edition. Restart whale-girl.service and open WeChat inside the paired Web console."
