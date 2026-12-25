'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { FIELDS } = require('../src/infra/configSchema');
const exampleConfig = require('../config/config.example.json');
const schema = require('../launcher_flutter/assets/config/windows-settings.json');

const fields = schema.groups.flatMap(group => group.fields);
const byPath = new Map(fields.map(field => [field.path, field]));

test('the Flutter asset defines unique fields, supported controls and valid numeric bounds', () => {
  assert.equal(schema.schema, 'whale-girl/windows-settings/v1');
  assert.equal(new Set(schema.groups.map(group => group.id)).size, schema.groups.length);
  assert.equal(byPath.size, fields.length);
  const controlKinds = ['text', 'multiline', 'secret', 'num', 'bool', 'select', 'selectnum',
    'slider', 'sliderInput', 'multiselect', 'color', 'file'];
  for (const field of fields) {
    assert.ok(field.path && field.label, field.path);
    assert.ok(controlKinds.includes(field.kind), `${field.path}: ${field.kind}`);
    assert.ok(Array.isArray(field.options), field.path);
    if (field.min != null && field.max != null) {
      assert.ok(field.min <= field.max, field.path);
    }
  }
});

test('kernel-bound fields use real configuration paths and the matching patch/read shape', () => {
  for (const field of fields.filter(item => item.interface.kind === 'config-patch')) {
    const read = config => field.path.split('.').reduce((parent, key) => parent?.[key], config);
    assert.notEqual(read(DEFAULT_CONFIG) ?? read(exampleConfig), undefined, field.path);
    assert.equal(field.interface.endpoint, '/api/config', field.path);
    assert.equal(field.interface.requestPath, `patch.${field.path}`);
    assert.equal(field.interface.readPath, `config.${field.path}`);
  }
});

test('numeric launcher controls do not offer a slider value below the kernel minimum', () => {
  for (const field of fields.filter(item =>
    item.interface.kind === 'config-patch' &&
    ['num', 'slider', 'sliderInput', 'selectnum'].includes(item.kind))) {
    const spec = FIELDS[field.path];
    if (!spec || spec.min === undefined) continue;
    assert.ok(field.min == null || field.min >= spec.min,
      `${field.path}: slider min ${field.min} < kernel min ${spec.min}`);
    assert.ok(field.inputMin == null || field.inputMin >= spec.min,
      `${field.path}: input min ${field.inputMin} < kernel min ${spec.min}`);
  }
});

test('service settings and launcher appearance keep their separate persistence contracts', () => {
  for (const key of ['provider', 'baseUrl', 'model', 'thinking', 'apiKey',
    'visionProvider', 'visionBaseUrl', 'visionModel', 'visionApiKey']) {
    assert.equal(byPath.get(key).interface.endpoint, '/api/settings');
    assert.equal(byPath.get(key).interface.requestPath, key);
  }
  assert.equal(byPath.get('provider').optionsSource, '/api/settings.providers');
  assert.equal(byPath.get('apiKey').interface.blankMeansUnchanged, true);
  assert.equal(byPath.get('visionApiKey').interface.blankMeansUnchanged, true);
  assert.equal(byPath.get('visionApiKey').interface.readPath, 'vision.keyMasked');
  assert.equal(byPath.get('visionModel').interface.readPath, 'vision.model');
  assert.equal(byPath.get('voice.apiKey').interface.clear.endpoint, '/api/config/clear-secrets');
  assert.equal(byPath.get('admin.spell').interface.clear.value, '');

  for (const field of schema.groups.find(group => group.id === 'appearance').fields) {
    assert.equal(field.interface.kind, 'launcher-json', field.path);
    assert.equal(field.interface.file, 'data/launcher-ui.json', field.path);
  }
  assert.deepEqual(byPath.get('backdropFit').options.map(option => option.value),
    ['fill', 'stretch', 'uniform']);
});

test('voice and search copy never promises automatic key deletion', () => {
  const groups = new Map(schema.groups.map(group => [group.id, group]));
  const voice = groups.get('api.voice');
  const search = groups.get('api.search');
  const voiceHint = byPath.get('voice.enabled').hint;
  const searchHint = byPath.get('websearch.api.enabled').hint;

  // 关闭开关只改 enabled，后端与 Flutter 保存路径都不会顺带 clear-secrets。
  assert.match(voice.note, /不会自动删除专用语音 Key/);
  assert.match(voiceHint, /不会自动删除已保存的语音 Key/);
  assert.match(voiceHint, /也不会删除聊天 Key/);
  assert.match(search.note, /不会清空服务商列表或删除搜索 Key/);
  assert.match(searchHint, /已选服务商和已保存的搜索 Key 都会保留/);
  assert.match(searchHint, /不会自动清空或删除/);
  for (const [name, text] of Object.entries({
    'api.voice.note': voice.note,
    'voice.enabled.hint': voiceHint,
    'api.search.note': search.note,
    'websearch.api.enabled.hint': searchHint,
  })) {
    assert.doesNotMatch(text, /关闭会清空|并删除专用语音|并删除已保存的搜索|并清空已添加|清空服务商列表并删除/, name);
  }
  assert.equal(voice.saveMode, 'per-field /api/config');
  assert.equal(search.saveMode, 'per-field /api/config');

  const removeProvider = schema.behaviors.find(item => item.id === 'search.removeProvider');
  assert.ok(removeProvider);
  assert.equal(removeProvider.kind, 'array-edit-keeps-secrets');
  assert.equal(removeProvider.interface, 'config-patch');
  assert.match(removeProvider.detail, /只有显式调用 \/api\/config\/clear-secrets 才会删除/);
});
