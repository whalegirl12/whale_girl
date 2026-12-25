'use strict';

/**
 * 配置补丁的底层读写（不依赖 persona）。
 *
 * 为什么单独成模块：persona/store.js 保存人设时要把归属 config.json 的字段写回去，
 * 而 infra/configPatch.js 重载配置时又要把 persona.json 合并进来。以前两边都在函数体
 * 里按需 require 对方，形成 configPatch ↔ persona/store 的循环（M-10）。把只依赖
 * config / configSchema / features 的「校验补丁 → 写 config.json → 同步内存配置」
 * 下沉到这里后，依赖方向固定为：
 *   configPatch → persona/store → configWriter
 *   configPatch → configWriter
 * 不再有回边；configPatch 继续把旧导出原样转发，现有调用方不受影响。
 */

const fs = require('node:fs');
const path = require('node:path');
const { DEFAULT_CONFIG } = require('./config');
const configSchema = require('./configSchema');
const features = require('./features');
const { parseBoolean, parseNumber } = require('./configValues');
const { getByPath } = require('./objpath');
const time = require('./time');
const { replaceFileAtomicSync } = require('./atomicFile');

// 密钥类：接口只报「已设置 / 没配」，留空提交表示「不改」
const SECRET_PATHS = new Set([
  'deepseek.apiKey',
  'vision.apiKey',
  'voice.apiKey',
  'websearch.deepseek.apiKey',
  'websearch.tavily.apiKey',
  'websearch.qwen.apiKey',
  'websearch.zhihu.accessSecret',
  'gateway.wechat.inboundToken',
  'admin.spell',
]);

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

function pathParts(dotted) {
  const parts = String(dotted).split('.').filter(Boolean);
  if (!parts.length) throw new Error('空的字段名');
  for (const p of parts) {
    if (p.startsWith('_') || p === '__proto__' || p === 'constructor' || p === 'prototype') {
      throw new Error('不允许改这个字段：' + dotted);
    }
  }
  return parts;
}

function setByPath(obj, dotted, value) {
  const parts = pathParts(dotted);
  let cur = obj;
  for (let i = 0; i < parts.length - 1; i += 1) {
    if (!isPlainObject(cur[parts[i]])) cur[parts[i]] = {};
    cur = cur[parts[i]];
  }
  cur[parts[parts.length - 1]] = value;
  return obj;
}

/** 删掉点号路径上的字段；父级不存在时返回 false。 */
function deleteByPath(obj, dotted) {
  const parts = pathParts(dotted);
  let cur = obj;
  for (let i = 0; i < parts.length - 1; i += 1) {
    if (!isPlainObject(cur[parts[i]])) return false;
    cur = cur[parts[i]];
  }
  const last = parts[parts.length - 1];
  if (!Object.prototype.hasOwnProperty.call(cur, last)) return false;
  delete cur[last];
  return true;
}

/** 清空一个对象里已经空的父级（只处理路径上的中间层，别把用户其它字段带走）。 */
function pruneEmptyParents(obj, dotted) {
  const parts = pathParts(dotted);
  const stack = [];
  let cur = obj;
  for (let i = 0; i < parts.length - 1; i += 1) {
    if (!isPlainObject(cur[parts[i]])) return;
    stack.push([cur, parts[i]]);
    cur = cur[parts[i]];
  }
  for (let i = stack.length - 1; i >= 0; i -= 1) {
    const [parent, key] = stack[i];
    if (isPlainObject(parent[key]) && Object.keys(parent[key]).length === 0) delete parent[key];
  }
}

function specOf(dotted) {
  if (Object.prototype.hasOwnProperty.call(configSchema.FIELDS, dotted)) return configSchema.FIELDS[dotted];
  if (features.REGISTRY.some(entry => entry.path === dotted)) return { type: 'bool' };
  return undefined;
}

/** 按现有配置的类型把接口送来的值转成正确类型（数字/开关/数组/JSON） */
function coerceValue(config, dotted, value) {
  const cur = getByPath(config, dotted);
  const spec = specOf(dotted);
  const fallback = getByPath(DEFAULT_CONFIG, dotted);
  if (spec?.type === 'bool' || typeof cur === 'boolean' || typeof fallback === 'boolean') {
    const on = parseBoolean(value);
    if (on === undefined) throw new Error('「' + dotted + '」要填 true / false');
    return on;
  }
  if (spec?.type === 'int' || spec?.type === 'float' || typeof cur === 'number' || typeof fallback === 'number') {
    const n = parseNumber(value);
    if (n === undefined) throw new Error('「' + dotted + '」要填数字');
    return n;
  }
  if (Array.isArray(cur)) {
    if (Array.isArray(value)) return value.map((x) => String(x).trim()).filter(Boolean);
    return String(value == null ? '' : value).split(/[\n,]/).map((x) => x.trim()).filter(Boolean);
  }
  if (isPlainObject(cur)) {
    if (isPlainObject(value)) return value;
    try {
      return JSON.parse(String(value));
    } catch {
      throw new Error('「' + dotted + '」要填合法的 JSON');
    }
  }
  if (value === null || value === undefined) return '';
  return String(value);
}

/**
 * 时间类字段统一在这里落成规范形式：
 * - diary.time：9:00 → 09:00
 * - care.windows：09:00~12:00、09:00到12:00 → 09:00-12:00
 * 非法值不在这里改，交给 configSchema 报错，避免“静默变成默认值”。
 */
function normalizeBySpec(value, spec) {
  if (!spec) return value;
  if (spec.type === 'clock') {
    const minutes = time.parseClock(value);
    return minutes === null ? value : time.formatClock(minutes);
  }
  if (spec.type === 'windows') {
    if (time.invalidWindows(value).length) return value;
    return time.normalizeWindows(value);
  }
  if (spec.type === 'timezone') return String(value == null ? '' : value).trim();
  return value;
}

/**
 * 把「整段对象」形式的补丁摊平成点号路径。
 *
 * 启动器人设页保存的是 `{ group: { requireAt: false } }`，以前直接被当成
 * 「group = {requireAt:false}」整段覆盖写进 config.json —— 同一个段里的
 * freeChat / freeChatChance / cooldownSec 全被抹掉，表现就是「改了一个，
 * 别的群聊设置全失效」。这里只在「schema 认识这个段的子字段」时摊平，
 * 其余（比如 gateway.wechat.outboundHeaders 这种真正的 JSON 字段）原样保留。
 */
function flattenPatch(patch, prefix = '', out = {}) {
  const fields = [...Object.keys(configSchema.FIELDS), ...features.REGISTRY.map(entry => entry.path)];
  for (const [key, value] of Object.entries(patch)) {
    const dotted = prefix ? `${prefix}.${key}` : key;
    if (!dotted.trim()) continue;
    pathParts(dotted);
    const expandable = !specOf(dotted) && fields.some(field => field.startsWith(dotted + '.'));
    if (isPlainObject(value) && expandable) flattenPatch(value, dotted, out);
    else out[dotted] = value;
  }
  return out;
}

function readRawConfig(file, allowMissing = true) {
  try {
    const raw = JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
    if (!isPlainObject(raw)) throw new Error('顶层不是 JSON 对象');
    return raw;
  } catch (err) {
    // 只有「文件不存在」（首次运行）才从 {} 起步；JSON 坏了 / 没权限一律拒绝写入，
    // 否则启动器每点一次保存就把整份 config.json 覆盖成「只有本次改的字段」。
    if (allowMissing && err && err.code === 'ENOENT') return {};
    throw Object.assign(
      new Error(`config.json 读不出来（${(err && err.message) || err}），已拒绝保存，免得把整份配置覆盖掉。先手工修好 config.json 再改设置。`),
      { statusCode: 500 }
    );
  }
}

function prepareConfigPatch(config, patch) {
  if (!isPlainObject(patch)) throw Object.assign(new Error('patch 要是 { 字段名: 新值 } 这样的对象'), { statusCode: 400 });
  try { patch = flattenPatch(patch); }
  catch (err) { throw Object.assign(err, { statusCode: 400 }); }
  const pending = [];
  const errors = [];
  for (const [dotted, value] of Object.entries(patch)) {
    const p = String(dotted || '').trim();
    if (!p || p === 'wechat.quoteReply') continue;
    // 密钥留空 = 不改（界面上看不到已存的 Key，不能一保存就把它清了）
    if (SECRET_PATHS.has(p) && p !== 'admin.spell' && (value === '' || value === null || value === undefined)) continue;
    try {
      const spec = specOf(p);
      const next = normalizeBySpec(coerceValue(config, p, value), spec);
      if (spec) {
        const message = configSchema.checkValue(next, spec);
        if (message) throw new Error(message);
      }
      pending.push([p, next]);
    } catch (err) { errors.push(p + '：' + err.message); }
  }
  // 群聊最大等待不能小于安静窗口，否则后者永远等不到。
  const touchesSettle = pending.some(([p]) => p === 'chat.messageSettleMs' || p === 'chat.groupMaxBatchWaitMs');
  if (touchesSettle) {
    const effective = (dotted, fallback) => {
      const hit = pending.find(([p]) => p === dotted);
      const value = getByPath(config, dotted);
      return hit ? hit[1] : (value === undefined ? fallback : value);
    };
    const settleMs = Number(effective('chat.messageSettleMs', DEFAULT_CONFIG.chat.messageSettleMs));
    const maxWaitMs = Number(effective('chat.groupMaxBatchWaitMs', DEFAULT_CONFIG.chat.groupMaxBatchWaitMs));
    if (maxWaitMs < settleMs) errors.push('chat.groupMaxBatchWaitMs：群聊最大等待不能小于连续消息等待');
  }
  // 校验先于落盘：填错了就整批拒绝，别出现「改了一半」的状态
  if (errors.length) {
    throw Object.assign(new Error('配置没保存：' + errors.join('；')), { statusCode: 400 });
  }
  return pending;
}

function writeConfigPatch(file, raw, pending) {
  for (const [p, next] of pending) setByPath(raw, p, next);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  replaceFileAtomicSync(file, JSON.stringify(raw, null, 2) + '\n', 'utf8');
}

/**
 * 没有 runtime 的写入版：按当前 config 对象写 config.json，并原地生效。
 * 给「人设调教 / 群聊开关」这类不经过 HTTP 的调用方用（以前它们只写 data/persona.json，
 * 结果重启时被启动流程盖回旧值，用户看到的就是「设置无效」）。
 */
function saveConfigPatch(config, patch) {
  if (!isPlainObject(config)) throw new Error('缺少 config 对象');
  const file = config.paths && config.paths.configFile;
  if (!file) throw new Error('找不到 config.json 路径');
  const pending = prepareConfigPatch(config, patch || {});
  if (!pending.length) return [];
  const raw = readRawConfig(file);
  // 先落盘成功，再改进程内存；磁盘失败时不能留下“内存新值、磁盘旧值”。
  writeConfigPatch(file, raw, pending);
  for (const [dotted, next] of pending) setByPath(config, dotted, next);
  return pending.map(([dotted]) => dotted);
}

module.exports = {
  SECRET_PATHS,
  isPlainObject,
  pathParts,
  setByPath,
  deleteByPath,
  pruneEmptyParents,
  coerceValue,
  flattenPatch,
  prepareConfigPatch,
  readRawConfig,
  writeConfigPatch,
  saveConfigPatch,
};
