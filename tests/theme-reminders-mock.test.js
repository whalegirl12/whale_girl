'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

async function main() {
  const events = [];
  const window = {dispatchEvent: event => events.push(event)};
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,
    '../launcher_flutter/examples/theme-dev/mock-sdk.js'), 'utf8'), {
    window, CustomEvent: function(type, options) { this.type = type; this.detail = options.detail; },
  });
  const api = window.whale.reminders;
  const dueAt = Date.now() + 60000;
  const created = await api.create({chatId: 'peer', text: '开会', dueAt, chatType: 'group'});
  assert.deepEqual(JSON.parse(JSON.stringify(created)), {id: 'preview-1', dueAt, status: 'pending'});
  const list = await api.list({limit: 1});
  assert.deepEqual(JSON.parse(JSON.stringify(list)), [
    {id: 'preview-1', chatId: 'peer', text: '开会', dueAt, status: 'pending'},
  ]);
  list[0].text = 'changed by consumer';
  assert.equal((await api.list())[0].text, '开会');
  for (const options of [{limit: 0}, {limit: 101}, {limit: 1.5}, {limit: '1'}, {extra: true}]) {
    await assert.rejects(api.list(options), {code: 'INVALID_PARAMS'});
  }
  for (const invalid of [{chatId: 'peer', text: 'old', dueAt: 1},
    {chatId: 'peer\nother', text: 'bad id', dueAt},
    {chatId: 'peer', text: 'unsupported', dueAt, extra: true}]) {
    await assert.rejects(api.create(invalid), {code: 'INVALID_PARAMS'});
  }
  await assert.rejects(api.cancel('id\nother'), {code: 'INVALID_PARAMS'});
  assert.equal(events.length, 1, 'invalid requests must not trigger preview operations');
  assert.equal(await api.cancel(created.id), null);
  assert.equal((await api.list()).length, 0);
  await assert.rejects(api.cancel(created.id), {code: 'REMINDERS_OPERATION_FAILED'});
  console.log('Theme reminder preview tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
