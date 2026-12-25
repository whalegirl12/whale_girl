'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// 隔离系统/网络输入，执行真实 detect；不探测测试机位置、不写运行数据。
for (const source of ['system', 'ip']) {
  test(`定位 ${source} 路线只在内存返回位置，日志不含位置或精度`, async () => {
    const logs = [];
    const context = {
      module: { exports: {} }, process: { platform: 'test' },
      require: id => id === '../adapters/websearch'
        ? { ipCity: async () => 'PrivateCity', geocodeCity: async () => ({ name: '测试隐私城市' }) }
        : require(id),
    };
    vm.createContext(context);
    vm.runInContext(fs.readFileSync(path.join(__dirname, '../src/services/location.js'), 'utf8') + `
      systemPosition = async () => (${source === 'system' ? '{lat:12.345,lon:67.89,accuracyM:1234}' : 'null'});
      reverseGeocode = async () => ({city:'测试隐私城市'});
      module.exports.testDetect = detect;
    `, context);
    const result = await context.module.exports.testDetect({ logger: { debug: line => logs.push(line) } });
    assert.equal(result.text, '测试隐私城市');
    assert.equal(result.source, source);
    assert.deepEqual(logs, [`[location] source=${source} result=available`]);
    assert.doesNotMatch(logs.join(''), /测试隐私城市|PrivateCity|12\.345|67\.89|1234|所在地：|<env>/);
  });
}


test('D2-R23 factory isolates cache and drains old generations across stop/start', async t => {
  const { createLocationService } = require('../src/services/location');
  const gates = [];
  const a = createLocationService({ detect: () => new Promise(resolve => gates.push(resolve)) });
  const b = createLocationService({ detect: async () => ({ text: 'other', at: Date.now() }) });
  let intervals = 0, clears = 0;
  t.mock.method(global, 'setInterval', () => { intervals++; return { unref() {} }; });
  t.mock.method(global, 'clearInterval', () => { clears++; });
  const config = { features: { envContext: true }, env: { autoDetect: true } };
  a.start(config); a.start(config);
  await Promise.resolve();
  assert.equal(intervals, 1);
  const firstStop = a.stop();
  assert.strictEqual(firstStop, a.stop());
  let settled = false;
  firstStop.then(() => { settled = true; });
  a.start(config);
  await Promise.resolve();
  assert.equal(intervals, 2);
  const secondStop = a.stop();
  assert.notStrictEqual(firstStop, secondStop);
  await Promise.resolve();
  assert.equal(settled, false);
  gates[0]({ text: 'stale', at: Date.now() });
  await firstStop;
  assert.equal(a.cached(), null);
  gates[1]({ text: 'also stale', at: Date.now() });
  await secondStop;
  await b.refresh({ force: true });
  assert.equal(a.cached(), null);
  assert.equal(b.cached().text, 'other');
  assert.equal(clears, 2);
  await b.stop();
});
