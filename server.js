'use strict';

/**
 * 鲸鲸 HTTP 服务入口（薄层）：
 *   - 组装运行时（src/app.js）
 *   - 挂路由（src/http/routes）
 *   - 启动 / 自检 / CLI
 *
 * 业务逻辑分别在 src/core、src/pipeline、src/services、src/adapters、src/http 中。
 *
 * 用法：node server.js            启动
 *       node server.js --doctor   环境自检
 */
if (Number(process.versions.node.split('.')[0]) < 22) throw new Error('鲸鲸需要 Node.js >=22，当前为 ' + process.version);
const http = require('node:http');
const { once } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');

const { ensureConfigFile, loadConfig, resolveRuntime, maskKey, projectRoot } = require('./src/infra/config');
const { resolveRuntimePaths } = require('./src/infra/platform');
const { createRuntime, VERSION } = require('./src/app');
const { createRouter } = require('./src/http/routes');
const { json } = require('./src/http/util');
const { debugState, debugSessions } = require('./src/services/debug');
const { statusPayload, replyChannelLabel } = require('./src/services/status');
const { applySettings } = require('./src/services/settings');
const { prepareStop } = require('./src/services/prepareStop');
const probe = require('./src/infra/probe');
const { watchParentPipe } = require('./src/infra/parentGuard');
const { describeError } = require('./src/infra/errors');
const dataLock = require('./src/memory/dataLock');
const localIpc = require('./src/infra/localIpc');

// 探针：进程从 require 到现在的时间，用来算「启动到 listen」到底多久
const probeBootAt = probe.now();

// 数据目录锁的所有拒绝码（busy/recovering/guard_stale/guard_unknown/unknown/unavailable）
// 都走同一套人话提示；不要只列旧的三类，否则新守卫状态会掉进堆栈分支。
function isDataLockError(err) {
  return Boolean(err && typeof err.code === 'string' && err.code.startsWith('data_lock_'));
}

/* ------------------------------------------------------------------ */
/* 主处理函数                                                          */
/* ------------------------------------------------------------------ */

function createHandler(runtime, router = createRouter(runtime)) {
  const { logger } = runtime;
  return function handler(req, res) {
    const handleError = (err) => {
      logger.error('未捕获错误：' + (err && err.stack ? err.stack : err));
      try { json(res, 500, { ok: false, error: 'internal error' }); } catch { /* ignore */ }
    };
    try {
      return Promise.resolve(router.handle(req, res)).catch(handleError);
    } catch (err) {
      handleError(err);
      return Promise.resolve();
    }
  };
}

/* ------------------------------------------------------------------ */
/* 启动 / 停止                                                         */
/* ------------------------------------------------------------------ */

async function startServer({ root = projectRoot(), env = process.env, port, host, desktopFallback = false, desktopIpc = false } = {}) {
  if (desktopIpc && (port != null || host || desktopFallback)) throw new Error('本地 IPC 与端口参数不能同时使用');
  const session = desktopIpc ? localIpc.takeSession(env) : null;
  // 显式 HTTP 模式也不允许遗留的会话参数进入配置和插件子进程。
  delete env.WHALE_DESKTOP_PID;
  if (!session) {
    delete env.WHALE_DESKTOP_PIPE;
    delete env.WHALE_DESKTOP_KEY;
  }
  const runtimePaths = resolveRuntimePaths(root, env);
  // 与离线迁移共用同一把 data 目录排他锁：先拿到所有权，再 recoverRestore / 开 Store。
  // 这样「服务先起 / 迁移先跑」两个方向都靠原子锁排序，而不是读一下锁再各自开库。
  const dataDir = runtimePaths.dataDir;
  const lock = dataLock.acquire({ dataDir, purpose: 'server' });
  let lockReleased = false;
  const releaseLock = () => {
    if (lockReleased) return;
    const result = lock.releaseSync();
    if (!result || !['deleted', 'absent'].includes(result.status)) {
      const error = new Error('data lock release failed: ' + (result?.status || 'unknown'));
      error.code = result?.status || 'data_lock_release_unknown';
      if (result?.error) error.cause = result.error;
      throw error;
    }
    lockReleased = true;
    process.removeListener('exit', onExit);
  };
  function onExit() { lock.releaseSync(); }
  process.once('exit', onExit);

  let runtime;
  let server = null;
  let rawServerClose = null;
  let closePromise = null;
  const resourceDisposers = [];
  const registerResource = (name, dispose) => resourceDisposers.push({ name, dispose });
  const resourceFailure = (name, cause) => {
    const error = new Error(`resource teardown failed: ${name}`, { cause });
    error.resource = name;
    return error;
  };
  const teardown = () => {
    if (closePromise) return closePromise;
    closePromise = (async () => {
      const errors = [];
      const earlyDrains = resourceDisposers.filter(resource => resource.name === 'capabilities' || resource.name === 'scheduler');
      // 插件生命周期 stop 只能经仍开放的分发器投递。先同步发出 app.stop@1（invoke 在首个 await 前已占名额），
      // 再关闭准入并排空，否则 capabilities 先 close 会让停机通知全部被 capability_shutdown 拒绝。
      let lifecycleStop;
      if (runtime?.pluginLifecycle && typeof runtime.pluginLifecycle.stop === 'function') {
        try { lifecycleStop = Promise.resolve(runtime.pluginLifecycle.stop()); }
        catch (err) { lifecycleStop = Promise.reject(err); }
      } else {
        lifecycleStop = Promise.resolve();
      }
      // Invoke admission/scheduler shutdown synchronously before closing HTTP so
      // existing requests cannot enter new host work during the network drain.
      // closeAndDrain 只关新准入，已发出的 app.stop@1 会被等完（见下方 lifecycleStop）。
      const drainResultsPromise = Promise.allSettled(earlyDrains.map(resource => {
        try { return Promise.resolve(resource.dispose()); }
        catch (err) { return Promise.reject(err); }
      }));
      // Stop accepting/serving HTTP before releasing runtime resources. The raw
      // method is captured once so the public adapter cannot recurse here.
      if (server && rawServerClose && server.listening) {
        try { server.closeIdleConnections?.(); } catch (err) { errors.push(err); }
        const forceConnections = setTimeout(() => {
          try { server.closeAllConnections?.(); } catch { /* teardown continues */ }
        }, 300);
        forceConnections.unref?.();
        try {
          await new Promise((resolve, reject) => rawServerClose(err => err ? reject(err) : resolve()));
        } catch (err) { errors.push(err); }
        clearTimeout(forceConnections);
      }
      const drained = new Set(earlyDrains);
      const lifecycleResult = await lifecycleStop.then(
        () => ({ status: 'fulfilled' }),
        reason => ({ status: 'rejected', reason }),
      );
      if (lifecycleResult.status === 'rejected') errors.push(resourceFailure('pluginLifecycle', lifecycleResult.reason));
      const drainResults = await drainResultsPromise;
      drainResults.forEach((result, index) => {
        if (result.status === 'rejected') errors.push(resourceFailure(earlyDrains[index].name, result.reason));
      });
      const remaining = [...resourceDisposers].reverse().filter(resource => !drained.has(resource));
      for (const resource of remaining) {
        try {
          if (resource.name === 'store' && runtime?.store) await runtime.store.shutdown();
          else if (resource.name === 'moments' && runtime?.moments) await runtime.moments.close();
          else await resource.dispose();
        } catch (err) { errors.push(resourceFailure(resource.name, err)); }
      }
      try { releaseLock(); } catch (err) { errors.push(err); }
      if (errors.length) {
        const error = new AggregateError(errors, 'server teardown incomplete');
        try { runtime?.logger?.error?.('关闭过程中有资源失败：' + describeError(error)); } catch { /* logger may already be closed */ }
        throw error;
      }
    })();
    return closePromise;
  };
  try {
    runtime = createRuntime({ root, env, onResource: registerResource });
  } catch (err) {
    try { await teardown(); } catch (closeErr) {
      throw new AggregateError([err, closeErr], 'startup failed and teardown was incomplete', { cause: err });
    }
    throw err;
  }
  const { config, logger } = runtime;
  try {
  // config.json 解析不了时 loadConfig 只能退回默认值。这里必须大声说出来：
  // 否则用户看到的是「配置全变默认了」，而日志里一条解释都没有，
  // 同时设置接口会拒绝保存（见 configPatch），体感就是「怎么改都存不进去」。
  if (config.configError) {
    logger.error(
      `config.json 读不出来（${config.configError}），本次按内置默认值运行，设置也保存不进去。` +
      `先修好这个文件：${config.paths.configFile}`
    );
  }
  const handler = createHandler(runtime);
  server = http.createServer((req, res) => {
    if (session) {
      res.setHeader('Connection', 'close');
      if (!localIpc.authorize(req, session)) return json(res, 403, { ok: false, error: '本地会话无效' });
    }
    handler(req, res);
  });
  rawServerClose = server.close.bind(server);
  server.keepAliveTimeout = 5000;

  // 注意：port = 0 是「让系统分配随机端口」，不能被 || 吞掉
  const requestedPort = port !== undefined && port !== null ? Number(port) : Number(config.server.port);
  const listenPort = Number.isFinite(requestedPort) && requestedPort >= 0 && requestedPort <= 65535 ? requestedPort : 8787;
  let listenHost = host || config.server.host || '127.0.0.1';
  const loopback = new Set(['127.0.0.1', 'localhost', '::1']);
  if (!loopback.has(String(listenHost).toLowerCase()) && !(config.server && config.server.allowRemote)) {
    logger.warn(
      `server.host=${listenHost} 会把控制台暴露给局域网/公网，已强制改回 127.0.0.1。` +
        '确实要远程访问：在 config.json 设 server.allowRemote=true，并把 gateway.wechat.inboundToken 改成随机串。'
    );
    listenHost = '127.0.0.1';
  }
  const listen = async value => {
    server.listen(value, listenHost);
    await once(server, 'listening');
  };
  const portFile = path.join(config.paths.dataDir, 'server-port.txt');
  if (session) {
      if (config.server.allowRemote) throw new Error('启用远程访问时请使用 HTTP 模式');
      // 只在持有数据锁时清除上一次异常结束遗留的地址。
      try { fs.unlinkSync(portFile); } catch (error) { if (error.code !== 'ENOENT') throw error; }
      server.listen(session.path);
      await once(server, 'listening');
      localIpc.restrictSession(session, root);
  } else {
      await listen(listenPort).catch(async err => {
        // 仅桌面自管的本机服务允许回退。复用当前数据锁和服务，避免探测空闲端口的竞争窗口。
        if (!desktopFallback || port != null || !listenPort || listenHost !== '127.0.0.1'
            || config.server.allowRemote || err.syscall !== 'listen'
            || !['EACCES', 'EADDRINUSE'].includes(err.code)) throw err;
        logger.warn(startupError(err) + '。本次由系统分配本机端口，配置保持不变。');
        await listen(0);
      });
  }
  const actualPort = session ? null : server.address().port;
  runtime.listenPort = actualPort;
  const pluginHost = ['::', '::1'].includes(listenHost) ? '[::1]' : '127.0.0.1';
  runtime.pluginApiUrl = session ? '' : `http://${pluginHost}:${actualPort}`;
  if (session) {
    // 密钥只留在内核闭包。中继不能选择目标地址或将密钥提供给插件。
    runtime.pluginIpcRequest = ({ path, method, headers, timeout }, callback) => http.request({
      socketPath: session.path, path, method, timeout, agent: false,
      headers: { ...headers, 'x-whale-desktop-key': session.key },
    }, callback);
  }
  // 授权轮询同时更新定时项，避免停用或重签后沿用旧任务。
  // 插件运行中启用/更新后的 app.start@1 也在这同一个 reconcile 回调里补发，不另开定时器。
  const pluginStart = runtime.plugins.start(() => {
    try { runtime.pluginLifecycle?.sync(); } catch (err) {
      logger.warn('插件生命周期通知失败（不影响收发）：' + describeError(err));
    }
    try { runtime.capabilities?.reconcileTasks(runtime.scheduler); } catch (err) {
      logger.warn('插件定时任务登记失败（不影响收发）：' + describeError(err));
    }
  });
  if (pluginStart && (typeof pluginStart === 'object' || typeof pluginStart === 'function')
      && typeof pluginStart.then === 'function') await pluginStart;
  // 探针：listen 成功 = 内核第一次能被连上。这条数字直接对应「启动器 10 秒超时 / 积极拒绝」
  probe.emit(logger, 'info',
    `listen 就绪 ${session ? '本地 IPC' : '端口=' + actualPort} 启动到 listen=${probe.ms(probe.now() - probeBootAt)}ms`);
  // 图库维护（补内置目录 + 把旧分类/根目录散图并进「开心」）放在 listen 之后：
  // 以前它在 StickerService 构造函数里同步跑，245 张 611MB 要让内核 11 秒不监听，
  // 启动器 WaitForNodeAsync 10 秒到期 → 桥接压根没起来。
  setImmediate(() => {
    try { runtime.stickerService.startMaintenance(); } catch (err) {
      logger.warn('表情包图库维护没起来（不影响收发）：' + ((err && err.message) || err));
    }
  });
  // 持有数据目录锁时发布端口，避免启动器读到空文件或部分数字。
  if (!session) {
    const pendingPort = portFile + '.' + process.pid + '.tmp';
    try {
      fs.writeFileSync(pendingPort, String(actualPort), 'utf8');
      fs.renameSync(pendingPort, portFile);
    } catch (err) {
      try { fs.unlinkSync(pendingPort); } catch { /* 写盘失败时临时文件可能不存在 */ }
      logger.warn('无法发布实际端口，启动器和桥接可能无法连接：' + describeError(err));
    }
  }

  const url = session ? null : `http://${listenHost === '0.0.0.0' ? '127.0.0.1' : listenHost}:${actualPort}`;

  server.on('close', () => {
    try {
      if (!session && fs.readFileSync(portFile, 'utf8') === String(actualPort)) fs.unlinkSync(portFile);
    } catch (err) {
      if (err.code !== 'ENOENT') logger.warn('清理实际端口失败：' + describeError(err));
    }
  });
  const close = () => teardown();
  // Keep the Node callback shape while routing external close calls through the
  // same shared teardown transaction. Internal HTTP shutdown uses rawServerClose.
  server.close = (callback) => {
    const completion = teardown();
    if (typeof callback === 'function') completion.then(() => callback(), callback);
    else completion.catch(err => { try { runtime.logger.error('server.close 关闭失败：' + describeError(err)); } catch { /* closed logger */ } });
    return server;
  };
  return { server, runtime, port: actualPort, host: listenHost, url, close };
  } catch (err) {
    try { await teardown(); } catch (closeErr) {
      throw new AggregateError([err, closeErr], 'startup failed and teardown was incomplete', { cause: err });
    }
    throw err;
  }
}

/* ------------------------------------------------------------------ */
/* CLI                                                                 */
/* ------------------------------------------------------------------ */

function startupError(err) {
  if (err?.syscall === 'listen' && err.port == null && err.address) {
    return '本地 IPC 监听失败（' + (err.code || 'unknown') + '），请检查当前会话和目录权限。';
  }
  if (isDataLockError(err)) return '数据目录正忙：' + err.message;
  if (err?.syscall === 'listen' && ['EADDRINUSE', 'EACCES'].includes(err.code)) {
    const reason = err.code === 'EADDRINUSE'
      ? '已被占用，请检查其他实例或更换端口'
      : '被系统拒绝，请检查监听权限和 Windows TCP 排除范围';
    return `端口 ${err.port} ${reason}（${describeError(err)}）`;
  }
  return '启动失败：' + describeError(err);
}

function printBanner(runtime, url) {
  const { llm, config } = runtime;
  const lines = [
    '',
    '  🐋  鲸鲸 · 深海聊天机器人  ',
    `  版本：       v${runtime.version}`,
    '  ────────────────────────────────────────────',
    `  运行模式：   ${llm.isMock ? '演示模式（还没配置模型，用内置台词）' : `${llm.providerLabel} · ${llm.model}`}`,
    `  模型服务：   ${llm.providerLabel}${llm.needsKey ? (llm.apiKey ? '（Key 已配置）' : '（未填 Key）') : '（本地/免 Key）'}`,
    `  记忆文件：   ${config.paths.storeFile}`,
    `  回复发送：   ${replyChannelLabel(config)}`,
    ...(url ? [
      `  接入微信：   POST ${url}/webhook/wechat   （见 docs/接入微信.md）`,
      `  接入抖音：   POST ${url}/webhook/douyin   （见 docs/接入抖音.md）`,
    ] : ['  内核连接：   本地 IPC（未监听 TCP）']),
    `  拍一拍：     配置项 pat.replyChance / pat.backChance / pat.cooldownSec / pat.maxPerHour`,
    '  ────────────────────────────────────────────',
    '  按 Ctrl+C 停止',
    '',
  ];
  console.log(lines.join('\n'));
}

function runDoctor() {
  const root = projectRoot();
  ensureConfigFile(root);
  const config = loadConfig({ root });
  const rt = resolveRuntime(config);
  const checks = [];
  const push = (name, ok, detail) => checks.push({ name, ok, detail });

  push('Node 版本', parseInt(process.version.slice(1), 10) >= 22, process.version);
  // 「文件在」不够 —— 坏掉的 config.json 也存在，但所有配置都会退回默认值，
  // 启动器保存也会被拒。自检必须把它当失败报出来。
  push(
    'config.json',
    fs.existsSync(config.paths.configFile) && !config.configError,
    config.configError
      ? `解析失败：${config.configError}（${config.paths.configFile}）`
      : config.paths.configFile
  );
  push(
    '模型服务',
    !rt.mock || !rt.needsKey,
    `${rt.providerLabel} · ${rt.model}${rt.needsKey ? (rt.apiKey ? '（Key 已配置）' : '（未填 Key → 演示模式，可在设置里换免费模型）') : '（本地/免 Key，不需要 Key）'}`
  );
  push('API Key', Boolean(rt.apiKey) || !rt.needsKey, rt.apiKey ? maskKey(rt.apiKey) + '（来自设置/配置/环境变量）' : rt.needsKey ? '未配置' : '不需要');
  try {
    fs.mkdirSync(config.paths.dataDir, { recursive: true });
    const probe = path.join(config.paths.dataDir, '.write-test');
    fs.writeFileSync(probe, 'ok');
    fs.unlinkSync(probe);
    push('数据目录可写', true, config.paths.dataDir);
  } catch (err) {
    push('数据目录可写', false, err.message);
  }
  push('配置监听地址', true, `${config.server.host}:${config.server.port}（启动时会再确认）`);
  for (const [platform, gw] of Object.entries(config.gateway || {})) {
    push(
      `${platform} 网关`,
      Boolean(gw && gw.enabled),
      gw && gw.enabled ? (gw.outboundUrl ? `outbound: ${gw.outboundUrl}` : '已启用，但未配置 outboundUrl（只打印不发送）') : '未启用（可在 config.json 里开启）'
    );
  }
  console.log('\n🐋 鲸鲸 · 环境自检\n');
  for (const c of checks) console.log(`  ${c.ok ? '✅' : '⚠️ '} ${c.name.padEnd(12, ' ')} ${c.detail}`);
  console.log('\n提示：没有 Key 也能启动——启动器「设置」里可以选免费的智谱 GLM-4-Flash，或本地 Ollama，全程不花钱。\n');
  return checks.every((c) => c.ok);
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes('--doctor') || args.includes('doctor')) {
    runDoctor();
    process.exit(0);
  }
  if (args.includes('--debug-info')) {
    // 调试导出也会打开 Store；同样先拿所有权，避免和迁移/服务并发读写。
    let lock;
    try {
      lock = dataLock.acquire({ dataDir: resolveRuntimePaths(projectRoot()).dataDir, purpose: 'server' });
      const rt = createRuntime({});
      try {
        console.log(JSON.stringify({ state: debugState(rt), sessions: debugSessions(rt) }, null, 2));
      } finally {
        try { rt.store.close(); } catch { /* 退出前已尽力 */ }
      }
    } catch (err) {
      if (isDataLockError(err)) {
        console.error(`\n❌ 数据目录正忙：${err.message}\n`);
        process.exitCode = 1;
        return;
      }
      throw err;
    } finally {
      if (lock) lock.releaseSync();
    }
    process.exit(0);
  }
  const portArg = args.find((a) => /^--port=\d+$/.test(a));
  const port = portArg ? Number(portArg.split('=')[1]) : undefined;

  let instance;
  try {
    const desktopIpc = args.includes('--desktop-pipe') || args.includes('--desktop-ipc');
    if (desktopIpc && args.includes('--http')) throw new Error('不能同时指定本地 IPC 和 HTTP');
    instance = await startServer({
      port, desktopFallback: args.includes('--desktop-port-fallback'),
      desktopIpc,
    });
  } catch (err) {
    console.error('❌ ' + startupError(err));
    process.exit(1);
  }
  printBanner(instance.runtime, instance.url);
  instance.runtime.logger.info(`服务已启动 ${instance.url || '本地 IPC'}，模式=${instance.runtime.llm.isMock ? '演示' : '真实 API'}`);

  let stopping = false;
  let mustExit = false;
  const shutdown = async (allowRetry = false) => {
    // 保存过程中启动器也可能退出，此时不能留下孤儿内核。
    if (allowRetry !== true) mustExit = true;
    if (stopping) return;
    stopping = true;
    if (!await prepareStop(instance.runtime)) {
      if (!mustExit) {
        console.error('记忆保存或备份未完成，已取消停止。请检查磁盘空间和数据目录权限后重试。');
        stopping = false;
        return;
      }
      console.error('记忆保存或备份未完成，内核将随父进程或系统信号退出。');
    }
    console.log('\n🌊 鲸鲸要潜回深海了…');
    let exitCode = 0;
    try { await instance.close(); }
    catch (err) {
      exitCode = 1;
      try { instance.runtime.logger.error('服务关闭未完整：' + describeError(err)); } catch { /* logger may already be closed */ }
    }
    process.exit(exitCode);
  };
  // 启动器通过专属标准输入管道请求正常退出，无需暴露 HTTP 控制接口。
  if (process.env.WHALE_CONTROL_STDIN === '1') {
    const readline = require('node:readline');
    const control = readline.createInterface({ input: process.stdin });
    control.on('line', (line) => {
      if (line === 'shutdown') void shutdown(true);
    });
    // 启动器被强杀时不会发 shutdown，只剩管道关闭。必须把它当成父进程已死，
    // 否则内核会继续占着端口，下次启动就连接到这个孤儿实例。
    watchParentPipe(process.stdin, () => {
      console.log('\n启动器已退出，内核随之关闭。');
      void shutdown();
    });
  }
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

if (require.main === module) {
  main();
}

module.exports = { startServer, startupError, createRuntime, createHandler, statusPayload, applySettings, VERSION };
