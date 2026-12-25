'use strict';

// X-04：远程控制台直连内核分支只走本机回环，不携带也不应要求 x-bot-token；
// 内核仍返回 401/403 时要把原因透出来，不能只给一句无解的 502。
const assert = require('node:assert/strict');
const { once } = require('node:events');
const http = require('node:http');
const { randomBytes } = require('node:crypto');
const { test } = require('node:test');
const { createConsole } = require('../tools/remote-console/server');

async function start(server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return 'http://127.0.0.1:' + server.address().port;
}

function stop(server) {
  return new Promise((resolve, reject) => {
    server.close((error) => error ? reject(error) : resolve());
    server.closeAllConnections();
  });
}

test('远程控制台直连内核只发往回环，并透出内核 403 的原因', async (t) => {
  const token = randomBytes(24).toString('hex');
  let mode = 'json';
  const seen = [];
  const upstream = http.createServer((req, res) => {
    seen.push({ host: req.headers.host, token: req.headers['x-bot-token'], url: req.url });
    if (mode === 'json') {
      res.writeHead(403, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: '远程调用被拒绝：请在运行本程序的电脑上操作' }));
      return;
    }
    res.writeHead(403, { 'Content-Type': 'text/plain' });
    res.end('forbidden');
  });
  await start(upstream);
  t.after(() => upstream.listening && stop(upstream));

  const consoleServer = createConsole({ token, whalePort: upstream.address().port });
  const consoleUrl = await start(consoleServer);
  t.after(() => stop(consoleServer));
  const headers = { Authorization: 'Bearer ' + token };

  const first = await fetch(consoleUrl + '/console/status', { headers });
  assert.equal(first.status, 502);
  const firstBody = await first.json();
  assert.match(firstBody.error, /鲸鲸内核拒绝了这次读取/);
  assert.match(firstBody.error, /远程调用被拒绝/);
  assert.equal(seen.at(-1).host, '127.0.0.1:' + upstream.address().port);
  assert.equal(seen.at(-1).token, undefined);
  assert.equal(seen.at(-1).url, '/api/status');

  mode = 'text';
  const second = await fetch(consoleUrl + '/console/status', { headers });
  assert.equal(second.status, 502);
  const secondBody = await second.json();
  assert.match(secondBody.error, /只通过本机回环（127\.0\.0\.1）访问鲸鲸内核/);
  assert.match(secondBody.error, /不支持直连远程内核/);
});
