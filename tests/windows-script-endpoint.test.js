'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { spawn, spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const scripts = path.join(root, 'scripts');
const isWindows = process.platform === 'win32';
const psNames = ['deploy.ps1', 'factory-reset.ps1', 'stop-all.ps1', 'smoke.ps1'];

function makeFixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-win-endpoint-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }));
  return dir;
}

function writeFile(file, text, bom = false) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, (bom ? '\uFEFF' : '') + text, 'utf8');
}

function copyScript(name, fixture) {
  const dest = path.join(fixture, 'scripts', name);
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.copyFileSync(path.join(scripts, name), dest);
  return dest;
}

function shortPathFor(dir) {
  const command = `(New-Object -ComObject Scripting.FileSystemObject).GetFolder('${dir.replace(/'/g, "''")}').ShortPath`;
  const out = spawnSync('powershell.exe', ['-NoProfile', '-Command', command], { encoding: 'utf8', windowsHide: true });
  return out.status === 0 && out.stdout.trim() ? out.stdout.trim() : dir;
}

function runProcess(command, args, options = {}) {
  const { timeout = 15000, ...spawnOptions } = options;
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
      ...spawnOptions,
    });
    let stdout = '';
    let stderr = '';
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      child.kill();
      reject(new Error(`${path.basename(command)} 超时 ${timeout}ms\n${stdout}${stderr}`));
    }, timeout);
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.once('error', (err) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(err);
    });
    child.once('close', (status, signal) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ status, signal, stdout, stderr });
    });
  });
}

function runPowerShell(file, args = [], options = {}) {
  const env = { ...(options.env || process.env) };
  delete env.PSModulePath;
  return runProcess('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', file, ...args], { ...options, env });
}

function runNode(file, args = [], options = {}) {
  return runProcess(process.execPath, [file, ...args], options);
}

function listen(handler) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(handler);
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolve({
      port: server.address().port,
      close: () => new Promise((done) => {
        server.close(done);
        server.closeAllConnections?.();
      }),
    }));
  });
}

function readBody(req) {
  return new Promise((resolve) => {
    const chunks = [];
    req.on('data', (chunk) => chunks.push(chunk));
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
  });
}

function sendJson(res, status, value) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Connection', 'close');
  res.end(JSON.stringify(value));
}

function waitForLine(child, prefix) {
  return new Promise((resolve, reject) => {
    let buffered = '';
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error(`等待 ${prefix} 超时：${buffered}`));
    }, 5000);
    const onData = (chunk) => {
      buffered += chunk.toString('utf8');
      for (const line of buffered.split(/\r?\n/)) {
        if (line.startsWith(prefix)) {
          cleanup();
          resolve(line);
          return;
        }
      }
    };
    const onError = (err) => {
      cleanup();
      reject(err);
    };
    const onExit = (code) => {
      cleanup();
      reject(new Error(`子进程提前退出 ${code}：${buffered}`));
    };
    function cleanup() {
      clearTimeout(timer);
      child.stdout.off('data', onData);
      child.off('error', onError);
      child.off('exit', onExit);
    }
    child.stdout.on('data', onData);
    child.once('error', onError);
    child.once('exit', onExit);
  });
}

function waitForExit(child, timeout = 5000) {
  if (child.exitCode !== null) return Promise.resolve(child.exitCode);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      child.off('exit', onExit);
      reject(new Error('等待子进程退出超时'));
    }, timeout);
    function onExit(code) {
      clearTimeout(timer);
      resolve(code);
    }
    child.once('exit', onExit);
  });
}

function fakeServiceSource(service) {
  return `'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const data = path.join(__dirname, 'data');
fs.mkdirSync(data, { recursive: true });
const server = http.createServer((req, res) => {
  req.resume();
  if (req.url === '/healthz') {
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({ ok: true, up: true, service: ${JSON.stringify(service)}, pid: process.pid }));
    return;
  }
  if (req.url === '/api/runtime/prepare-stop' && req.method === 'POST') {
    fs.writeFileSync(path.join(data, 'prepared.txt'), req.headers['x-bot-token'] || '');
    res.setHeader('Content-Type', 'application/json');
    res.end('{"ok":true}');
    return;
  }
  res.statusCode = 404;
  res.end();
});
fs.writeFileSync(path.join(data, '.data.lock'), JSON.stringify({
  version: 1,
  token: 'fixture-lock-token',
  pid: process.pid,
  startedAt: Date.now(),
  host: os.hostname(),
  purpose: 'server',
}));
server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  fs.writeFileSync(path.join(data, 'server-port.txt'), String(port));
  console.log('READY ' + port);
});
`;
}

function writeDataLock(fixture, pid) {
  writeFile(path.join(fixture, 'data', '.data.lock'), JSON.stringify({
    version: 1,
    token: 'fixture-lock-token',
    pid,
    startedAt: Date.now(),
    host: os.hostname(),
    purpose: 'server',
  }));
}

test('Windows 运维脚本语法、BOM 与地址发现约束', { timeout: 15000 }, async () => {
  for (const name of psNames) {
    const bytes = fs.readFileSync(path.join(scripts, name));
    assert.deepEqual([...bytes.subarray(0, 3)], [0xef, 0xbb, 0xbf], `${name} 必须保留 UTF-8 BOM`);
  }
  if (isWindows) {
    const files = psNames.map((name) => `'${path.join(scripts, name).replace(/'/g, "''")}'`).join(',');
    const command = `$files=@(${files}); foreach($f in $files){$tokens=$null;$errors=$null;[System.Management.Automation.Language.Parser]::ParseFile($f,[ref]$tokens,[ref]$errors)|Out-Null;if($errors.Count){$errors|ForEach-Object{Write-Error $_.Message};exit 1}}`;
    const env = { ...process.env };
    delete env.PSModulePath;
    const parsed = await runProcess('powershell.exe', ['-NoProfile', '-Command', command], { env, timeout: 10000 });
    assert.equal(parsed.status, 0, parsed.stdout + parsed.stderr);
  }
  const syntax = await runProcess(process.execPath, ['--check', path.join(scripts, 'mock-gateway.js')], { timeout: 10000 });
  assert.equal(syntax.status, 0, syntax.stdout + syntax.stderr);

  const deploy = fs.readFileSync(path.join(scripts, 'deploy.ps1'), 'utf8');
  const reset = fs.readFileSync(path.join(scripts, 'factory-reset.ps1'), 'utf8');
  const stopAll = fs.readFileSync(path.join(scripts, 'stop-all.ps1'), 'utf8');
  const smoke = fs.readFileSync(path.join(scripts, 'smoke.ps1'), 'utf8');
  const mock = fs.readFileSync(path.join(scripts, 'mock-gateway.js'), 'utf8');

  for (const [name, source] of [['deploy.ps1', deploy], ['factory-reset.ps1', reset]]) {
    assert.match(source, /data\\server-port\.txt/, `${name} 必须读取实际端口文件`);
    assert.match(source, /\/healthz/, `${name} 必须探测 /healthz`);
    assert.match(source, /service\s+-eq\s+'whale-girl'/, `${name} 必须校验 whale-girl 身份`);
  }
  assert.match(deploy, /-PassThru/, 'deploy 必须拿到新启动进程');
  assert.match(deploy, /-eq\s+\$startedPid/, 'deploy 必须比对本次启动进程 PID');
  assert.match(reset, /data\\\.data\.lock/, 'factory-reset 必须读取本次数据锁');
  assert.match(reset, /-eq\s+\$ownerPid/, 'factory-reset 必须比对数据锁 PID');
  assert.match(stopAll, /prepare-stop/);
  assert.match(stopAll, /GetFullPath\(\$arg\) -ieq \$entry/, '必须按完整入口路径核对进程归属');
  assert.match(stopAll, /\.data\.lock/);
  assert.match(stopAll, /\$serviceIds -notcontains \[int\]\$health\.pid/);
  assert.doesNotMatch(stopAll, /Get-NetTCPConnection|端口还在监听/);
  assert.match(smoke, /\[string\]\$BaseUrl\s*=\s*''/);
  assert.match(smoke, /data\\server-port\.txt/);
  assert.match(mock, /server-port\.txt/);
  assert.match(mock, /normalizePort\(opts\.port\)/);
  assert.match(mock, /\.data\.lock/);
  assert.match(mock, /\/healthz/);
});

test('deploy.ps1 只认本次启动进程的实际端口健康身份', { timeout: 30000 }, async (t) => {
  if (!isWindows) return t.skip('Windows PowerShell');
  const fixture = makeFixture(t);
  const sourceRoot = path.join(fixture, 'source');
  const target = path.join(fixture, 'target');
  const health = await listen((req, res) => {
    if (req.url === '/healthz') {
      sendJson(res, 200, { ok: true, up: true, service: 'whale-girl', pid: process.pid });
      return;
    }
    res.statusCode = 404;
    res.end();
  });
  t.after(() => health.close());

  const required = [
    'server.js', 'package.json', 'src/pipeline/chat.js', 'src/adapters/vision.js',
    'src/core/master.js', 'src/persona/index.js', 'src/app.js', 'bridge/engine.py',
    'scripts/tools/uia-diag.py', 'scripts/release-check.js',
  ];
  for (const rel of required) writeFile(path.join(sourceRoot, rel), `fixture:${rel}`);
  writeFile(path.join(sourceRoot, 'assets', 'stickers', 'manifest.json'), '{"files":[]}');
  fs.mkdirSync(path.join(sourceRoot, 'scripts'), { recursive: true });
  fs.copyFileSync(path.join(scripts, 'deploy.ps1'), path.join(sourceRoot, 'scripts', 'deploy.ps1'));
  writeFile(path.join(sourceRoot, 'scripts', 'stop-all.ps1'), "param([switch]$Quiet,[string]$AppRoot='')\nexit 0", true);
  writeFile(path.join(target, 'server.js'), 'fixture:target');
  writeFile(path.join(target, 'data', 'server-port.txt'), String(health.port));

  const harness = path.join(fixture, 'harness.ps1');
  writeFile(harness, String.raw`
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
function Start-Process { param([string]$FilePath, $ArgumentList, [string]$WorkingDirectory, [string]$WindowStyle, [switch]$PassThru) [pscustomobject]@{ Id = [int]$env:WHALE_TEST_STARTED_PID } }
function Start-Sleep { param([int]$Seconds = 0, [int]$Milliseconds = 0) }
& (Join-Path $PSScriptRoot 'source\scripts\deploy.ps1') -Target (Join-Path $PSScriptRoot 'target') -Restart
`, true);

  const matched = await runPowerShell(harness, [], {
    env: { ...process.env, WHALE_TEST_STARTED_PID: String(process.pid) },
  });
  assert.equal(matched.status, 0, matched.stdout + matched.stderr);
  assert.match(matched.stdout, /服务就绪/, matched.stdout + matched.stderr);
  assert.match(matched.stdout, new RegExp(`http://127\\.0\\.0\\.1:${health.port}`), matched.stdout + matched.stderr);
  assert.match(matched.stdout, /\/healthz/);
  assert.match(matched.stdout, new RegExp(`pid=${process.pid}`), matched.stdout + matched.stderr);

  const otherInstance = await runPowerShell(harness, [], {
    env: { ...process.env, WHALE_TEST_STARTED_PID: String(process.pid + 100000) },
  });
  assert.equal(otherInstance.status, 0, otherInstance.stdout + otherInstance.stderr);
  assert.doesNotMatch(otherInstance.stdout, /服务就绪/);
  assert.doesNotMatch(otherInstance.stdout, new RegExp(`http://127\\.0\\.0\\.1:${health.port}`));
  assert.doesNotMatch(otherInstance.stdout, new RegExp(`pid=${process.pid}`));
  assert.match(otherInstance.stdout, /服务未就绪/);
});

async function makeResetFixture(t, port) {
  const fixture = makeFixture(t);
  copyScript('factory-reset.ps1', fixture);
  writeFile(path.join(fixture, 'scripts', 'stop-all.ps1'), "param([switch]$Quiet,[string]$AppRoot='')\nexit 0", true);
  writeFile(path.join(fixture, 'config', 'config.example.json'), '{}');
  writeFile(path.join(fixture, 'config.json'), '{"fixture":true}');
  writeFile(path.join(fixture, 'data', 'keep.txt'), 'fixture');
  const harness = path.join(fixture, 'harness.ps1');
  writeFile(harness, String.raw`
function Start-Process {
  param([string]$FilePath, $ArgumentList, [string]$WorkingDirectory, [string]$WindowStyle)
  if (-not $WorkingDirectory) { $WorkingDirectory = (Get-Location).Path }
  $data = Join-Path $WorkingDirectory 'data'
  New-Item -ItemType Directory -Path $data -Force | Out-Null
  Set-Content -LiteralPath (Join-Path $data 'server-port.txt') -Value $env:WHALE_TEST_PORT -Encoding ASCII
  $owner = @{ version = 1; token = 'fixture-token'; pid = [int]$env:WHALE_TEST_LOCK_PID; startedAt = 1; host = [Environment]::MachineName; purpose = 'server' }
  [IO.File]::WriteAllText((Join-Path $data '.data.lock'), ($owner | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
}
function Start-Sleep { param([int]$Seconds = 0, [int]$Milliseconds = 0) }
& (Join-Path $PSScriptRoot 'scripts\factory-reset.ps1') -Yes
`, true);
  return { fixture, harness, port };
}

test('factory-reset.ps1 只认本次数据锁 PID 的实际端口健康身份', { timeout: 30000 }, async (t) => {
  if (!isWindows) return t.skip('Windows PowerShell');
  const health = await listen((req, res) => {
    if (req.url === '/healthz') {
      sendJson(res, 200, { ok: true, up: true, service: 'whale-girl', pid: process.pid });
      return;
    }
    res.statusCode = 404;
    res.end();
  });
  t.after(() => health.close());

  const matched = await makeResetFixture(t, health.port);
  const ok = await runPowerShell(matched.harness, [], {
    env: { ...process.env, WHALE_TEST_PORT: String(health.port), WHALE_TEST_LOCK_PID: String(process.pid) },
  });
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  assert.match(ok.stdout, /服务已就绪/, ok.stdout + ok.stderr);
  assert.match(ok.stdout, new RegExp(`:${health.port}`), ok.stdout + ok.stderr);

  const otherInstance = await makeResetFixture(t, health.port);
  const rejected = await runPowerShell(otherInstance.harness, [], {
    env: { ...process.env, WHALE_TEST_PORT: String(health.port), WHALE_TEST_LOCK_PID: String(process.pid + 100000) },
  });
  assert.equal(rejected.status, 0, rejected.stdout + rejected.stderr);
  assert.doesNotMatch(rejected.stdout, /服务已就绪/);
  assert.match(rejected.stdout, /服务未就绪/, rejected.stdout + rejected.stderr);
});

test('stop-all 桌面管道只接受原启动器的保存停止确认，不强杀或回退旧端口', { timeout: 45000 }, async t => {
  if (!isWindows) return t.skip('Windows PowerShell');
  // 模拟 CI 的混合路径：用户目录已缩短，安装目录仍为长名，脚本再由全短路径调用。
  const fixture = path.join(shortPathFor(makeFixture(t)), 'whale-desktop-long-folder');
  fs.mkdirSync(fixture);
  const stopAll = copyScript('stop-all.ps1', fixture);
  // 模拟 Windows 的短机器名与 Node 写入锁的完整 DNS 名不同。
  const script = fs.readFileSync(stopAll, 'utf8');
  fs.writeFileSync(stopAll, script.replaceAll('[Environment]::MachineName', "'fixture-short'"));
  const crypto = require('node:crypto');
  const key = crypto.randomBytes(32).toString('hex').toUpperCase();
  // 启动器可能从短路径启动，而 PowerShell 的 GetFullPath 会展开它。
  const alias = shortPathFor(fixture);
  const id = crypto.createHash('sha256').update(alias.toUpperCase()).digest('hex').toUpperCase();
  const env = { ...process.env, LOCALAPPDATA: fixture };
  const file = path.join(fixture, 'server.js');
  writeFile(file, "console.log('READY fixture');process.stdin.once('data', () => process.exit(0));");
  // 不把模拟服务的 cwd 放在待删除目录，避免 Windows 在失败用例清理时锁目录。
  const child = spawn(process.execPath, [file, '--desktop-pipe'], { windowsHide: true, stdio: 'pipe' });
  t.after(async () => {
    if (child.exitCode === null) {
      child.kill();
      await waitForExit(child, 3000).catch(() => {});
    }
  });
  await waitForLine(child, 'READY ');
  let accepted = false;
  const requests = [];
  const control = require('node:net').createServer(socket => {
    let data = '';
    socket.on('data', chunk => {
      data += chunk;
      if (!data.includes('\n')) return;
      if (!data.startsWith(key + ' ')) return socket.destroy();
      requests.push(JSON.parse(data.slice(key.length + 1)));
      if (accepted) child.stdin.write('shutdown\n');
      socket.end(JSON.stringify({ ok: accepted, pid: child.pid }));
    });
  });
  await new Promise(resolve => control.listen(0, '127.0.0.1', resolve));
  t.after(() => control.close());
  writeFile(path.join(fixture, 'WhaleGirlRemoteConsole', 'launcher-' + id + '.json'),
    JSON.stringify({ key, port: control.address().port }));
  const paused = path.join(fixture, 'data', 'PAUSED');
  const stop = () => runPowerShell(stopAll, ['-AppRoot', alias], { env, timeout: 16000 });
  writeDataLock(fixture, child.pid + 100000);
  const mismatch = await stop();
  assert.notEqual(mismatch.status, 0, mismatch.stdout + mismatch.stderr);
  assert.equal(requests.length, 0, '锁与进程不一致，不能请求启动器停机');
  assert.equal(fs.existsSync(paused), false);
  writeDataLock(fixture, child.pid);
  const lockPath = path.join(fixture, 'data', '.data.lock');
  const foreign = JSON.parse(fs.readFileSync(lockPath, 'utf8'));
  foreign.host += '-other';
  fs.writeFileSync(lockPath, JSON.stringify(foreign));
  assert.notEqual((await stop()).status, 0);
  assert.equal(requests.length, 0, '同前缀的其他主机不能请求停机');
  assert.equal(fs.existsSync(paused), false);
  writeDataLock(fixture, child.pid);
  const failed = await stop();
  assert.notEqual(failed.status, 0);
  assert.equal(failed.stdout.includes(key) || failed.stderr.includes(key), false);
  assert.equal(child.exitCode, null);
  assert.equal(fs.existsSync(paused), false);
  assert.deepEqual(requests, [{ action: 'stop-owned-kernel', payload: { pid: child.pid } }], failed.stdout);
  const fullId = crypto.createHash('sha256').update(fs.realpathSync.native(fixture).toUpperCase()).digest('hex').toUpperCase();
  if (fullId !== id) {
    const other = path.join(fixture, 'WhaleGirlRemoteConsole', 'launcher-' + fullId + '.json');
    writeFile(other, JSON.stringify({ key, port: control.address().port }));
    assert.notEqual((await stop()).status, 0);
    assert.equal(requests.length, 1, '启动器身份不唯一，不向任意一个发出停止请求');
    assert.equal(fs.existsSync(paused), false);
    fs.unlinkSync(other);
  }
  accepted = true;
  writeFile(path.join(fixture, 'data', 'server-port.txt'), '1');
  const stopped = await stop();
  assert.equal(stopped.status, 0, stopped.stdout + stopped.stderr);
  assert.equal(child.exitCode, 0);
  assert.equal(requests.length, 2);
  assert.equal(fs.existsSync(paused), true);
});

test('stop-all 保存本目录服务记忆，且不因无关端口误报', { timeout: 45000 }, async (t) => {
  if (!isWindows) return t.skip('Windows PowerShell');
  const fixture = makeFixture(t);
  const fixtureAlias = shortPathFor(fixture);
  const stopAll = copyScript('stop-all.ps1', fixture);
  writeFile(path.join(fixture, 'data', 'config.json'), JSON.stringify({
    gateway: { wechat: { inboundToken: 'fixture-token' } },
  }));
  writeFile(path.join(fixture, 'server.js'), fakeServiceSource('whale-girl'));
  const child = spawn(process.execPath, [path.join(fixtureAlias, 'server.js')], {
    cwd: fixtureAlias,
    windowsHide: true,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  await waitForLine(child, 'READY ');
  try {
    const portFile = path.join(fixture, 'data', 'server-port.txt');
    const paused = path.join(fixture, 'data', 'PAUSED');
    const savedPort = fs.readFileSync(portFile);
    fs.unlinkSync(portFile);
    writeDataLock(fixture, child.pid);
    const managed = await runPowerShell(stopAll, ['-AppRoot', fixture], { timeout: 20000 });
    assert.notEqual(managed.status, 0);
    assert.match(managed.stdout + managed.stderr, /请从启动器停止内核/);
    assert.equal(fs.existsSync(paused), false, '拒绝停止桌面内核时不能暂停桥接');
    assert.equal(child.exitCode, null);
    fs.writeFileSync(portFile, savedPort);
    writeDataLock(fixture, child.pid + 100000);
    const rejected = await runPowerShell(stopAll, ['-AppRoot', fixtureAlias], { timeout: 20000 });
    assert.notEqual(rejected.status, 0, rejected.stdout + rejected.stderr);
    assert.match(rejected.stdout + rejected.stderr, /无法确认本目录的数据锁身份/);
    assert.equal(child.exitCode, null, '数据锁身份不符时不应终止或保存');
    assert.equal(fs.existsSync(paused), false, '身份不符时不能暂停桥接');
    assert.equal(fs.existsSync(path.join(fixture, 'data', 'prepared.txt')), false);

    writeDataLock(fixture, child.pid);
    const first = await runPowerShell(stopAll, ['-AppRoot', fixtureAlias], { timeout: 20000 });
    assert.equal(first.status, 0, first.stdout + first.stderr);
    assert.match(first.stdout, /最新记忆已保存并备份/, first.stdout + first.stderr);
    assert.match(first.stdout, /已全部终止/, first.stdout + first.stderr);
    assert.equal(fs.existsSync(paused), true, '已通过保存检查才允许暂停');
    assert.equal(fs.readFileSync(path.join(fixture, 'data', 'prepared.txt'), 'utf8'), 'fixture-token');
    await waitForExit(child, 3000);
  } finally {
    if (child.exitCode === null) {
      child.kill();
      await waitForExit(child, 3000).catch(() => {});
    }
  }

  let unrelatedHits = 0;
  const unrelated = await listen((req, res) => {
    unrelatedHits++;
    res.statusCode = 404;
    res.end();
  });
  t.after(() => unrelated.close());
  writeFile(path.join(fixture, 'data', 'server-port.txt'), String(unrelated.port));
  const second = await runPowerShell(stopAll, ['-AppRoot', fixtureAlias], { timeout: 20000 });
  assert.equal(second.status, 0, second.stdout + second.stderr);
  assert.match(second.stdout, /没有在跑的东西/, second.stdout + second.stderr);
  assert.doesNotMatch(second.stdout + second.stderr, /端口还在监听|跳过其它程序占用/);
  assert.equal(unrelatedHits, 0, '没有本目录服务时不应请求端口文件中的无关服务');
});

test('smoke.ps1 只向身份一致的本目录内核发送请求，显式 BaseUrl 优先', { timeout: 45000 }, async t => {
  if (!isWindows) return t.skip('Windows PowerShell');
  const fixture = makeFixture(t);
  const smoke = copyScript('smoke.ps1', fixture);
  const { startServer } = require('../server');
  const app = await startServer({ root: fixture, env: { WHALE_LOG_FILE: '' }, port: 0 });
  try {
    assert.ok(app.runtime.llm.isMock);
    app.runtime.bot.mockChunkDelayMs = 0;
    const discovered = await runPowerShell(smoke, [], { timeout: 20000 });
    assert.equal(discovered.status, 0, discovered.stdout + discovered.stderr);
    assert.ok(discovered.stdout.includes(app.url));
    const hits = [];
    const other = await listen((req, res) => {
      hits.push(req.url);
      sendJson(res, 200, { ok: true, up: true, service: 'whale-girl', pid: process.pid + 1 });
    });
    t.after(() => other.close());
    writeFile(path.join(fixture, 'data', 'server-port.txt'), String(other.port));
    const rejected = await runPowerShell(smoke);
    assert.equal(rejected.status, 1);
    const chosen = await runPowerShell(smoke, ['-BaseUrl', app.url], { timeout: 20000 });
    assert.equal(chosen.status, 0, chosen.stdout + chosen.stderr);
    assert.deepEqual(hits, ['/healthz']);
  } finally {
    await app.close();
  }
});

test('mock-gateway.js 自动发现先核对本目录锁 PID 和服务，显式参数优先', { timeout: 30000 }, async (t) => {
  if (!isWindows) return t.skip('Windows PowerShell');
  const fixture = makeFixture(t);
  copyScript('mock-gateway.js', fixture);
  writeFile(path.join(fixture, 'src', 'infra', 'configPath.js'), fs.readFileSync(path.join(root, 'src', 'infra', 'configPath.js'), 'utf8'));
  writeFile(path.join(fixture, 'src', 'infra', 'platform.js'), fs.readFileSync(path.join(root, 'src', 'infra', 'platform.js'), 'utf8'));

  async function endpoint() {
    const state = { healthHits: 0, postHits: 0, tokens: [] };
    const item = await listen(async (req, res) => {
      await readBody(req);
      if (req.url === '/healthz') {
        state.healthHits++;
        sendJson(res, 200, { ok: true, up: true, service: 'whale-girl', pid: process.pid });
        return;
      }
      state.postHits++;
      state.tokens.push(req.headers['x-bot-token'] || '');
      sendJson(res, 200, { ok: true, action: 'ignore', reason: 'fixture' });
    });
    Object.assign(state, { port: item.port, close: item.close });
    return state;
  }
  const auto = await endpoint();
  const configured = await endpoint();
  const explicitUrl = await endpoint();
  for (const item of [auto, configured, explicitUrl]) t.after(() => item.close());

  writeFile(path.join(fixture, 'data', 'server-port.txt'), String(auto.port));
  writeFile(path.join(fixture, 'data', 'config.json'), JSON.stringify({
    server: { port: configured.port },
    gateway: { wechat: { enabled: true, inboundToken: 'fixture-token' } },
  }));
  writeDataLock(fixture, process.pid);
  const mock = path.join(fixture, 'scripts', 'mock-gateway.js');

  const discovered = await runNode(mock, ['--text=ping'], { cwd: fixture });
  assert.equal(discovered.status, 0, discovered.stdout + discovered.stderr);
  assert.ok(auto.healthHits >= 1);
  assert.equal(auto.postHits, 1, discovered.stdout + discovered.stderr);
  assert.equal(configured.postHits, 0, '端口文件应优先于 config.json');
  assert.equal(auto.tokens[0], 'fixture-token');

  auto.healthHits = 0;
  auto.postHits = 0;
  configured.postHits = 0;
  writeDataLock(fixture, process.pid + 100000);
  const rejected = await runNode(mock, ['--text=ping'], { cwd: fixture });
  assert.notEqual(rejected.status, 0, rejected.stdout + rejected.stderr);
  assert.match(rejected.stdout + rejected.stderr, /自动发现失败/);
  assert.ok(auto.healthHits >= 1, '自动发现必须先请求 /healthz 核对身份');
  assert.equal(auto.postHits, 0, '锁 PID 不符时不能发送 webhook');
  assert.equal(configured.postHits, 0);

  auto.postHits = 0;
  const pickedPort = await runNode(mock, ['--text=ping', `--port=${configured.port}`], { cwd: fixture });
  assert.equal(pickedPort.status, 0, pickedPort.stdout + pickedPort.stderr);
  assert.equal(configured.postHits, 1);
  assert.equal(auto.postHits, 0, '--port 应覆盖端口文件');

  configured.postHits = 0;
  auto.postHits = 0;
  const pickedUrl = await runNode(mock, ['--text=ping', `--url=http://127.0.0.1:${explicitUrl.port}`, `--port=${configured.port}`], { cwd: fixture });
  assert.equal(pickedUrl.status, 0, pickedUrl.stdout + pickedUrl.stderr);
  assert.equal(explicitUrl.postHits, 1);
  assert.equal(configured.postHits, 0, '--url 应覆盖 --port');
  assert.equal(auto.postHits, 0, '--url 应覆盖端口文件');
});
