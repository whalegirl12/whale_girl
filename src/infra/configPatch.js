'use strict';

const fs = require('node:fs');
const { loadConfig, DEFAULT_CONFIG } = require('./config');
const { getByPath } = require('./objpath');
const { describeError } = require('./errors');
const { replaceFileAtomicSync } = require('./atomicFile');
const {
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
} = require('./configWriter');
// 顶层依赖：persona/store 只依赖 configWriter，不再反向 require 本模块（M-10）。
const personaStore = require('../persona/store');

/* ------------------------------------------------------------------ */
/* 设置接口：直接读写 config.json（改完立刻生效，不用重启）            */
/* ------------------------------------------------------------------ */

// 这些路径设置接口会写进 data/settings.json，而它的优先级高于 config.json
const SETTINGS_SHADOW = {
  // 切服务商时旧 Key/地址/模型不能继续盖住新 provider，否则会拿 A 的 Key 打 B。
  provider: ['provider', 'apiKey', 'baseUrl', 'model', 'thinking'],
  'deepseek.provider': ['provider', 'apiKey', 'baseUrl', 'model', 'thinking'],
  'deepseek.apiKey': ['apiKey'],
  'deepseek.baseUrl': ['baseUrl'],
  'deepseek.model': ['model'],
  'deepseek.temperature': ['temperature'],
  'deepseek.thinking': ['thinking'],
  'deepseek.mock': ['mock'],
  'persona.ownerName': ['userName'],
};

/** 给界面看的配置：去掉内部字段，密钥留空但告诉它「配没配」 */
function publicConfig(config) {
  const internal = new Set(['env', 'paths', 'root', 'configExists', 'configError']);
  const out = JSON.parse(JSON.stringify(config, (k, v) => (internal.has(k) ? undefined : v)));
  if (out.wechat) delete out.wechat.quoteReply;
  // env 是「进程环境变量 + config.json 的 env 段」的合体，不能整份吐给界面；
  // 但时区/地点是用户设置，必须让设置页读得到。只回这三个安全字段。
  const envCfg = (config && config.env) || {};
  out.env = {
    location: String(envCfg.location || ''),
    timezone: String(envCfg.timezone || ''),
    autoDetect: envCfg.autoDetect !== false,
  };
  const secrets = {};
  const secretMasks = {};
  for (const p of SECRET_PATHS) {
    const v = getByPath(config, p);
    secrets[p] = Boolean(v && String(v).trim());
    secretMasks[p] = require('./config').maskKey(v);
    try { setByPath(out, p, ''); } catch { /* 没有这段就算了 */ }
  }
  return { config: out, secrets, secretMasks };
}

/** 把 settings.json 里会「盖住」刚改的字段清掉，否则界面上改了 config.json 却不生效 */
function clearSettingsShadow(runtime, paths) {
  const file = runtime.config.paths.settingsFile;
  let cur;
  try {
    cur = JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')) || {};
  } catch {
    return [];
  }
  const cleared = [];
  for (const p of paths) {
    for (const key of SETTINGS_SHADOW[p] || []) {
      if (Object.prototype.hasOwnProperty.call(cur, key)) {
        delete cur[key];
        cleared.push('settings.' + key);
      }
    }
    if (p.startsWith('group.')) {
      const gk = p.slice('group.'.length);
      if (isPlainObject(cur.group) && Object.prototype.hasOwnProperty.call(cur.group, gk)) {
        delete cur.group[gk];
        cleared.push('settings.group.' + gk);
        if (!Object.keys(cur.group).length) delete cur.group;
      }
    }
  }
  if (cleared.length) {
    try {
      replaceFileAtomicSync(file, JSON.stringify(cur, null, 2), 'utf8');
    } catch (err) {
      runtime.logger?.error?.('清理 settings.json 覆盖项失败：' + describeError(err));
      // 没真正清掉就返回空，调用方不会假装“已清掉旧覆盖项”。
      return [];
    }
  }
  return cleared;
}

/**
 * 把新读到的配置合并进**原来那个 config 对象**。
 *
 * bot / llm / gateways 都是拿着 config 的引用构造的，只有原地改才不会出现
 *「配置文件改了、某些模块还拿着旧值」的半新半旧状态。
 */
function mergeConfigInPlace(target, src) {
  for (const [key, value] of Object.entries(src || {})) {
    if (key === 'paths' || key === 'root' || key === 'configExists') continue;
    // 配置来自可编辑的 config.json / 接口 patch：__proto__ 这类键会把原型链改掉。
    if (key === '__proto__' || key === 'constructor' || key === 'prototype') continue;
    // env 比较特殊：它是「进程环境变量（原型）+ config.json 的 env 段（自有键）」。
    // 不能整段跳过，否则启动器把 env.timezone 存进 config.json 后运行时读不到；
    // 也不能整段替换，否则会丢掉 process.env 的原型视图。只同步自有键。
    if (key === 'env') {
      if (!isPlainObject(target.env)) target.env = {};
      for (const envKey of Object.keys(target.env)) {
        if (!Object.prototype.hasOwnProperty.call(value || {}, envKey)) delete target.env[envKey];
      }
      for (const [envKey, envValue] of Object.entries(value || {})) {
        if (envKey === '__proto__' || envKey === 'constructor' || envKey === 'prototype') continue;
        target.env[envKey] = envValue;
      }
      continue;
    }
    const cur = target[key];
    const both = isPlainObject(value) && isPlainObject(cur);
    if (both) mergeConfigInPlace(cur, value);
    else target[key] = value;
  }
  return target;
}

function reloadRuntimeConfig(runtime) {
  const next = loadConfig({ root: runtime.config.root, env: runtime.config.env, readOnly: runtime.offlineConfiguration === true });
  // 人设另存在 persona.json；重载时必须与启动时一样合并，否则改称呼会把名字盖回默认。
  personaStore.apply(next, personaStore.load(next));
  const result = mergeConfigInPlace(runtime.config, next);
  // 预算/关系开关是记忆裁剪的输入，热更新后必须让 Store 重算 plan。
  try { runtime.store?.replan?.(runtime.config); } catch { /* 预算重算失败不阻断配置保存 */ }
  // envContext 从关到开时，启动时跳过的地点探测要重新启动。
  try {
    // 离线设置进程没有启动内核，不能借保存配置自动启动定位或联网探测。
    if (runtime.offlineConfiguration !== true) {
      if (runtime.stopLocationProbe) runtime.stopLocationProbe();
      runtime.stopLocationProbe = runtime.locationProbe.startAutoProbe(runtime.config, { logger: runtime.logger });
    }
  } catch { /* 探测失败不影响对话 */ }
  runtime.momentsPublisher?.reconcile();
  // API 保存与文件监听走同一次调度，避免某条入口遗漏热重载副作用。
  runtime.moments?.startAutoRead?.();
  runtime.momentAutoComment?.reconcile?.();
  runtime.stickerService?.reconcile();
  if (runtime.llm && typeof runtime.llm.reload === 'function') runtime.llm.reload();
  return result;
}

/** 把接口提交的 { "persona.name": "新名字" } 写进 config.json 并立刻生效 */
function applyConfigPatch(runtime, patch) {
  const file = runtime.config.paths.configFile;
  const raw = readRawConfig(file);
  const pending = prepareConfigPatch(runtime.config, patch);
  const changed = pending.map(([p]) => p);
  if (!changed.length) return { changed, cleared: [] };
  writeConfigPatch(file, raw, pending);
  const cleared = clearSettingsShadow(runtime, changed);
  reloadRuntimeConfig(runtime);
  runtime.logger.info(`设置接口保存了配置：${changed.join('、')}${cleared.length ? `（同时清了 ${cleared.join('、')}，让改动真的生效）` : ''}`);
  return { changed, cleared };
}

/**
 * 删除密钥：普通 patch 的「空值 = 不改」不能用来清 Key，所以单独走这个入口。
 * 只允许 SECRET_PATHS，避免接口被拿来删任意配置。config.json 和
 * data/settings.json 同路径上的值都会删掉，防止旧覆盖项把 Key 又盖回来。
 */
function clearSecrets(runtime, paths) {
  const list = (Array.isArray(paths) ? paths : [])
    .map((p) => String(p == null ? '' : p).trim())
    .filter(Boolean);
  if (!list.length) throw Object.assign(new Error('要指定要清除的密钥字段'), { statusCode: 400 });
  for (const p of list) {
    if (!SECRET_PATHS.has(p)) {
      throw Object.assign(new Error('不允许清除这个字段：' + p), { statusCode: 400 });
    }
    pathParts(p);
  }

  const file = runtime.config.paths.configFile;
  const raw = readRawConfig(file);
  let changed = false;
  for (const p of list) {
    if (deleteByPath(raw, p)) {
      pruneEmptyParents(raw, p);
      changed = true;
    }
  }
  if (changed) replaceFileAtomicSync(file, JSON.stringify(raw, null, 2) + '\n', 'utf8');

  // settings.json 只有同路径的旧覆盖项才删；不去猜顶层 apiKey，免得误删聊天 Key。
  const settingsFile = runtime.config.paths.settingsFile;
  try {
    const st = readRawConfig(settingsFile);
    let settingsChanged = false;
    for (const p of list) {
      if (deleteByPath(st, p)) {
        pruneEmptyParents(st, p);
        settingsChanged = true;
      }
      // 语音 Key 还有两处旧存放位置：settings.voiceApiKey / settings.keys.voice。
      // 只清 voice.apiKey 时一并删掉，避免界面已关、桥接又捡起旧 Key。
      if (p === 'voice.apiKey') {
        if (Object.prototype.hasOwnProperty.call(st, 'voiceApiKey')) {
          delete st.voiceApiKey;
          settingsChanged = true;
        }
        if (isPlainObject(st.keys) && Object.prototype.hasOwnProperty.call(st.keys, 'voice')) {
          delete st.keys.voice;
          if (!Object.keys(st.keys).length) delete st.keys;
          settingsChanged = true;
        }
      }
    }
    if (settingsChanged) replaceFileAtomicSync(settingsFile, JSON.stringify(st, null, 2), 'utf8');
  } catch { /* 没有 settings.json 或写不了：config 已经清掉，运行时会以后者为准 */ }

  reloadRuntimeConfig(runtime);
  runtime.logger?.info?.('清除了密钥：' + list.join('、'));
  return { cleared: list };
}

/** 默认值：按点号路径从 DEFAULT_CONFIG 里取（没有这一项就返回 undefined） */
function defaultOf(dotted) {
  return getByPath(DEFAULT_CONFIG, dotted);
}

/**
 * 「恢复默认」：把传进来的字段写回 DEFAULT_CONFIG 里的值。
 *
 * 默认值只从这里取一份 —— 启动器要是自己抄一遍，抄的那份迟早和 config.js 对不上，
 * 用户点了「恢复默认」却拿到个看不见的旧值。只动传进来的字段：别的配置、
 * 密钥（SECRET_PATHS）和 data/ 里的聊天记忆一概不碰。
 *
 * @param {object} runtime 运行时（config / logger / paths）
 * @param {string[]} paths 要恢复的字段名，比如 ['group.requireAt', 'deepseek.temperature']
 * @returns {{changed:string[], cleared:string[], unknown:string[]}} unknown = 不认识的字段（不是可恢复项）
 */
function resetConfig(runtime, paths) {
  if (!Array.isArray(paths) || paths.length === 0) {
    throw Object.assign(new Error('要指定恢复哪些字段（paths 不能为空）'), { statusCode: 400 });
  }
  const patch = {};
  const unknown = [];
  for (const raw of paths) {
    const p = String(raw == null ? '' : raw).trim();
    if (!p) continue;
    // 密钥不给重置：界面上看不到已存的 Key，「恢复默认」顺手把它清掉是灾难
    if (SECRET_PATHS.has(p)) { unknown.push(p); continue; }
    const def = defaultOf(p);
    if (def === undefined) { unknown.push(p); continue; }
    patch[p] = JSON.parse(JSON.stringify(def));
  }
  if (!Object.keys(patch).length) return { changed: [], cleared: [], unknown };
  const out = applyConfigPatch(runtime, patch);
  return { changed: out.changed, cleared: out.cleared, unknown };
}

/** 监听 config.json：手动改完存盘就生效，不用再重启服务。 */
function watchConfigFile(runtime) {
  // 测试/沙箱里 fs.watch 可能不可用，允许关掉（config.watchConfig=false）
  if (runtime.config.watchConfig === false) return;
  const file = runtime.config.paths.configFile;
  let timer = null;
  try {
    const watcher = fs.watch(file, () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => {
        timer = null;
        try {
          readRawConfig(file, false); // 文件损坏或消失都不能覆盖内存里的好配置。
          reloadRuntimeConfig(runtime);
          runtime.logger.info('config.json 已重新加载（改动已生效，不用重启）');
        } catch (err) {
          runtime.logger.warn('config.json 改了但没读成功，先按老配置跑：' + describeError(err));
        }
      }, 250);
    });
    watcher.unref?.();
    // 目录被删/改名时 fs.watch 会 emit('error')，不接住就会把整个进程带崩
    // （沙箱/临时目录里实测：EPERM 直接 throw）。监听失效不该影响服务本身。
    watcher.on?.('error', (err) => {
      runtime.logger.warn('停止监听 config.json（' + describeError(err) + '）；手动改完请重启服务');
      try { watcher.close(); } catch { /* ignore */ }
      runtime.configWatcher = null;
    });
    runtime.configWatcher = watcher;
    runtime.stopConfigWatch = () => { if (timer) clearTimeout(timer); timer = null; watcher.close(); };
  } catch (err) {
    runtime.logger.warn('监听 config.json 失败（手动改完记得重启服务）：' + describeError(err));
  }
}

module.exports = {
  SETTINGS_SHADOW,
  SECRET_PATHS,
  isPlainObject,
  getByPath,
  setByPath,
  coerceValue,
  flattenPatch,
  publicConfig,
  clearSettingsShadow,
  mergeConfigInPlace,
  applyConfigPatch,
  clearSecrets,
  saveConfigPatch,
  defaultOf,
  resetConfig,
  watchConfigFile,
};
