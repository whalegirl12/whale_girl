'use strict';

/**
 * X-01 网关统计字段契约：
 *   - 启动器 LauncherRuntimeSnapshot.fromJson 只读 gateways[].stats[key]；
 *   - 内核历史消费方仍读 gateways[] 上平铺的 received/replied/sent/failed；
 * 所以 Gateway.status() 必须同时给平铺字段与嵌套 stats 快照，statusPayload 原样透出。
 */

const test = require('node:test');
const assert = require('node:assert/strict');

const { Gateway } = require('../src/adapters/gateway');
const { statusPayload } = require('../src/services/status');

/** 最小 runtime：只补 statusPayload 真正读到的字段，其余留空。 */
function runtime(gateways) {
  return {
    config: {
      persona: { name: '鲸鲸' },
      group: { requireAt: false, freeChat: false, freeChatChance: 0, cooldownSec: 0, maxRepliesPerMinute: 0 },
    },
    llm: {
      apiKey: '', isMock: true, provider: 'deepseek', providerLabel: 'DeepSeek',
      needsKey: false, model: 'deepseek-flash', baseUrl: '', temperature: 0.9,
    },
    gateways,
    store: { summary: () => ({ sessions: 0, messages: 0, notes: 0, totalMessages: 0, totalReplies: 0 }) },
    bot: { lastUsage: null, lastBudget: null },
    scheduler: { list: () => [] },
    startedAt: Date.now(),
    version: '0.0.0-test',
  };
}

test('Gateway.status() 同时返回平铺统计与嵌套 stats 快照', () => {
  const gateway = new Gateway({ platform: 'wechat', options: { enabled: true, inboundToken: '' } });
  gateway.stats.received = 3;
  gateway.stats.replied = 2;
  gateway.stats.sent = 5;
  gateway.stats.failed = 1;
  gateway.stats.lastMessageAt = 123456;
  gateway.stats.lastError = 'fixture error';

  const s = gateway.status();
  assert.deepEqual(s.stats, {
    received: 3, replied: 2, sent: 5, failed: 1,
    lastMessageAt: 123456, lastError: 'fixture error',
  });
  for (const key of ['received', 'replied', 'sent', 'failed', 'lastMessageAt', 'lastError']) {
    assert.equal(s[key], s.stats[key], `平铺字段 ${key} 必须与嵌套 stats 一致`);
  }
  // 必须是快照：调用后又发生收发，不应回写已经返回给调用方的对象。
  assert.notEqual(s.stats, gateway.stats);
  gateway.stats.received = 99;
  assert.equal(s.stats.received, 3);
  assert.equal(s.received, 3);
});

test('statusPayload(runtime).gateways[0] 透出嵌套 stats，启动器不再恒读 0', () => {
  const gateway = new Gateway({ platform: 'wechat', options: { enabled: true, inboundToken: '' } });
  gateway.stats.received = 3;
  gateway.stats.replied = 2;
  gateway.stats.sent = 5;
  gateway.stats.failed = 1;
  gateway.stats.lastMessageAt = 123456;
  gateway.stats.lastError = '';

  const out = statusPayload(runtime(new Map([['wechat', gateway]])));
  const g = out.gateways[0];
  assert.equal(g.platform, 'wechat');
  // 启动器侧 gatewayStats 的四个键都能从 g.stats 读到，并与平铺字段一致。
  for (const key of ['received', 'replied', 'sent', 'failed']) {
    assert.equal(g.stats[key], g[key], `${key}: 嵌套 stats 与平铺字段必须一致`);
  }
  assert.equal(g.stats.received, 3);
  assert.equal(g.stats.replied, 2);
  assert.equal(g.stats.sent, 5);
  assert.equal(g.stats.failed, 1);
  assert.equal(g.stats.lastMessageAt, 123456);
  assert.equal(g.stats.lastError, '');
  // 旧消费方依赖的平铺字段仍保留
  assert.equal(g.received, 3);
  assert.equal(g.replied, 2);
  assert.equal(g.sent, 5);
  assert.equal(g.failed, 1);
});
