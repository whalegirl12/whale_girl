#!/usr/bin/env bash
set -euo pipefail
if [ "$GITHUB_REF_TYPE" = tag ]; then node scripts/platform-version.js docker --tag "$GITHUB_REF_NAME"; fi
version=$(node -p "require('./scripts/platform-version').resolvePlatform('docker').version")
registry=ghcr.io/whalegirl12/whale_girl
for edition in browser headless; do
  image="$registry:$edition-$version"
  WHALE_EDITION="$edition" WHALE_IMAGE="$image" docker compose build whale-girl
  docker run --rm --network none --entrypoint sh "$image" -ec '
    test "$(node -v)" = v24.24.0
    node -e "process.exit(require(\"./package.json\").version === process.argv[1] ? 0 : 1)" "$1"
    test -x /opt/wechat/wechat
    test -x /usr/local/bin/whale-linux
    ./runtime/ffmpeg/bin/ffmpeg -version | grep -q "^ffmpeg version 9\.1 "
    ffprobe -version >/dev/null
    /usr/bin/python3 -B -c "import gi, cryptography"
    test -f docs/linux-deployment.md
    test ! -e docs/CHANGELOG.md
    test ! -e docs/插件免责声明.md
    test ! -d bridge
    test ! -d vendor
  ' sh "$version"
done
refs=-
if [ "$PUBLISH_IMAGES" = true ] && [ "$GITHUB_REF_TYPE" = tag ]; then
  export DOCKER_CONFIG="$(mktemp -d)"
  trap 'rm -rf "$DOCKER_CONFIG"' EXIT
  echo "$GH_TOKEN" | docker login ghcr.io -u "$GITHUB_ACTOR" --password-stdin
  refs=refs.json
  echo '{}' > refs.json
  for edition in browser headless; do
    image="$registry:$edition-$version"
    docker push "$image" | tee push.log
    digest=$(awk '/digest: sha256:/ {print $3}' push.log)
    [[ "$digest" =~ ^sha256:[a-f0-9]{64}$ ]]
    jq --arg key "$edition" --arg ref "$image@$digest" '.[$key]=$ref' refs.json > refs.tmp
    mv refs.tmp refs.json
    sleep 1
  done
  docker logout ghcr.io
  for edition in browser headless; do
    docker pull "$(jq -er ".$edition" refs.json)"
  done
fi
gh api --paginate --slurp 'repos/whalegirl12/whale_girl/releases?per_page=100' > history.json || echo '[]' > history.json
node scripts/build-docker-bundles.js artifacts/docker "$refs" history.json
cd artifacts/docker
sha256sum -c SHA256SUMS.txt
tar xzf "whale-docker-$version.tar.gz"
cd "whale-docker-$version"
for edition in browser headless; do
  WHALE_EDITION="$edition" docker compose config --format json | jq -e '.services["whale-girl"].build == null'
done
