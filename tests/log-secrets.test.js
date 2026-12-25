'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { once } = require('node:events');
const { registerSecrets, redactSecrets } = require('../src/infra/redact');
const { createLogger } = require('../src/infra/logger');
const { describeError } = require('../src/infra/errors');
const { LlmError } = require('../src/llm/client');

test('供应商映射、任意格式和 URL 编码的密钥都会遮住', () => {
  const value = 'fixture-opaque/credential+42';
  registerSecrets({ keys: { provider: value } });
  assert.equal(redactSecrets(value + ' ' + encodeURIComponent(value)), '*** ***');
  for (const text of ['api_key=unregistered-value', 'Bearer opaque-header-value', 'brz_' + 'abcdefgh12345678']) {
    assert.ok(!redactSecrets(text).includes(text.split(/[= ]/).pop()));
  }
});

test('错误摘要截断前脱敏，HTTP 状态仍保留', () => {
  const value = 'fixture-long-opaque-secret-value';
  registerSecrets({ apiKey: value });
  const err = new LlmError('failed', { status: 401, detail: value + ' rejected' });
  assert.doesNotMatch(err.detail, /fixture-long/);
  assert.doesNotMatch(err.message + err.stack, /fixture-long/);
  assert.match(describeError(err, { maxDetail: 12 }), /status=401.*detail=\*\*\*/);
});

test('日志正常入口同时保护控制台和落盘的对象密钥', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'log-secret-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, 'test.log');
  const original = fs.createWriteStream;
  let stream;
  t.mock.method(fs, 'createWriteStream', (...args) => { stream = original(...args); return stream; });
  const output = [];
  t.mock.method(console, 'log', line => output.push(line));
  const logger = createLogger({ file });
  const value = 'fixture-opaque-logger-value';
  logger.error({ keys: { provider: value } });
  const finished = once(stream, 'finish');
  logger.close();
  await finished;
  for (const text of [output.join('\n'), fs.readFileSync(file, 'utf8')]) {
    assert.ok(text.includes('***'));
    assert.ok(!text.includes(value));
  }
});


test('D2-R39 close waits for current and rotated streams; old errors do not disable the new stream', async t => {
  const { EventEmitter } = require('node:events');
  const streams = [];
  t.mock.method(fs, 'mkdirSync', () => {});
  t.mock.method(fs, 'statSync', () => ({ size: 11 * 1024 * 1024 }));
  t.mock.method(fs, 'rmSync', () => {});
  t.mock.method(fs, 'renameSync', () => {});
  t.mock.method(fs, 'createWriteStream', () => {
    const stream = new EventEmitter();
    stream.lines = [];
    stream.write = line => stream.lines.push(line);
    stream.ends = 0;
    stream.end = () => { stream.ends++; };
    streams.push(stream);
    return stream;
  });
  const logger = createLogger({ level: 'silent', file: path.join(os.tmpdir(), 'd2-fixture.log') });
  logger.info('rotate');
  assert.equal(streams.length, 2);
  const closing = logger.close();
  assert.strictEqual(closing, logger.child('child').close());
  let settled = false;
  closing.then(() => { settled = true; });
  streams[1].emit('finish'); streams[1].emit('close');
  await Promise.resolve();
  assert.equal(settled, false, 'old rotated stream is part of the flush barrier');
  logger.info('closed');
  assert.equal(streams[1].lines.length, 0);
  streams[0].emit('finish'); streams[0].emit('close');
  await closing;
  assert.deepEqual(streams.map(s => s.ends), [1, 1]);

  streams.length = 0;
  const again = createLogger({ level: 'silent', file: path.join(os.tmpdir(), 'd2-fixture.log') });
  again.info('rotate');
  streams[0].emit('error', Object.assign(new Error('old write failed'), { code: 'EIO' }));
  again.info('still writable');
  assert.equal(streams[1].lines.length, 1);
  const failed = assert.rejects(again.close(), err => err.errors.some(error => error.code === 'EIO'));
  streams[1].emit('finish'); streams[1].emit('close');
  await failed;
});


test('D2-R39 real file close resolves after stream finish and descriptor close', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'd2-log-close-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const create = fs.createWriteStream;
  let stream;
  t.mock.method(fs, 'createWriteStream', (...args) => { stream = create(...args); return stream; });
  const logger = createLogger({ level: 'silent', file: path.join(dir, 'fixture.log') });
  logger.info('fixture');
  const closing = logger.close();
  logger.info('after close');
  await closing;
  assert.equal(stream.writableFinished, true);
  assert.equal(stream.closed, true);
  assert.equal(stream.fd, null);
  const text = fs.readFileSync(path.join(dir, 'fixture.log'), 'utf8');
  assert.match(text, /fixture/);
  assert.doesNotMatch(text, /after close/);
});
