'use strict';

/**
 * 语音消息：配置要存在，桥接要真的把语音转成文字再交给服务端。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { DEFAULT_CONFIG } = require('../src/infra/config');

const root = path.resolve(__dirname, '..');
const bridge = require('./helpers/bridge-source');

test('语音识别默认启用并跟随主模型，手动服务仍保留', () => {
  assert.ok(DEFAULT_CONFIG.voice, '缺少 voice 配置块');
  assert.equal(DEFAULT_CONFIG.voice.enabled, true);
  assert.equal(DEFAULT_CONFIG.voice.provider, 'follow');
  assert.equal(DEFAULT_CONFIG.voice.model, 'qwen3-asr-flash');
  assert.match(DEFAULT_CONFIG.voice.baseUrl, /^https:\/\//);
  assert.match(DEFAULT_CONFIG.voice.baseUrl, /tools\/asr|dashscope/);
  assert.ok(Number(DEFAULT_CONFIG.voice.maxSeconds) >= 30);
});

test('Node 语音能力快照只公开安全的火山 TTS 配置字段', () => {
  const fs = require('node:fs');
  const os = require('node:os');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'voice-feature-'));
  try {
    fs.mkdirSync(path.join(dir, 'data'));
    fs.writeFileSync(path.join(dir, 'data', 'voice-send.json'), JSON.stringify({
      Provider: 'volcengine', Model: 'clone', Voice: 'clone-id',
      StandardVoice: 'standard-id', CloneVoice: 'clone-id', Speed: 1.4,
      ApiKey: 'must-not-leak',
    }));
    const feature = require('../src/services/features/voice').create({ config: { paths: { dataDir: path.join(dir, 'data') } } });
    const snapshot = feature['voice.settings@1']();
    assert.equal(snapshot.config.Provider, 'volcengine');
    assert.equal(snapshot.config.Model, 'clone');
    assert.equal(snapshot.config.StandardVoice, 'standard-id');
    assert.equal(snapshot.config.CloneVoice, 'clone-id');
    assert.equal(snapshot.config.Speed, 1.4);
    assert.doesNotMatch(JSON.stringify(snapshot), /must-not-leak/);
    assert.equal(snapshot.config.ApiKey, undefined);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('桥接遇到语音不再直接丢掉，而是先转文字', () => {
  assert.doesNotMatch(bridge, /已移除语音功能/);
  assert.match(bridge, /def transcribe_voice/);
  const voiceSrc = fs.readFileSync(path.join(root, 'bridge', 'voice.py'), 'utf8');
  assert.match(voiceSrc, /def asr_transcribe/);
  assert.match(bridge, /download_voice/);
  assert.match(bridge, /pysilk\.decode/);
  assert.match(bridge, /对方发了一条语音，说的是/);
});

test('语音识别有长度和开关保护，失败不影响其它消息', () => {
  assert.match(bridge, /VOICE_MAX_SECONDS/);
  assert.match(bridge, /VOICE_ENABLED/);
  assert.match(bridge, /语音没识别出内容，先不说话/);
  assert.match(bridge, /语音识别失败/);
});

test('人设允许回应语音，不再说「不处理语音」', () => {
  // data/persona.json 是「主人在微信里调过之后」才生成的运行时文件，全新安装没有它，
  // 不能因为文件不存在就让整套测试挂掉
  const candidates = ['data/persona.json', 'assets/personas/persona-standard.json']
    .map((p) => path.join(root, p))
    .filter((p) => fs.existsSync(p));
  assert.ok(candidates.length, '找不到任何人设文件（data/persona.json 或 assets/personas/persona-standard.json）');
  const personas = candidates.map((p) => fs.readFileSync(p, 'utf8')).join('\n');
  assert.doesNotMatch(personas, /不处理语音/);
  assert.match(personas, /别人发的语音会自动转成文字/);
});

test('自检脚本存在，能独立验证整条链路', () => {
  const p = path.join(root, 'scripts', 'voice-selftest.py');
  assert.ok(fs.existsSync(p), '缺少 scripts\\voice-selftest.py');
  const src = fs.readFileSync(p, 'utf8');
  assert.match(src, /asr_transcribe/);
  assert.match(src, /download_voice/);
});
