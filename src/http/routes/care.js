'use strict';

/**
 * 主动搭话（care）接口。
 *
 * 判定只在这里做一次：该不该发（时间窗 / 频率 / 每日上限）、发给谁（白名单 + 三个开关）。
 * 桥接只负责「按点问一次 → 发 → 记账」，不再自己维护一套选项判断
 * （以前两套逻辑并存且不一致，用户改了开关看着没反应）。
 */

const { careForChat } = require('../../services/careChat');
const groupIdle = require('../../services/groupIdle');
const { hostCall } = require('../../services/features/hostCall');
const { errorMessage } = require('../../infra/errors');
const { json, readBody } = require('../util');
const { describeError } = require('../../infra/errors');
const { isLoopbackRequest } = require('../security');

module.exports = function register(router) {
  // 回环只能说明请求来自本机，不能证明是桥接进程；会消耗模型或写入会话的两条 care 接口
  // 和 group-idle 一样还要核对桥接 token，避免同机其它程序替用户触发主动搭话或伪造记录。
  // 只读的 /api/care/due 例外：启动器状态页（launcher_flutter/lib/ui/pages/status_page.dart:76）
  // 直接以本机会话读取它，不持有桥接 token；它和 /api/status 同级，只靠全局回环闸。
  const bridgeIdentityOk = (runtime, req, body) => {
    const gateway = runtime.gateways?.get('wechat');
    return isLoopbackRequest(req) && Boolean(gateway?.verifyToken(req, body));
  };

  // Independent group-silence scheduler; legacy private care remains unchanged.
  router.post('/api/wechat/group-idle/prepare', async (runtime, req, res) => {
    const body = await readBody(req);
    if (!runtime.gateways.get('wechat')?.verifyToken(req, body)) return json(res, 403, { ok: false, error: '桥接 token 不正确' });
    const service = groupIdle.forRuntime(runtime);
    const result = service.prepare(body.activities);
    if (!result.due) return json(res, 200, { ok: true, ...result });
    try {
      const generated = await careForChat(runtime, result.target.wxid, { groupIdle: true });
      return json(res, 200, { ok: true, ...result, text: generated.text });
    } catch (err) {
      service.cancel(result.ticket);
      runtime.logger?.warn('群聊开场生成失败：' + describeError(err));
      return json(res, 500, { ok: false, error: '群聊开场生成失败' });
    }
  });
  router.post('/api/wechat/group-idle/claim', async (runtime, req, res) => {
    const body = await readBody(req);
    if (!runtime.gateways.get('wechat')?.verifyToken(req, body)) return json(res, 403, { ok: false, error: '桥接 token 不正确' });
    try {
      const allowed = groupIdle.forRuntime(runtime).claim(body.ticket, body.activity);
      return json(res, 200, { ok: true, allowed });
    } catch (err) {
      runtime.logger?.warn('群聊主动次数保存失败：' + describeError(err));
      return json(res, 500, { ok: false, allowed: false, error: '群聊主动状态无法保存，本次不发送' });
    }
  });

  // 桥接定时来问「现在该发吗、发给谁」；启动器状态页也只读这一条（仅回环，不要求桥接 token）
  router.get('/api/care/due', async (runtime, req, res, info) => {
    const q = info.url;
    const last = Number(q.searchParams.get('last') || 0);
    const sentToday = Number(q.searchParams.get('sentToday') || 0);
    const active = String(q.searchParams.get('active') || '')
      .split(/[\n,;，；\s]+/)
      .map((x) => x.trim())
      .filter(Boolean);
    // 判定走宿主能力：和插件看到的 due/reason/target 是同一份计算结果。
    const out = await hostCall(runtime, 'care.decide@1', {
      lastSentTs: Number.isFinite(last) && last > 0 ? last : 0,
      sentToday: Number.isFinite(sentToday) ? sentToday : 0,
      activeWxids: active,
    });
    runtime.logger?.debug?.(`[care] due=${Boolean(out.due)} reason=${out.reason || '-'} ` +
      `target=${out.target ? (out.target.kind || 'unknown') : 'none'} windows=${(out.windows || []).length} ` +
      `gap=${out.gapMinutes ?? '-'} sent=${out.sentToday ?? 0}/${out.maxPerDay ?? 0}`);
    return json(res, 200, {
      ok: true,
      due: Boolean(out.due),
      reason: out.reason,
      target: out.target || null,
      windows: out.windows || [],
      gapMinutes: out.gapMinutes || null,
      waitMinutes: out.waitMinutes || null,
      sentToday: out.sentToday,
      maxPerDay: out.maxPerDay,
      now: out.now || '',
    });
  });

  // 生成那句关心的话（带最近聊天上下文，避免每次同一句）
  router.get('/api/care', async (runtime, req, res, info) => {
    if (!bridgeIdentityOk(runtime, req, null)) return json(res, 403, { ok: false, error: '桥接 token 不正确' });
    try {
      const out = await careForChat(runtime, info.url.searchParams.get('chat') || '');
      runtime.logger?.debug?.(`[care] generate mock=${Boolean(out.mock)} fallback=${Boolean(out.fallback)} len=${String(out.text || '').length}`);
      return json(res, 200, out);
    } catch (err) {
      runtime.logger.warn('生成搭话失败：' + describeError(err));
      return json(res, 500, { ok: false, error: errorMessage(err) });
    }
  });

  // 本机管理豁免（M-12）：主动搭话是桥接在消息已经发出后回报的既成事实，必须同步记入
  // 对应会话上下文；插件能力目录没有「写 assistant 会话消息」这一项，也不该开放给插件。
  // 所以这里有意直写 runtime.store，边界只靠回环 + 桥接 token + 参数校验 + msgId 去重；
  // 见 docs/统一调度规范.md「本机管理路由的直调豁免清单」。
  router.post('/api/care/sent', async (runtime, req, res) => {
    const body = await readBody(req);
    if (!bridgeIdentityOk(runtime, req, body))
      return json(res, 403, { ok: false, error: '桥接 token 不正确' });
    const chat = String(body?.chat || '').trim();
    const text = String(body?.text || '').trim();
    if (!chat || chat.length > 200 || /[\r\n]/.test(chat) || !text || text.length > 4000)
      return json(res, 400, { ok: false, error: '搭话记录无效' });
    const key = `wechat:${body.group === true ? 'g' : 'u'}:${chat}`;
    const id = String(body.id || '').trim().slice(0, 100);
    const msgId = id ? 'care:' + id : '';
    try {
      runtime.store.ensureSession(key, { platform: 'wechat', chatType: body.group === true ? 'group' : 'private' });
      if (msgId && runtime.store.isDuplicate(key, msgId)) return json(res, 200, { ok: true, duplicate: true });
      runtime.store.appendMessage(key, { role: 'assistant', name: runtime.config.persona.name, text, ts: Date.now(), ...(msgId ? { msgId } : {}) });
      return json(res, 200, { ok: true });
    } catch (err) {
      runtime.logger.warn('主动搭话记录失败：' + describeError(err));
      return json(res, 500, { ok: false, error: '搭话已发送，但记录失败' });
    }
  });
};
