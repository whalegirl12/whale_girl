"""Bundle a docker save archive of whale-girl:browser-local for offline installation."""
import hashlib
from pathlib import Path
import shutil
import sys
import tarfile
import json

HEADER = """#!/bin/sh
set -eu
umask 077
[ "$(uname -sm)" = "Linux x86_64" ] || { echo '需要 x86_64 Linux'; exit 1; }
docker compose version >/dev/null || { echo '请先安装 Docker 和 Compose v2'; exit 1; }
docker info >/dev/null || { echo '请启动 Docker 并确认当前用户有访问权限'; exit 1; }
base="${WHALE_INSTALL_DIR:-$HOME/.local/share/whale-linux}"
mkdir -p "$base"
compose() { docker compose -p whale-linux -f "$base/compose.yaml" "$@"; }
offset=$(awk '/^__WHALE_IMAGE__$/ {print NR+1; exit}' "$0")
payload() { tail -n +"$offset" "$0"; }
echo '正在校验鲸鲸离线镜像…'
[ "$(payload | sha256sum | cut -d ' ' -f 1)" = '@HASH@' ] || { echo '安装包不完整，请重新复制'; exit 1; }
payload | docker load
cat > "$base/compose.yaml.tmp" <<'COMPOSE'
@COMPOSE@
COMPOSE
mv "$base/compose.yaml.tmp" "$base/compose.yaml"
compose up -d --no-build --pull never --wait --wait-timeout 240
printf '鲸鲸控制台 http://%s/\n' "$(compose port whale-girl 8788)"
echo '复制下方 pairingKey 进行配对。请保管好密钥。'
compose exec -T whale-girl whale-linux pairing
echo '进入微信与登录，打开微信画面并扫码，再配置模型与聊天对象。'
exit 0
__WHALE_IMAGE__
"""


def bundle(archive, output):
    compose = Path(__file__).with_name("docker-compose.browser.yml").read_text(encoding="utf8")
    compose = compose[:compose.index("    build:")] + "    image: whale-girl:browser-local\n" + compose[compose.index("    platform:"):]
    with tarfile.open(archive) as image:
        manifest = json.load(image.extractfile("manifest.json"))
        if not any("whale-girl:browser-local" in (entry.get("RepoTags") or []) for entry in manifest):
            raise ValueError("expected whale-girl:browser-local")
    with archive.open("rb") as src:
        digest = hashlib.file_digest(src, "sha256").hexdigest()
        src.seek(0)
        with output.open("xb") as dst:
            dst.write(HEADER.replace("@COMPOSE@", compose.rstrip()).replace("@HASH@", digest).encode())
            shutil.copyfileobj(src, dst, 1024 * 1024)
    output.chmod(0o755)


if __name__ == "__main__":
    bundle(Path(sys.argv[1]), Path(sys.argv[2]))
