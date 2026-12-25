'use strict';

/**
 * 公告契约测试。
 *
 * 公告是「改远端 JSON 就生效」的功能，没有后端、没有发版闸门，所以规则一旦漂移，用户侧
 * 就是直接可见的错：弹窗太多、链接跳出白名单、撤不掉的旧公告、旧版本误读新字段。
 * 这里两件事一起守：
 *   1. website/content/announcements.json 本身符合 JSON 规格（字段 / 枚举 / 长度 / 白名单）；
 *
 * 只读文件、不联网：改坏 JSON 或删掉关键常量，测试立刻红。
 * 公告的完整端到端行为（弹窗时机、已读、铃铛）由启动器 C# 回归负责，这里只守静态契约。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

const FEED = 'website/content/announcements.json';

const ACTIONS = ['none', 'open_url', 'check_update'];
const LEVELS = ['info', 'warn', 'critical'];
// 与 AnnouncementFeed.AllowedUrlHosts 一致：公告里唯一有副作用的动作是打开链接。
const URL_HOSTS = ['github.com', 'raw.githubusercontent.com', 'wgirl.zyyc.cc', 'afdian.com'];
// 拉取源的主机名（GitHub 直连 / 镜像 / CDN / 自家官网 / 发布页资产）。

const ID_RE = /^[a-z0-9][a-z0-9._-]{0,63}$/;
const VERSION_RE = /^[vV]?\d+(?:\.\d+){1,3}$/;
const ISO_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

const isInt = (value) => typeof value === 'number' && Number.isInteger(value);
const isPositiveInt = (value) => isInt(value) && value > 0;

function isIso(value) {
  return typeof value === 'string' && ISO_RE.test(value) && !Number.isNaN(Date.parse(value));
}

function hostAllowed(host) {
  const normalized = String(host || '').toLowerCase();
  return URL_HOSTS.some((allowed) => normalized === allowed || normalized.endsWith('.' + allowed));
}

/** 返回 '' 表示合格，否则返回原因（与 AnnouncementFeed.IsAllowedUrl 的判定一致）。 */
function urlError(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    return '不是合法 URL';
  }
  if (url.protocol !== 'https:') return '必须是 https';
  if (url.username || url.password) return '不能带 userinfo';
  if (url.port !== '' && url.port !== '443') return '端口必须是 443';
  if (!hostAllowed(url.hostname)) return `host 不在白名单（${url.hostname}）`;
  return '';
}

// 客户端展示前会清洗控制字符 / 双向文本标记；title 压成单行，body 保留换行。
const CONTROL = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]/g;

function cleanTitle(value) {
  if (typeof value !== 'string') return '';
  return value.replace(CONTROL, '').replace(/[\r\n\t]/g, ' ').trim();
}

function cleanBody(value) {
  if (typeof value !== 'string') return '';
  return value.replace(CONTROL, '').trim();
}

/**
 * 按规格校验一份公告 feed，返回错误列表（空数组 = 合格）。
 * 只看格式，不看发布策略；所有长度都按客户端清洗后的长度算。
 */
function validateFeed(feed) {
  const errors = [];
  const bad = (message) => errors.push(message);

  if (!feed || typeof feed !== 'object' || Array.isArray(feed)) {
    bad('顶层必须是 JSON 对象');
    return errors;
  }
  if (feed.schema !== 1) bad(`schema 必须是 1（实际 ${JSON.stringify(feed.schema)}）`);
  if (!isPositiveInt(feed.manifest_version)) bad('manifest_version 必须是正整数');
  if (!isIso(feed.updated_at)) bad('updated_at 必须是可解析的 ISO8601 字符串');
  if (typeof feed.kill !== 'boolean') bad('kill 必须是布尔');

  const config = feed.config;
  if (!config || typeof config !== 'object' || Array.isArray(config)) {
    bad('config 必须是对象');
  } else {
    if (config.popups_enabled !== undefined && typeof config.popups_enabled !== 'boolean') {
      bad('config.popups_enabled 必须是布尔');
    }
    if (config.max_popups_per_launch !== undefined
      && (!isInt(config.max_popups_per_launch) || config.max_popups_per_launch < 0 || config.max_popups_per_launch > 20)) {
      bad('config.max_popups_per_launch 必须是 0～20 的整数（客户端本地钳制上限）');
    }
    if (config.popup_delay_ms !== undefined
      && (!isInt(config.popup_delay_ms) || config.popup_delay_ms < 0 || config.popup_delay_ms > 10000)) {
      bad('config.popup_delay_ms 必须是 0～10000 的整数（客户端本地钳制）');
    }
  }

  if (!Array.isArray(feed.announcements)) {
    bad('announcements 必须是数组');
    return errors;
  }

  const ids = new Set();
  feed.announcements.forEach((item, index) => {
    const where = `announcements[${index}]`;
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      bad(`${where} 必须是对象`);
      return;
    }

    if (typeof item.id !== 'string' || !ID_RE.test(item.id)) {
      bad(`${where}.id 不符合 ${ID_RE}（实际 ${JSON.stringify(item.id)}）`);
    } else if (ids.has(item.id)) {
      bad(`${where}.id 与其他条目重复：${item.id}`);
    } else {
      ids.add(item.id);
    }

    const title = cleanTitle(item.title);
    if (title.length === 0) bad(`${where}.title 必填`);
    else if (title.length > 60) bad(`${where}.title 清洗后 ${title.length} 字符，超过 60`);

    const body = cleanBody(item.body);
    if (body.length === 0) bad(`${where}.body 必填`);
    else if (body.length > 400) bad(`${where}.body 清洗后 ${body.length} 字符，超过 400`);

    if (item.level !== undefined && !LEVELS.includes(item.level)) {
      bad(`${where}.level 只能是 ${LEVELS.join(' / ')}（实际 ${JSON.stringify(item.level)}）`);
    }
    if (item.action !== undefined && !ACTIONS.includes(item.action)) {
      bad(`${where}.action 只能是 ${ACTIONS.join(' / ')}（实际 ${JSON.stringify(item.action)}）`);
    }
    if (item.action === 'open_url') {
      if (typeof item.url !== 'string') {
        bad(`${where}.url 在 action=open_url 时必填`);
      } else {
        const reason = urlError(item.url);
        if (reason) bad(`${where}.url ${reason}`);
      }
    }
    if (item.published_at !== undefined && !isIso(item.published_at)) {
      bad(`${where}.published_at 必须是可解析的 ISO8601 字符串`);
    }
    for (const field of ['min_version', 'max_version']) {
      if (item[field] !== undefined && (typeof item[field] !== 'string' || !VERSION_RE.test(item[field]))) {
        bad(`${where}.${field} 必须是 2～4 段数字版本号（可带 v 前缀）`);
      }
    }
    if (item.epoch !== undefined && !(isInt(item.epoch) && item.epoch > 0)) {
      bad(`${where}.epoch 必须是 >0 的整数`);
    }
    if (item.priority !== undefined && !isInt(item.priority)) {
      bad(`${where}.priority 必须是整数`);
    }
  });

  return errors;
}

function baseFeed(overrides = {}) {
  return {
    schema: 1,
    manifest_version: 1,
    updated_at: '2026-11-24T00:00:00Z',
    kill: false,
    config: { popups_enabled: true, max_popups_per_launch: 3, popup_delay_ms: 1200 },
    announcements: [],
    ...overrides,
  };
}

function baseAnnouncement(overrides = {}) {
  return { id: 'notice-1', title: '标题', body: '正文', ...overrides };
}

test('website/content/announcements.json 符合公告 JSON 规格', () => {
  const file = path.join(root, FEED);
  assert.ok(fs.existsSync(file), `${FEED} 不存在：公告数据文件必须随仓库提交`);

  let feed;
  assert.doesNotThrow(() => { feed = JSON.parse(read(FEED)); }, `${FEED} 不是合法 JSON`);
  const errors = validateFeed(feed);
  assert.deepEqual(errors, [], `公告 feed 不符合规格：\n  ${errors.join('\n  ')}`);

  // 就算以后清空公告，这两个值也必须存在且可解析——客户端靠它们仲裁新旧份。
  assert.ok(feed.manifest_version >= 1);
  assert.equal(typeof feed.kill, 'boolean');
});

test('validateFeed 本身有效：合法示例通过，越界/越权示例被拒', () => {
  // 默认值兜底：只写必填字段的条目也合法（level/action/priority 等都有默认值）。
  assert.deepEqual(
    validateFeed(baseFeed({
      config: {},
      announcements: [baseAnnouncement({
        action: 'open_url',
        url: 'https://github.com/whalegirl12/whale_girl/releases',
        published_at: '2026-11-24T10:00:00Z',
        min_version: 'v4.2',
        max_version: '4.3.0.1',
        epoch: 1,
        priority: 10,
      })],
    })),
    [],
    '一份合法的最小 feed 不该被校验器拒绝'
  );

  const cases = [
    ['schema 不是 1', baseFeed({ schema: 2 }), /schema/],
    ['manifest_version 不是正整数', baseFeed({ manifest_version: 0 }), /manifest_version/],
    ['updated_at 不可解析', baseFeed({ updated_at: '昨天' }), /updated_at/],
    ['kill 不是布尔', baseFeed({ kill: 'true' }), /kill/],
    ['config 不是对象', baseFeed({ config: [] }), /config/],
    ['弹窗上限超过本地钳制', baseFeed({ config: { max_popups_per_launch: 21 } }), /max_popups_per_launch/],
    ['延迟超过本地钳制', baseFeed({ config: { popup_delay_ms: 10001 } }), /popup_delay_ms/],
    ['announcements 不是数组', baseFeed({ announcements: {} }), /announcements/],
    ['id 大写/带空格', baseFeed({ announcements: [baseAnnouncement({ id: 'Notice 1' })] }), /\.id/],
    ['id 重复', baseFeed({ announcements: [baseAnnouncement(), baseAnnouncement({ title: '另一条' })] }), /重复/],
    ['level 不在枚举里', baseFeed({ announcements: [baseAnnouncement({ level: 'danger' })] }), /\.level/],
    ['action 不在枚举里', baseFeed({ announcements: [baseAnnouncement({ action: 'open-url' })] }), /\.action/],
    ['open_url 用 http', baseFeed({ announcements: [baseAnnouncement({ action: 'open_url', url: 'http://github.com/x' })] }), /https/],
    ['open_url 跳到非白名单', baseFeed({ announcements: [baseAnnouncement({ action: 'open_url', url: 'https://evil.example/x' })] }), /白名单/],
    // 拼出来而不是写整串：完整 URL 里的 "域名@域名" 形态会被隐私扫描误认成邮箱。
    ['open_url 带 userinfo 伪造 host', baseFeed({
      announcements: [baseAnnouncement({ action: 'open_url', url: 'https://github.com' + '@' + 'evil.example/x' })],
    }), /白名单|userinfo/],
    ['版本号只有一段', baseFeed({ announcements: [baseAnnouncement({ min_version: '4' })] }), /min_version/],
    ['priority 不是整数', baseFeed({ announcements: [baseAnnouncement({ priority: 1.5 })] }), /priority/],
    ['title 超长', baseFeed({ announcements: [baseAnnouncement({ title: '字'.repeat(61) })] }), /title/],
    ['body 超长', baseFeed({ announcements: [baseAnnouncement({ body: '字'.repeat(401) })] }), /body/],
    ['published_at 不可解析', baseFeed({ announcements: [baseAnnouncement({ published_at: '待定' })] }), /published_at/],
  ];
  for (const [label, feed, expected] of cases) {
    const errors = validateFeed(feed);
    assert.ok(errors.length > 0, `校验器漏掉了「${label}」`);
    assert.ok(errors.some((message) => expected.test(message)),
      `「${label}」的报错文不对题：${errors.join('；')}`);
  }
});

test('发布工具与 Flutter 客户端指向同一仓库 whalegirl12/whale_girl', () => {
  const tool = require('../scripts/announce.js');
  assert.equal(tool.REPO, 'whalegirl12/whale_girl');
  assert.ok(!read('scripts/announce.js').includes('Banan1cee/whale_girl'), '旧仓库常量不能残留');

  const dart = read('launcher_flutter/lib/data/api/launcher_announcements.dart');
  for (const source of [
    'raw.githubusercontent.com/whalegirl12/whale_girl/main/website/content/announcements.json',
    'cdn.jsdelivr.net/gh/whalegirl12/whale_girl@main/website/content/announcements.json',
    'wgirl.zyyc.cc/content/announcements.json',
  ]) {
    assert.ok(dart.includes(source), `Flutter 公告源缺少 ${source}`);
  }
  assert.ok(
    read('scripts/announce.js').includes('https://github.com/${REPO}/compare/main...${branch}?expand=1'),
    'PR 链接必须由同一仓库常量生成',
  );
});
