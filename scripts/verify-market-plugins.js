'use strict';

/**
 * 用宿主当前版本把市场目录整体复验一遍：哪个插件在新版本上会被拒，发布前就能看见。
 * 清单按自己声明的代次（appEpoch 默认 1 / appCompatibility 的每个 range）校验；
 * 显式传 appEpoch 时只验证那一个代次，避免把正式 1.x 的合法清单误报为不兼容。
 *
 * 为什么判定放在宿主、而不是市场 CI 里另写一份：清单规则只有一份
 * （src/services/pluginProtocol.js）。市场再实现一遍就会出现「两边都绿、装上却拒」，
 * 这正是之前兼容性问题的来源。
 *
 * 只做静态核对：读 index-v5.json 的清单和 packages 摘要，不执行插件代码、不联网。
 * ZIP 内容与目录是否一致由市场自己的 validate.py 负责，这里不重复解析 ZIP。
 */

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { validateManifest, validateThemeManifest } = require('../src/services/pluginProtocol');

const DEFAULT_INDEX = 'index-v5.json';
const SUPPORTED_APP_EPOCHS = Object.freeze([1, 2]);

const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));
const sha256 = (file) => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');

function describe(error) {
  // validateManifest 把具体原因放在 message 上（如 app_version_incompatible），
  // code 统一是 invalid_plugin_manifest，所以优先看 message。
  return error && error.message ? error.message : String(error);
}

/**
 * 目录同时服务两代宿主：顶层 appEpoch 缺省为 1，appCompatibility 的每个 range
 * 各自声明适用代次。调用方显式指定 appEpoch 时只验证那一个代次；否则尝试条目
 * 声明的每个代次——只支持正式 1.x（epoch 2）的合法清单不能被默认 epoch 1 误报。
 */
function candidateEpochs(manifest, appEpoch) {
  if (appEpoch !== undefined) return [appEpoch];
  if (Array.isArray(manifest.appCompatibility)) {
    const declared = [...new Set(manifest.appCompatibility
      .map(range => range && typeof range === 'object' ? range.appEpoch : undefined)
      .filter(epoch => SUPPORTED_APP_EPOCHS.includes(epoch)))];
    if (declared.length) return declared;
  }
  return SUPPORTED_APP_EPOCHS.includes(manifest.appEpoch) ? [manifest.appEpoch] : [1];
}

/** 单条目录条目：清单能不能过当前宿主，包文件还在不在、摘要对不对。 */
function verifyEntry(entry, { market, appVersion, appEpoch } = {}) {
  const reasons = [];
  const manifest = entry && typeof entry.manifest === 'object' ? entry.manifest : null;
  const identity = {
    id: manifest && typeof manifest.id === 'string' ? manifest.id : '',
    version: manifest && typeof manifest.version === 'string' ? manifest.version : '',
    level: manifest && Number.isInteger(manifest.level) ? manifest.level : null,
    kind: manifest?.kind === 'theme' ? 'theme' : (manifest ? 'plugin' : null),
  };
  if (!manifest) return { ...identity, ok: false, reasons: ['目录条目缺少 manifest 对象'] };

  let failure = null;
  let accepted = false;
  for (const epoch of candidateEpochs(manifest, appEpoch)) {
    try {
      const raw = Buffer.from(JSON.stringify(manifest));
      if (identity.kind === 'theme') validateThemeManifest(raw, { appVersion, appEpoch: epoch });
      else validateManifest(raw, { appVersion, appEpoch: epoch });
      accepted = true;
      break;
    } catch (error) {
      failure = failure || error;
    }
  }
  if (!accepted) reasons.push(describe(failure));

  const record = entry.package;
  if (!record || typeof record.path !== 'string' || !record.path) {
    reasons.push('目录条目缺少 package.path');
  } else {
    const root = path.resolve(market);
    const file = path.resolve(root, record.path);
    // 目录数据来自市场仓库，仍然当不可信输入处理：不允许用 ../ 指到仓库外面。
    if (file !== root && !file.startsWith(root + path.sep)) {
      reasons.push('package.path 越界');
    } else if (!fs.existsSync(file) || !fs.statSync(file).isFile()) {
      reasons.push(`包文件不存在：${record.path}`);
    } else {
      const bytes = fs.statSync(file).size;
      if (typeof record.bytes === 'number' && record.bytes !== bytes) reasons.push('包大小与目录声明不一致');
      if (typeof record.sha256 === 'string' && sha256(file) !== record.sha256.toLowerCase()) {
        reasons.push('包摘要与目录声明不一致');
      }
      if (identity.id && identity.version) {
        const expected = `${identity.id}-${identity.version}.zip`;
        if (path.basename(file) !== expected) reasons.push(`包文件名应为 ${expected}`);
      }
    }
  }
  return { ...identity, ok: reasons.length === 0, reasons };
}

/**
 * 复验整个目录。条目按插件等级和主题类型统计，方便看出新版本会伤到哪一类扩展。
 * personas 走另一个目录，这里只处理 index-v5.json 的功能插件与主题。
 */
function verifyMarket(root, { appVersion, appEpoch, index = DEFAULT_INDEX } = {}) {
  const market = path.resolve(root);
  const manifestPath = path.join(market, index);
  const entries = readJson(manifestPath);
  if (!Array.isArray(entries)) throw new Error(`${index} 必须是数组`);
  const results = entries.map((entry) => verifyEntry(entry, { market, appVersion, appEpoch }));
  const levels = {};
  for (const row of results) {
    const key = row.kind === 'theme' ? 'theme' : row.level === null ? 'unknown' : String(row.level);
    levels[key] = (levels[key] || 0) + 1;
  }
  return {
    kernelVersion: appVersion,
    index,
    checked: results.length,
    compatible: results.filter((row) => row.ok).length,
    incompatible: results.filter((row) => !row.ok),
    levels,
  };
}

function formatSummary(report) {
  const lines = [
    `宿主 ${report.kernelVersion} 复验 ${report.index}：${report.checked} 个条目，`
      + `${report.compatible} 个可用，${report.incompatible.length} 个会被拒。`,
    `按类型：${Object.entries(report.levels).map(([level, count]) => `${level === 'theme' ? '主题' : `${level} 级`} ${count} 个`).join('，')}`,
  ];
  for (const row of report.incompatible) {
    lines.push(`- ${row.id || '(无 id)'}@${row.version || '(无版本)'}：${row.reasons.join('；')}`);
  }
  if (!report.incompatible.length) lines.push('全部条目都能通过当前宿主的清单校验。');
  return lines.join('\n');
}

function main(argv) {
  let market = null;
  let json = null;
  let index = DEFAULT_INDEX;
  let failOnIncompatible = false;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--market') market = argv[++i];
    else if (arg === '--json') json = argv[++i];
    else if (arg === '--index') index = argv[++i];
    else if (arg === '--fail-on-incompatible') failOnIncompatible = true;
    else throw new Error(`未知参数：${arg}`);
  }
  if (!market) throw new Error('用法：node scripts/verify-market-plugins.js --market <市场仓库> [--json <输出>] [--index index-v5.json] [--fail-on-incompatible]');
  const appVersion = readJson(path.join(__dirname, '..', 'package.json')).version;
  const report = verifyMarket(market, { appVersion, index });
  console.log(formatSummary(report));
  if (json) {
    fs.mkdirSync(path.dirname(path.resolve(json)), { recursive: true });
    fs.writeFileSync(path.resolve(json), JSON.stringify({ ...report, verifiedAt: new Date().toISOString() }, null, 2) + '\n');
  }
  // 默认只报告：市场 PR 不该因为某个第三方插件还没跟上就被挡住。
  // 需要卡门禁时再显式加 --fail-on-incompatible。
  return failOnIncompatible && report.incompatible.length ? 2 : 0;
}

module.exports = { verifyEntry, verifyMarket, formatSummary, DEFAULT_INDEX };
if (require.main === module) {
  try { process.exitCode = main(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
