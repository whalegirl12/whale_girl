'use strict';

const http = require('node:http');
const { capturePluginAuthorization, isPluginTaskAuthorized } = require('./pluginTaskAuthorization');

const failure = code => Object.assign(new Error(code), { code });
const allowedBind = value => value === '127.0.0.1' || value === '0.0.0.0' || value === '::1';
const loopback = value => value === '127.0.0.1' || value === '::1' || value === 'localhost';

function relayPath(requestUrl) {
  const raw = String(requestUrl);
  if (!raw.startsWith('/api/') || raw.startsWith('//'))
    throw failure('plugin_relay_path_invalid');
  let incoming;
  try {
    incoming = new URL(raw, 'http://relay.invalid');
  } catch {
    throw failure('plugin_relay_upstream_invalid');
  }
  let decodedPath;
  try { decodedPath = decodeURIComponent(incoming.pathname); }
  catch { throw failure('plugin_relay_path_invalid'); }
  if (!decodedPath.startsWith('/api/') || decodedPath.includes('\\') || decodedPath.includes('\0'))
    throw failure('plugin_relay_path_invalid');
  return incoming.pathname + incoming.search;
}

function relayTarget(base, requestUrl) {
  let baseUrl;
  try {
    baseUrl = new URL(base);
  } catch {
    throw failure('plugin_relay_upstream_invalid');
  }
  if (baseUrl.protocol !== 'http:' || baseUrl.username || baseUrl.password
    || !loopback(baseUrl.hostname) || baseUrl.pathname !== '/' || baseUrl.search || baseUrl.hash) {
    throw failure('plugin_relay_upstream_invalid');
  }
  return {
    hostname: baseUrl.hostname,
    port: baseUrl.port || '80',
    path: relayPath(requestUrl),
  };
}

class PluginRelayManager {
  constructor(runtime) {
    this.runtime = runtime;
    this.servers = new Map();
    this.pendingStarts = new Set();
    this._stopPromise = null;
    this.closed = false;
    this.timer = setInterval(() => this.reconcile(), 1000);
    this.timer.unref?.();
  }

  token() {
    return String(this.runtime.gateways?.get?.('wechat')?.options?.inboundToken || '');
  }

  owned(plugin) {
    const authorization = capturePluginAuthorization(plugin);
    if (!isPluginTaskAuthorized(this.runtime.plugins, {
      ...authorization, pluginCall: 'relay.start@1',
    }, 'relay.start@1')) throw failure('grant_revoked');
    return authorization;
  }

  view(entry) {
    return {
      listening: Boolean(entry?.server?.listening), bind: entry?.bind || '', port: entry?.port || 0,
    };
  }

  async start(input, plugin) {
    if (this.closed) throw failure('capability_shutdown');
    const owner = this.owned(plugin);
    const bind = String(input?.bind || '127.0.0.1').trim();
    const port = Number(input?.port);
    if (!allowedBind(bind) || !Number.isInteger(port) || port < 0 || port > 65535) {
      throw failure('invalid_host_capability_input');
    }
    const existing = this.servers.get(owner.pluginId);
    if (existing && existing.bind === bind && existing.port === port) return this.view(existing);
    if (existing) await this.stop(plugin);

    const entry = { ...owner, pluginCall: 'relay.start@1', bind, port, sockets: new Set() };
    const server = http.createServer((req, res) => { void this.handle(entry, req, res); });
    server.on('connection', socket => {
      entry.sockets.add(socket);
      socket.on('close', () => entry.sockets.delete(socket));
    });
    entry.server = server;
    this.servers.set(owner.pluginId, entry);
    const starting = new Promise((resolve, reject) => {
      const onError = error => {
        server.off('listening', onListening);
        reject(error);
      };
      const onListening = () => {
        server.off('error', onError);
        resolve();
      };
      server.once('error', onError);
      server.once('listening', onListening);
      server.listen(port, bind);
    }).then(async () => {
      if (this.closed) {
        await this.closeEntry(entry);
        throw failure('capability_shutdown');
      }
      entry.port = server.address().port;
      return this.view(entry);
    }, async error => {
      this.servers.delete(owner.pluginId);
      if (server.listening) await this.closeEntry(entry);
      throw failure('plugin_relay_bind_failed');
    }).finally(() => this.pendingStarts.delete(starting));
    this.pendingStarts.add(starting);
    return starting;
  }

  async handle(entry, req, res) {
    let url;
    try {
      url = new URL(req.url || '/', 'http://localhost');
    } catch {
      res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'bad_url' }));
      return;
    }
    if (url.pathname === '/healthz' || url.pathname === '/health') {
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: true, plugin: entry.pluginId, ...this.view(entry) }));
      return;
    }
    const expected = this.token();
    const provided = String(req.headers['x-bot-token'] || url.searchParams.get('token') || '');
    if (!expected || provided !== expected) {
      res.writeHead(401, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'invalid x-bot-token' }));
      return;
    }
    if (!url.pathname.startsWith('/api/')) {
      res.writeHead(404, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'not_found' }));
      return;
    }
    if (!isPluginTaskAuthorized(this.runtime.plugins, entry, entry.pluginCall)) {
      res.writeHead(403, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'grant_revoked' }));
      return;
    }
    const base = String(this.runtime.pluginApiUrl || '');
    const ipcRequest = typeof this.runtime.pluginIpcRequest === 'function'
      ? this.runtime.pluginIpcRequest : null;
    if (!base && !ipcRequest) {
      res.writeHead(503, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'host_not_ready' }));
      return;
    }
    let requestPath;
    try {
      requestPath = relayPath(url.pathname + url.search);
    } catch {
      res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'plugin_relay_path_invalid' }));
      return;
    }
    const body = [];
    let size = 0;
    req.on('data', chunk => {
      size += chunk.length;
      if (size > 1024 * 1024) req.destroy();
      else body.push(chunk);
    });
    req.on('end', () => {
      const payload = Buffer.concat(body);
      const headers = {
        ...(req.headers['content-type'] ? { 'content-type': req.headers['content-type'] } : {}),
        'content-length': payload.length,
        'x-bot-token': expected,
        'x-whale-plugin-relay': entry.pluginId,
      };
      const failUpstream = () => {
        if (res.writableEnded) return;
        if (res.headersSent) {
          res.destroy();
          return;
        }
        res.writeHead(502, { 'content-type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ ok: false, error: 'upstream_unavailable' }));
      };
      const onResponse = response => {
        if (!response || typeof response.pipe !== 'function') {
          failUpstream();
          return;
        }
        const contentType = response.headers && response.headers['content-type'];
        res.writeHead(response.statusCode || 502, contentType ? { 'content-type': contentType } : {});
        response.pipe(res);
      };
      let upstream;
      try {
        if (base) {
          upstream = http.request({
            ...relayTarget(base, requestPath),
            method: req.method,
            timeout: 20000,
            headers,
          }, onResponse);
        } else {
          upstream = ipcRequest.call(this.runtime, {
            method: req.method,
            path: requestPath,
            headers,
            timeout: 20000,
          }, onResponse);
        }
        if (!upstream || typeof upstream.on !== 'function' || typeof upstream.end !== 'function') {
          throw failure('plugin_relay_request_invalid');
        }
      } catch {
        failUpstream();
        return;
      }
      upstream.on('timeout', () => upstream.destroy(failure('plugin_relay_timeout')));
      upstream.on('error', failUpstream);
      try {
        upstream.end(payload);
      } catch {
        failUpstream();
      }
    });
  }

  status(plugin) {
    const owner = this.owned(plugin);
    return this.view(this.servers.get(owner.pluginId));
  }

  closeEntry(entry) {
    for (const socket of entry.sockets) socket.destroy();
    if (!entry.server.listening) return Promise.resolve();
    return new Promise((resolve, reject) => entry.server.close(error => error ? reject(error) : resolve()));
  }

  async stop(plugin) {
    const owner = capturePluginAuthorization(plugin);
    const entry = this.servers.get(owner.pluginId);
    if (!entry) return { listening: false, bind: '', port: 0 };
    this.servers.delete(owner.pluginId);
    await this.closeEntry(entry);
    return { listening: false, bind: '', port: entry.port };
  }

  reconcile() {
    for (const entry of [...this.servers.values()]) {
      if (isPluginTaskAuthorized(this.runtime.plugins, entry, entry.pluginCall)) continue;
      this.servers.delete(entry.pluginId);
      void this.closeEntry(entry).catch(err => this.runtime.logger?.warn?.('plugin relay close failed: ' + (err.code || err.message)));
    }
  }

  stopAll() {
    if (this._stopPromise) return this._stopPromise;
    this.closed = true;
    clearInterval(this.timer);
    this._stopPromise = (async () => {
      const errors = [];
      const pending = await Promise.allSettled([...this.pendingStarts]);
      for (const result of pending) {
        if (result.status === 'rejected' && result.reason?.code !== 'capability_shutdown') errors.push(result.reason);
      }
      const entries = [...this.servers.values()];
      this.servers.clear();
      const closed = await Promise.allSettled(entries.map(entry => this.closeEntry(entry)));
      for (const result of closed) if (result.status === 'rejected') errors.push(result.reason);
      if (errors.length) throw new AggregateError(errors, 'plugin relay shutdown failed');
    })();
    this._stopPromise.catch(() => {});
    return this._stopPromise;
  }
}

module.exports = { PluginRelayManager, relayTarget };
