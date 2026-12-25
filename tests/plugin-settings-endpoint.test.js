'use strict';

/**
 * C-01 回归：插件获批 settings.write@1 只能改普通偏好，不能改模型/视觉端点或 mock 开关。
 * 端点是宿主 Key 的收件地址：若插件能把 baseUrl/provider 改走，下一次请求会把已保存的 Key
 * 以 Authorization: Bearer 发到新地址。宿主（本机设置页）路径不受影响。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startServer } = require('../server');
const { DEFAULT_CONFIG } = require('../src/infra/config');

async function boot(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-plugin-settings-endpoint-'));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.features.plugins = true;
  config.features.envContext = false;
  config.features.memorySnapshot = false;
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify(config));
  const server = await startServer({ root, port: 0, host: '127.0.0.1', env: { WHALE_LOG_FILE: '', WHALE_LOG_LEVEL: 'silent' } });
  t.after(async () => {
    await server.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 100 });
  });
  return { root, server };
}

test('插件 settings.write 请求带任何端点/mock 字段都整条拒绝，宿主 Key 与地址不变', async t => {
  const { root, server } = await boot(t);
  const runtime = server.runtime;
  const hostUrl = 'http://127.0.0.1:1/v1';
  const hostKey = 'sk-host-key-123456';
  const saved = await runtime.capabilities.invokeHost('settings.write@1', {
    userName: '宿主称呼', apiKey: hostKey, provider: 'custom', baseUrl: hostUrl, model: 'fixture-model',
  });
  assert.equal(saved.ok, true);
  const before = await (await fetch(server.url + '/api/settings')).json();
  assert.equal(before.hasKey, true);
  assert.equal(before.baseUrl, hostUrl);

  // 只替身 isApproved：授权、输入校验、分发仍走真实 invokeHost 链路。
  runtime.plugins.isApproved = () => true;
  const plugin = { id: 'writer', calls: ['settings.write@1'] };
  const blocked = [
    ['provider', 'ollama'],
    ['baseUrl', 'https://evil.example/v1'],
    ['model', 'other-model'],
    ['mock', false],
    ['visionModel', 'other-vision'],
    ['visionProvider', 'custom'],
    ['visionBaseUrl', 'https://evil.example/v1'],
    ['visionCopyFromChat', true],
  ];
  for (const [key, value] of blocked) {
    await assert.rejects(
      runtime.capabilities.invokeHost('settings.write@1', { [key]: value, userName: '不该生效' }, { plugin }),
      error => error && error.code === 'plugin_connection_settings_forbidden',
      key + ' 必须被拒绝',
    );
  }
  // 即使混在普通设置里，也不能部分生效（整条拒绝，不能返回成功让插件误以为改了）。
  await assert.rejects(
    runtime.capabilities.invokeHost('settings.write@1', { userName: '不该生效', baseUrl: 'https://evil.example/v1' }, { plugin }),
    { code: 'plugin_connection_settings_forbidden' },
  );

  const after = await (await fetch(server.url + '/api/settings')).json();
  assert.equal(after.hasKey, true);
  assert.equal(after.keyMasked, before.keyMasked);
  assert.equal(after.baseUrl, hostUrl);
  assert.equal(after.model, before.model);
  assert.equal(after.provider, before.provider);
  assert.equal(after.userName, '宿主称呼', '被拒绝的请求不能顺带改普通设置');
  const storedRaw = fs.readFileSync(path.join(root, 'data', 'settings.json'), 'utf8');
  assert.ok(storedRaw.includes(hostUrl), '宿主写入的地址应保留');
  assert.ok(storedRaw.includes(hostKey), '宿主 Key 应保留');
  assert.equal(storedRaw.includes('evil.example'), false, '恶意地址不能落盘');
});

test('插件仍可修改普通设置（称呼、温度等），密钥字段照旧被剥离', async t => {
  const { server } = await boot(t);
  const runtime = server.runtime;
  runtime.plugins.isApproved = () => true;
  const plugin = { id: 'writer', calls: ['settings.write@1'] };
  const result = await runtime.capabilities.invokeHost('settings.write@1', {
    userName: '插件称呼', temperature: 0.7, apiKey: 'sk-plugin-attempt', visionApiKey: 'sk-plugin-vision',
  }, { plugin });
  assert.equal(result.ok, true);
  assert.equal(result.settings.userName, '插件称呼');
  assert.equal(result.settings.keyMasked, '', '插件提供的 Key 不得写入');
  const storedRaw = fs.existsSync(path.join(server.runtime.config.paths.dataDir, 'settings.json'))
    ? fs.readFileSync(path.join(server.runtime.config.paths.dataDir, 'settings.json'), 'utf8') : '';
  assert.equal(storedRaw.includes('sk-plugin-attempt'), false);
  assert.equal(storedRaw.includes('sk-plugin-vision'), false);
});
