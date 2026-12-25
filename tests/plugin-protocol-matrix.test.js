'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash, randomUUID } = require('node:crypto');
const registry = require('../src/services/pluginProtocolRegistry.json');
const { validateManifest, CHAT_DATA_PROVIDERS } = require('../src/services/pluginProtocol');
const { UnifiedPluginRuntime } = require('../src/services/unifiedPluginRuntime');

test('1-4 级协议矩阵没有孤立 provider，主题独立于等级', () => {
  assert.deepEqual(Object.keys(registry.levels).sort(), ['1', '2', '3', '4']);
  const covered = new Set();

  for (const levelName of Object.keys(registry.levels).sort()) {
    const level = registry.levels[levelName];
    assert.ok(Array.isArray(level.providers), levelName + ' providers');
    assert.equal(new Set(level.providers).size, level.providers.length, levelName + ' duplicate provider');
    if (['1', '2', '3'].includes(levelName)) assert.deepEqual(level.calls, []);

    for (const provider of level.providers) {
      assert.ok(Object.hasOwn(registry.providers, provider), `${levelName}: missing provider ${provider}`);
      const rule = registry.providers[provider];
      assert.ok(Array.isArray(rule.modes) && rule.modes.length > 0, provider + ' modes');
      assert.ok(Array.isArray(rule.scopes) && rule.scopes.length > 0, provider + ' scopes');
      assert.ok(rule.inputSchema && rule.outputSchema, provider + ' schemas');
      covered.add(provider);
    }

    for (const call of level.calls) {
      assert.ok(Object.hasOwn(registry.calls, call), `${levelName}: missing call ${call}`);
    }
  }

  assert.deepEqual([...covered].sort(), Object.keys(registry.providers).sort(),
    'every provider must be reachable from at least one level');
  const agentLevels = Object.entries(registry.levels)
    .filter(([, level]) => level.providers.includes(registry.agentTools.capability))
    .map(([name]) => Number(name)).sort();
  assert.deepEqual(agentLevels, registry.agentTools.levels.slice().sort());
  assert.deepEqual(registry.themes.providers, []);
  assert.deepEqual(registry.themes.calls, []);
  assert.deepEqual(registry.themes.dataAccess, []);
});

test('theme package policy describes the single Schema 1 layout contract', () => {
  const policy = registry.themes.packageSchema;
  assert.equal(policy.version, 1);
  assert.deepEqual(policy.requiredFields, ['schema', 'id', 'name']);
  assert.ok(policy.optionalFields.includes('permissions'));
  assert.ok(policy.optionalFields.includes('settings'));
  assert.ok(policy.optionalFields.includes('ui'));
  assert.ok(policy.optionalFields.includes('preview'));
  assert.ok(policy.permissions.includes('reminders.read'));
  assert.ok(policy.permissions.includes('reminders.write'));
  for (const permission of ['stickers.read', 'stickers.write', 'diagnostics.read', 'plugins.read', 'voice.read', 'voice.write', 'moments.read', 'moments.write', 'moments.content.read', 'persona.content.read', 'persona.content.write', 'persona.presets.read', 'persona.presets.write', 'bridge.read', 'bridge.control', 'reminders.settings.read', 'reminders.settings.write']) {
    assert.ok(policy.permissions.includes(permission), permission);
  }
  assert.equal(registry.themes.minAppVersion, '4.5.0');
  assert.deepEqual(policy.typeValues, ['light', 'partial', 'full']);
  assert.deepEqual(policy.platforms, ['windows', 'linux', 'macos']);
  assert.deepEqual(policy.fullLayout, {
    fields: ['layout', 'engine', 'entry', 'script', 'fallback', 'assets'],
    layout: 'full',
    engine: 'html',
    fallback: 'native',
    minAppVersion: '4.9.0',
    entryExtension: '.html',
    scriptExtension: '.js',
    maxAssets: 50,
  });
  assert.equal(policy.settings.maxItems, 50);
  assert.deepEqual(policy.settings.types, ['boolean', 'number']);
});

// ---------------------------------------------------------------------------
// C-06 / M-11：validateManifest（安装前/市场/作者侧）与 UnifiedPluginRuntime.read
// （内核加载实际入口）必须对同一份原始清单字节给出相同的接受/拒绝结果。
// 每个用例都写一个授权摘要、入口摘要都匹配的临时插件目录，确保 read() 拒绝时
// 只可能因为清单规则，而不是夹具的 grant 不合法。
// ---------------------------------------------------------------------------
const ENTRY = "exports.providers = { 'tool.run@1': input => input };";
const digest = value => createHash('sha256').update(value).digest('hex');

function manifestBase(id, epoch = 1) {
  return {
    format: 'whale-plugin/1', level: 4, id, name: 'Matrix', author: 'Tester',
    version: '1.0.0', minAppVersion: epoch === 2 ? '1.0.0' : '4.1.5',
    description: 'manifest matrix fixture', entry: 'plugin.js', runtime: 'node-full',
    provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } }, calls: [], appEpoch: epoch,
  };
}
const manifestJson = (id, extra = {}, epoch = 1) => Buffer.from(JSON.stringify({ ...manifestBase(id, epoch), ...extra }));

function createHost(t, { appVersion = '4.9.0', appEpoch = 1 } = {}) {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-plugin-matrix-'));
  const root = path.join(dataDir, 'plugins');
  fs.mkdirSync(root);
  const runtime = new UnifiedPluginRuntime({ dataDir, appVersion, appEpoch });
  t.after(async () => {
    await runtime.stop();
    fs.rmSync(dataDir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  });
  const install = (id, raw, entryOverride) => {
    const dir = path.join(root, id);
    fs.mkdirSync(path.join(dir, 'data'), { recursive: true });
    // 非法清单的 grant 仍按清单里能读到的字段生成；read() 会先校验清单本身。
    let parsed = {};
    try { parsed = JSON.parse(raw.toString('utf8')); } catch { parsed = {}; }
    const level = Number.isInteger(parsed?.level) ? parsed.level : 4;
    const policy = registry.levels[String(level)] || registry.levels['4'];
    const entryBytes = entryOverride !== undefined ? entryOverride : Buffer.from(ENTRY);
    const entryName = typeof parsed?.entry === 'string' && /^[a-z0-9.]+$/i.test(parsed.entry) ? parsed.entry : policy.entry;
    fs.writeFileSync(path.join(dir, 'plugin.json'), raw);
    fs.writeFileSync(path.join(dir, entryName), entryBytes);
    const provides = parsed && parsed.provides && typeof parsed.provides === 'object' && !Array.isArray(parsed.provides)
      ? Object.keys(parsed.provides) : [];
    const calls = Array.isArray(parsed?.calls) ? parsed.calls : [];
    const dataAccess = Array.isArray(parsed?.dataAccess) ? parsed.dataAccess : [];
    const full = level === 4;
    fs.writeFileSync(path.join(dir, 'grant.json'), JSON.stringify({
      epoch: randomUUID(), packageHash: 'a'.repeat(64),
      manifestHash: digest(raw), entryHash: digest(entryBytes), enabled: true, level,
      fullAccess: full, nodeFullConfirmed: full,
      chatConfirmed: level === 3 && provides.some(name => CHAT_DATA_PROVIDERS.includes(name)),
      approvedProviders: provides,
      approvedCalls: calls.filter(name => registry.calls[name] && registry.calls[name].enabled !== false),
      approvedDataAccess: dataAccess, settings: {},
    }));
    return { manifestPath: path.join(dir, 'plugin.json'), entryPath: path.join(dir, entryName) };
  };
  return { runtime, install };
}

function assertSameVerdict(host, { appVersion, appEpoch, case: row }) {
  const id = row.name;
  const raw = row.raw(id);
  const { manifestPath, entryPath } = host.install(id, raw, row.entry);
  const options = { appVersion, appEpoch, entryBytes: fs.readFileSync(entryPath) };
  let accepted = false;
  let failure = null;
  try {
    validateManifest(fs.readFileSync(manifestPath), options);
    accepted = true;
  } catch (error) {
    failure = error;
  }
  const flow = host.runtime.read(id);
  assert.equal(accepted, row.accepted, `${id}: validateManifest verdict`);
  assert.equal(Boolean(flow), row.accepted, `${id}: UnifiedPluginRuntime.read verdict`);
  if (row.accepted) {
    assert.equal(failure, null, `${id}: accepted case must not throw`);
    assert.equal(flow.id, id);
    assert.equal(flow.version, JSON.parse(raw.toString('utf8')).version);
  } else {
    assert.ok(failure, `${id}: rejected case must throw from validateManifest`);
    if (row.error) assert.match(failure.message, row.error, `${id}: error code`);
    assert.equal(flow, null, `${id}: rejected case must not load in runtime`);
  }
}

test('epoch 1 host: validateManifest and UnifiedPluginRuntime.read agree on every manifest rule', t => {
  const appVersion = '4.9.0', appEpoch = 1;
  const host = createHost(t, { appVersion, appEpoch });
  const cases = [
    { name: 'baseline', accepted: true, raw: id => manifestJson(id) },
    { name: 'kind-plugin', accepted: false, error: /manifest_kind_unsupported/, raw: id => manifestJson(id, { kind: 'plugin' }) },
    { name: 'version-two-segments', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { version: '1.0' }) },
    { name: 'version-one-segment', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { version: '1' }) },
    { name: 'version-over-int32', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { version: '99999999999999.0.0' }) },
    { name: 'version-four-segments', accepted: true, raw: id => manifestJson(id, { version: '1.2.3.4' }) },
    { name: 'max-garbage', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { maxAppVersion: 'abc' }) },
    { name: 'max-empty-string', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { maxAppVersion: '' }) },
    { name: 'max-before-min', accepted: false, error: /manifest_app_range_invalid/, raw: id => manifestJson(id, { maxAppVersion: '4.1.4' }) },
    { name: 'max-over-int32', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { maxAppVersion: '4.1.5.2147483648' }) },
    { name: 'min-below-epoch1-floor', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { minAppVersion: '4.1.0' }) },
    { name: 'min-malformed', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { minAppVersion: '4.1' }) },
    { name: 'max-below-current', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, { maxAppVersion: '4.2.0' }) },
    { name: 'min-above-current', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, { minAppVersion: '99.0.0' }) },
    { name: 'epoch2-on-epoch1-host', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, { appEpoch: 2, minAppVersion: '1.0.0' }) },
    { name: 'dataaccess-empty-tool-only', accepted: false, error: /manifest_data_access_invalid/, raw: id => manifestJson(id, { dataAccess: [] }) },
    { name: 'dataaccess-empty-chat-provider', accepted: true, raw: id => manifestJson(id, {
      level: 3, runtime: 'wasm-restricted', entry: 'plugin.wasm',
      provides: { 'chat.reply@1': { mode: 'enhance', scope: 'all' } }, dataAccess: [],
    }) },
    { name: 'settings-valid', accepted: true, raw: id => manifestJson(id, {
      settingsSchema: { type: 'object', properties: { flag: { type: 'boolean' } }, additionalProperties: false },
    }) },
    { name: 'settings-unknown-keyword', accepted: false, error: /settings_schema_invalid/, raw: id => manifestJson(id, {
      settingsSchema: { type: 'object', properties: { flag: { type: 'boolean' } }, additionalProperties: false, patternProperties: {} },
    }) },
    { name: 'settings-bad-nested', accepted: false, error: /settings_schema_invalid/, raw: id => manifestJson(id, {
      settingsSchema: { type: 'object', properties: { count: { type: 'integer', minimum: '1' } } },
    }) },
    { name: 'settings-root-array', accepted: false, error: /settings_schema_invalid/, raw: id => manifestJson(id, {
      settingsSchema: { type: 'array', items: { type: 'string' } },
    }) },
    { name: 'compat-epoch2-only', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0' }],
    }) },
    { name: 'compat-dual-hit', accepted: true, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5' }, { appEpoch: 2, minAppVersion: '1.0.0' }],
    }) },
    { name: 'compat-max-garbage', accepted: false, error: /manifest_app_compatibility_invalid/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5', maxAppVersion: 'abc' }],
    }) },
    { name: 'compat-min-below-floor', accepted: false, error: /manifest_app_compatibility_invalid/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.0' }],
    }) },
    { name: 'compat-backwards', accepted: false, error: /manifest_app_compatibility_invalid/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5', maxAppVersion: '4.1.4' }],
    }) },
    { name: 'compat-extra-field', accepted: false, error: /manifest_app_compatibility_invalid/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5', extra: true }],
    }) },
    { name: 'unknown-top-field', accepted: false, error: /manifest_unknown_field/, raw: id => manifestJson(id, { extra: true }) },
    { name: 'entry-empty', accepted: false, error: /entry_size_invalid/, raw: id => manifestJson(id), entry: Buffer.alloc(0) },
    { name: 'duplicate-name-key', accepted: false, error: /manifest_duplicate_key:name/, raw: id => Buffer.from(
      JSON.stringify({ ...manifestBase(id), name: 'First' }).replace('"name":"First"', '"name":"First","name":"Second"')) },
    { name: 'manifest-not-utf8', accepted: false, error: /manifest_not_utf8/, raw: id => Buffer.from(
      JSON.stringify({ ...manifestBase(id), name: 'Bad' }).replace('"Bad"', '"Bad\xff"'), 'latin1') },
  ];
  for (const row of cases) assertSameVerdict(host, { appVersion, appEpoch, case: row });
});

test('epoch 2 host: validateManifest and UnifiedPluginRuntime.read agree on epoch-2 ranges and floor', t => {
  const appVersion = '1.0.5', appEpoch = 2;
  const host = createHost(t, { appVersion, appEpoch });
  const cases = [
    { name: 'epoch2-baseline', accepted: true, raw: id => manifestJson(id, {}, 2) },
    { name: 'epoch1-only-on-epoch2', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, { appEpoch: 1, minAppVersion: '4.1.5' }) },
    { name: 'epoch2-compat-hit', accepted: true, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0', maxAppVersion: '1.0.5' }],
    }, 2) },
    { name: 'epoch2-compat-max-miss', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0', maxAppVersion: '1.0.4' }],
    }, 2) },
    { name: 'epoch2-min-below-floor', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { minAppVersion: '0.9.9' }, 2) },
    { name: 'epoch2-compat-below-floor', accepted: false, error: /manifest_app_compatibility_invalid/, raw: id => manifestJson(id, {
      appCompatibility: [{ appEpoch: 2, minAppVersion: '0.9.9' }],
    }, 2) },
    { name: 'epoch2-max-below-current', accepted: false, error: /app_version_incompatible/, raw: id => manifestJson(id, { maxAppVersion: '1.0.4' }, 2) },
    { name: 'epoch2-version-two-segments', accepted: false, error: /manifest_version_invalid/, raw: id => manifestJson(id, { version: '1.0' }, 2) },
  ];
  for (const row of cases) assertSameVerdict(host, { appVersion, appEpoch, case: row });
});
