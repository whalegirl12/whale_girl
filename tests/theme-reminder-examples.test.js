'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
async function main() {
  for (const name of ['html-full-theme', 'html-light-theme']) {
    const root = path.join(__dirname, '../launcher_flutter/examples', name);
    const source = fs.readFileSync(path.join(root, 'ui/app.js'), 'utf8');
    const html = fs.readFileSync(path.join(root, 'ui/index.html'), 'utf8');
    const nodes = new Map();
    function node() { return {value: '', children: [], disabled: false, textContent: '',
      replaceChildren(...items) {this.children = items;}, append(item) {this.children.push(item);},
      addEventListener(event, callback) {this[event] = callback;}}; }
    for (const id of ['reminder-list', 'reminder-notice', 'reminder-chat', 'reminder-text', 'reminder-at', 'reminder-type', 'create-reminder', 'refresh-reminders']) {
      assert.ok(html.includes(`id="${id}"`), `${name}: missing ${id}`);
      nodes.set('#' + id, node());
    }
    const writes = [];
    let deny = false;
    let items = [{id: 'r1', chatId: 'test-chat', text: '<script>untrusted</script>', status: 'pending'}];
    const context = vm.createContext({document: {querySelector: id => nodes.get(id), createElement: node}, whale: {reminders: {
      list: async ({limit}) => {assert.equal(limit, 20); return items;},
      create: async params => {if (deny) throw {code: 'PERMISSION_DENIED'}; writes.push({...params});},
      cancel: async id => {writes.push(id); items = [];},
    }}});
    vm.runInContext(source.slice(0, source.indexOf('const refreshThemeReminders')) + '\nglobalThis.refresh = setupThemeReminders();', context);
    await context.refresh();
    const row = nodes.get('#reminder-list').children[0];
    assert.match(row.children[0].textContent, /<script>untrusted<\/script>/, 'text must remain plain text');
    const create = nodes.get('#create-reminder');
    await create.click({currentTarget: create});
    assert.match(nodes.get('#reminder-notice').textContent, /INVALID_PARAMS/);
    assert.equal(writes.length, 0);
    nodes.get('#reminder-chat').value = ' test-chat ';
    nodes.get('#reminder-text').value = '喝水';
    nodes.get('#reminder-at').value = '2099-01-01T09:00';
    nodes.get('#reminder-type').value = 'private';
    deny = true;
    await create.click({currentTarget: create});
    assert.equal(nodes.get('#reminder-text').value, '喝水');
    assert.match(nodes.get('#reminder-notice').textContent, /PERMISSION_DENIED/);
    assert.equal(create.disabled, false);
    deny = false;
    await create.click({currentTarget: create});
    assert.equal(writes[0].chatId, 'test-chat');
    assert.equal(writes[0].text, '喝水');
    assert.equal(writes[0].chatType, 'private');
    assert.ok(writes[0].dueAt > Date.now());
    assert.equal(nodes.get('#reminder-text').value, '');
    const cancel = nodes.get('#reminder-list').children[0].children[1];
    await cancel.click();
    assert.equal(writes[1], 'r1');
    assert.equal(nodes.get('#reminder-list').children.length, 0);
    assert.match(nodes.get('#reminder-notice').textContent, /暂无提醒/);
  }
  console.log('HTML theme reminder workflow tests passed');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
