'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(ROOT, relative), 'utf8');
test('Linux archives include their installers and CLI resolves symlinks', () => {
  for (const flavor of ['server', 'desktop']) {
    assert.ok(read(`installer/linux/build-${flavor}-package.sh`).includes(`package-payload.js" stage linux-${flavor}`));
  }
  assert.match(read('linux/bin/whale-linux'), /readlink -f/);
  const wrapper = read('linux/bin/whale-linux-service.in');
  assert.match(wrapper, /runuser -u/);
  assert.match(wrapper, /WHALE_CONFIG_HOME='@CONFIG_HOME@'/);
  assert.match(wrapper, /XDG_RUNTIME_DIR=\/run/);
  assert.match(read('installer/linux/server/install.sh'), /install -m 0755 "\$CLI_STAGE"/);
});

test('systemd service is single-process, private, and restart bounded', () => {
  const unit = read('linux/systemd/whale-girl.service.in');
  assert.match(unit, /ExecStart=.*bridge_linux\.supervisor/);
  assert.match(unit, /NoNewPrivileges=yes/);
  assert.match(unit, /PrivateTmp=yes/);
  assert.match(read('linux/systemd/whale-girl-user.service.in'), /PrivateTmp=no/);
  assert.match(unit, /StartLimitBurst=3/);
  assert.match(unit, /UMask=0077/);
});

test('Docker images require pinned WeChat package hashes', () => {
  for (const file of [
    'installer/linux/docker/Dockerfile.headless',
    'installer/linux/docker/Dockerfile.browser',
  ]) {
    const text = read(file);
    assert.match(text, /WECHAT_DEB_SHA256/);
    assert.match(text, /sha256sum -c -/);
    assert.doesNotMatch(text, /curl[^\n]*\|\s*sh/);
  }
});

test('Docker images install setpriv from util-linux', () => {
  for (const file of [
    'installer/linux/docker/Dockerfile.headless',
    'installer/linux/docker/Dockerfile.browser',
  ]) {
    const text = read(file);
    assert.match(text, /\butil-linux\b/);
    assert.doesNotMatch(text, /\bsetpriv\b/);
  }
});

test('Docker WeChat install includes ATK and the no-sandbox AppEx wrapper', () => {
  const wrapper = read('installer/linux/docker/wechat-appex-wrapper');
  assert.match(wrapper, /WeChatAppEx\.bin --no-sandbox/);
  for (const file of [
    'installer/linux/docker/Dockerfile.headless',
    'installer/linux/docker/Dockerfile.browser',
  ]) {
    const text = read(file);
    assert.match(text, /libatk1\.0-0t64/);
    assert.match(text, /libatk-bridge2\.0-0t64/);
    assert.match(text, /wechat-appex-wrapper/);
    assert.match(text, /WeChatAppEx\.bin/);
  }
});

test('Docker healthcheck and Web binding use the container runtime environment', () => {
  const healthcheck = read('installer/linux/docker/healthcheck.sh');
  assert.match(healthcheck, /XDG_RUNTIME_DIR=.*\/run\/whale-girl/);
  assert.match(healthcheck, /WHALE_CONFIG_HOME=.*\/config/);
  assert.match(healthcheck, /WHALE_DATA_HOME=.*\/data/);
  for (const file of [
    'installer/linux/docker/docker-compose.headless.yml',
    'installer/linux/docker/docker-compose.browser.yml',
  ]) {
    assert.match(read(file), /WHALE_CONSOLE_HOST:\s*"0\.0\.0\.0"/);
  }
});

test('Compose publishes management and desktop ports on loopback only', () => {
  for (const file of [
    'installer/linux/docker/docker-compose.headless.yml',
    'installer/linux/docker/docker-compose.browser.yml',
  ]) {
    const text = read(file);
    assert.match(text, /127\.0\.0\.1:/);
    assert.match(text, /stop_grace_period: 45s/);
    assert.doesNotMatch(text, /-\s*"[0-9]+:[0-9]+"/);
  }
});

test('Selkies attaches to the supervisor display instead of creating another session', () => {
  const start = read('installer/linux/selkies/start.sh');
  assert.match(start, /DISPLAY/);
  assert.doesNotMatch(start, /^\s*Xvfb\b/m);
  assert.match(start, /SELKIES_ENABLE_BASIC_AUTH=true/);
  assert.match(start, /exec selkies --addr=127\.0\.0\.1 --subfolder=console\/desktop/);
  assert.match(start, /--wm=false --desktop=false/);
  assert.doesNotMatch(start, /selkies-gstreamer/);
});

test('Docker keeps WeChat home in the data volume and supplies GDK introspection', () => {
  assert.match(read('installer/linux/docker/entrypoint.sh'), /export HOME="\$DATA_HOME"/);
  for (const flavor of ['headless', 'browser']) {
    assert.match(read(`installer/linux/docker/Dockerfile.${flavor}`), /gir1\.2-gtk-3\.0/);
  }
  assert.match(read('installer/linux/docker/Dockerfile.browser'), /base@sha256:[a-f0-9]{64}/);
});

test('all feature parity entries expose separate code and certification statuses', () => {
  const parity = JSON.parse(read('linux/feature-parity.json'));
  const allowed = new Set(Object.keys(parity.statusDefinitions));
  for (const feature of parity.features) {
    assert.ok(allowed.has(feature.linux), feature.id);
    assert.ok(allowed.has(feature.code), feature.id);
  }
});

test('native browser uses the supervisor to share private X11 and DBus', () => {
  const install = read('installer/linux/selkies/install.sh');
  assert.match(install, /WHALE_STREAM_MANAGER=supervisor/);
  assert.match(install, /whale-girl\.service\.d/);
  assert.doesNotMatch(install, /User=whale-girl/);
  assert.match(read('installer/linux/server/install.sh'), /gir1\.2-gtk-3\.0/);
});
