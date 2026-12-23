'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const { pipedSpawnBlocked, SKIP_REASON } = require('./support/spawn-env');
const { checkRequest } = require('../src/http/security');
const { loadConfig, resolveRuntime, saveSettings } = require('../src/infra/config');

test('远程读取记忆和密钥必须鉴权，本机读取不受影响', () => {
  const runtime = { config: { server: { allowRemote: true }, gateway: { wechat: { inboundToken: 'test-private-token' } } }, logger: { warn() {} } };
  for (const pathname of ['/api/memory/export?secrets=1', '/api/settings', '/api/debug/sessions']) {
    const request = { socket: { remoteAddress: '192.168.1.9' }, headers: {} };
    assert.equal(checkRequest(runtime, request, { pathname, method: 'GET' }).status, 403);
    request.headers['x-bot-token'] = 'test-private-token';
    assert.equal(checkRequest(runtime, request, { pathname, method: 'GET' }), null);
    request.socket.remoteAddress = '127.0.0.1';
    request.headers = {};
    assert.equal(checkRequest(runtime, request, { pathname, method: 'GET' }), null);
  }
});

test('启动器异常退出（stdin 直接断开）时内核也要退出', { timeout: 20000 }, async (t) => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-parent-dead-'));
  const source = path.resolve(__dirname, '..');
  for (const name of ['src', 'assets', 'server.js', 'package.json'])
    fs.cpSync(path.join(source, name), path.join(root, name), { recursive: true });
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ server: { port: 0, openBrowser: false }, watchConfig: false, deepseek: { mock: true }, gateway: { wechat: { enabled: true, inboundToken: 'regression-bridge-token' } } }));
  const child = spawn(process.execPath, ['server.js', '--port=0', '--no-browser'], {
    cwd: root, env: { ...process.env, WHALE_CONTROL_STDIN: '1' }, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true,
  });
  let output = '';
  child.stdout.on('data', b => { output += b; });
  child.stderr.on('data', b => { output += b; });
  t.after(async () => {
    if (child.exitCode === null) {
      child.kill();
      await once(child, 'exit').catch(() => {});
    }
    for (let i = 0; i < 10; i += 1) {
      try {
        fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
        break;
      } catch (err) {
        if (i === 9) throw err;
        await new Promise((resolve) => setTimeout(resolve, 100));
      }
    }
  });
  const portFile = path.join(root, 'data', 'server-port.txt');
  for (let i = 0; i < 400 && !fs.existsSync(portFile); i++) {
    assert.equal(child.exitCode, null, output);
    await new Promise(r => setTimeout(r, 30));
  }
  assert.ok(fs.existsSync(portFile), output);
  // 启动器被强杀时不会先发 shutdown，管道只会关闭；内核必须把 EOF 当父进程已死。
  const exited = once(child, 'exit');
  child.stdin.end();
  const [code] = await exited;
  assert.equal(code, 0, output);
});

test('切换服务不回退旧配置密钥，切回后保留原凭据，清空后不复活', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-keys-fix-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ provider: 'deepseek', deepseek: { apiKey: 'sk-original-deepseek' } }));
  const cfg = loadConfig({ root, env: {} });
  assert.equal(resolveRuntime(cfg).apiKey, 'sk-original-deepseek');
  saveSettings(cfg, { provider: 'zhipu' });
  assert.equal(resolveRuntime(cfg).apiKey, '');
  saveSettings(cfg, { provider: 'deepseek' });
  assert.equal(resolveRuntime(cfg).apiKey, 'sk-original-deepseek');
  saveSettings(cfg, { apiKey: '' });
  assert.equal(resolveRuntime(cfg).apiKey, '');
});

test('停止准备等待记忆任务，超时或仍有未写入数据时不创建快照', async t => {
  const { prepareStop } = require('../src/services/prepareStop');
  const backup = require('../src/memory/backup');
  const events = [];
  const chat = { dirtySummary: false };
  let finish;
  const pending = new Promise(resolve => { finish = resolve; });
  const store = {
    drain: () => pending,
    flush: () => events.push('flush'),
    chatStore: { chats: new Map([['fixture', chat]]) },
  };
  t.mock.method(backup, 'writeSnapshot', (_config, reason) => { events.push(reason); });
  assert.equal(await prepareStop({ store }, 10), false);
  finish();
  await pending;
  assert.deepEqual(events, [], '超时后的任务不能异步补写快照');
  chat.dirtySummary = true;
  assert.equal(await prepareStop({ store }), false);
  assert.deepEqual(events, ['flush']);
  chat.dirtySummary = false;
  assert.equal(await prepareStop({ store }), true);
  assert.deepEqual(events, ['flush', 'flush', 'before-stop']);
});

test('启动器管道正常关闭内核并保存刚收到的会话', { timeout: 15000 }, async (t) => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-shutdown-fix-'));
  const source = path.resolve(__dirname, '..');
  for (const name of ['src', 'assets', 'server.js', 'package.json'])
    fs.cpSync(path.join(source, name), path.join(root, name), { recursive: true });
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ server: { port: 0, openBrowser: false }, watchConfig: false, deepseek: { mock: true }, gateway: { wechat: { enabled: true, inboundToken: 'regression-bridge-token' } } }));
  const child = spawn(process.execPath, ['server.js', '--port=0', '--no-browser'], {
    cwd: root, env: { ...process.env, WHALE_CONTROL_STDIN: '1' }, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true,
  });
  let output = '';
  child.stdout.on('data', b => { output += b; });
  child.stderr.on('data', b => { output += b; });
  t.after(async () => {
    if (child.exitCode === null) {
      child.kill();
      await once(child, 'exit').catch(() => {});
    }
    // Windows 上子进程退出后目录句柄可能晚一拍释放；直接 rm 会偶发 EPERM。
    for (let i = 0; i < 10; i += 1) {
      try {
        fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
        break;
      } catch (err) {
        if (i === 9) throw err;
        await new Promise((resolve) => setTimeout(resolve, 100));
      }
    }
  });
  const portFile = path.join(root, 'data', 'server-port.txt');
  for (let i = 0; i < 150 && !fs.existsSync(portFile); i++) {
    assert.equal(child.exitCode, null, output);
    await new Promise(r => setTimeout(r, 30));
  }
  assert.ok(fs.existsSync(portFile), output);
  const port = fs.readFileSync(portFile, 'utf8').trim();
  const response = await fetch(`http://127.0.0.1:${port}/api/chat`, { method: 'POST', headers: { 'content-type': 'application/json', 'x-bot-token': 'regression-bridge-token' }, body: JSON.stringify({ text: '你好', sessionId: 'shutdown-regression' }) });
  assert.equal(response.status, 200);
  await response.text();
  // 模拟备份目录不可写，普通停止须保留原进程、允许修好目录后重试。
  const backups = path.join(root, 'data', 'backups');
  if (fs.existsSync(backups)) fs.renameSync(backups, backups + '-original');
  fs.writeFileSync(backups, 'blocked');
  child.stdin.write('shutdown\n');
  for (let i = 0; i < 150 && !output.includes('已取消停止'); i++) {
    assert.equal(child.exitCode, null, output);
    await new Promise(r => setTimeout(r, 30));
  }
  assert.match(output, /已取消停止/);
  assert.equal(child.exitCode, null);
  fs.unlinkSync(backups);
  const exited = once(child, 'exit');
  child.stdin.write('shutdown\n');
  const [code] = await exited;
  assert.equal(code, 0, output);
  const snapshots = fs.readdirSync(backups).filter(name => name.endsWith('-before-stop.json'));
  assert.equal(snapshots.length, 1);
  const snapshot = fs.readFileSync(path.join(backups, snapshots[0]), 'utf8');
  assert.match(snapshot, /你好/);
  assert.doesNotMatch(snapshot, /regression-bridge-token/);
  const { Store } = require('../src/memory/store');
  const reopened = new Store({ file: path.join(root, 'data', 'store.json') });
  try { assert.ok(reopened.messages('web:u:shutdown-regression:private', 20).some(m => m.text === '你好')); }
  finally { reopened.close(); }
});


