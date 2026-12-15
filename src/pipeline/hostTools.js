'use strict';

/**
 * 聊天里的个人 Agent 工具（宿主能力版）。
 *
 * 为什么单独一张表：
 *   1. 工具要「说得出的就是真能调的」——清单、参数、执行三处不能各写一份，
 *      否则模型被问「你有什么工具」时说的和实际注册的会分叉；
 *   2. 这些工具全部转发到 `runtime.capabilities.invokeHost(...)`，跟插件、启动器
 *      走同一条授权路径，不在 pipeline 里另开一套读写；
 *   3. 输出只投影模型该看到的字段：wxid、桥接账号、语音厂商与指令、朋友圈媒体地址
 *      一律不进模型输入。
 *
 * 语义按「原样不动」：朋友圈互动仍然要求发布者准确昵称 + 正文关键词，仍然只是
 * 界面操作排队（unconfirmed），失败不重试；聊天里没有「按钮」，所以把「主人这一条
 * 明确要求」当成那次点击，其余情况只回一句"要不要我点"，不自己动手。
 *
 * 每个工具：
 *   name/brief              —— 给模型看的名字与一句人话（brief 由 chatAgentTools 拼清单）
 *   parameters              —— 只交给 agentLoop 的受限 schema 子集
 *   group                   —— read | write，用于每轮预算和自述分组
 *   ownerOnly               —— 只有已认证主人可用
 *   privateOnly             —— 只在私聊出现（朋友圈、日记沿用原来的门槛）
 *   available({bot, msg})   —— 这一轮是否真的能调（缺模块就不公布，免得给了又失败）
 *   run({bot, msg, args, invoke}) —— 只做参数注入、能力调用、结果投影
 */

const clip = (value, max) => {
  const text = String(value == null ? '' : value);
  return text.length > max ? text.slice(0, max) + '…' : text;
};
const line = (value, max) => clip(String(value == null ? '' : value).replace(/[\r\n\t]+/g, ' ').trim(), max);
const bool = value => value === true;

/** 聊天里没有「点按钮」这个动作：主人这句话本身要明确提到对应的操作，才算同意。 */
const CONSENT = {
  like: /(点|按|给|帮|去)?[^。！？\n]{0,6}赞/,
  unlike: /(取消|撤回|撤了)[^。！？\n]{0,4}赞/,
  comment: /(评论|评一句|评一条|留个言|留言)/,
  reply: /(回复)[^。！？\n]{0,10}(评论|他|她|这条|那条)?/,
};

/** 「别点赞」「先不要评论」同样是原话：主人在制止，不能当成同意。 */
const DECLINE = /(别|不要|不用|不许|无需|先别|甭)[^。！？\n]{0,6}(赞|评论|回复|留言)/;

const emptyObject = { type: 'object', additionalProperties: false, properties: {} };

const SPECS = [
  {
    name: 'memory_recall',
    group: 'read',
    brief: '翻本会话的旧聊天：按关键词找回以前聊过的话',
    parameters: {
      type: 'object', additionalProperties: false, required: ['query'],
      properties: { query: { type: 'string', minLength: 1, maxLength: 200 } },
    },
    available: ({ bot }) => typeof bot?.store?.searchArchive === 'function',
    async run({ msg, args, invoke }) {
      // 通道前缀必须跟着消息走：网页/手机对话存在 web:u:…，不传就会去搜 wechat 里一个不存在的会话。
      const out = await invoke('memory.recall@1', {
        platform: msg.platform || 'wechat', chatId: msg.chatId, chatType: msg.chatType,
        query: line(args.query, 200), limit: 5,
      });
      const items = (Array.isArray(out?.items) ? out.items : []).slice(0, 3)
        .map(item => ({ text: clip(item?.text, 800), ...(Number(item?.ts) ? { ts: Number(item.ts) } : {}) }));
      return { found: items.length, items };
    },
  },
  {
    name: 'contact_lookup',
    group: 'read',
    ownerOnly: true,
    brief: '查微信通讯录：按名字或备注找人和群（只回显示名，不回 wxid）',
    parameters: {
      type: 'object', additionalProperties: false, required: ['query'],
      properties: {
        query: { type: 'string', minLength: 1, maxLength: 40 },
        type: { type: 'string', enum: ['all', 'user', 'group'] },
      },
    },
    available: ({ bot }) => Boolean(bot?.contacts),
    async run({ args, invoke }) {
      const out = await invoke('contacts.search@1', { q: line(args.query, 40), type: args.type || 'all' });
      const all = Array.isArray(out?.items) ? out.items : [];
      const items = all.slice(0, 8).map(item => {
        // 没有昵称/备注的联系人，联系人缓存会拿 wxid 兜底当名字；这类值不能流到模型输入里。
        const hidden = String(item?.wxid || item?.wechatId || '');
        const visible = value => {
          const text = line(value, 40);
          return text && text !== hidden ? text : '';
        };
        return {
          name: visible(item?.label) || visible(item?.name) || '未命名',
          remark: visible(item?.remark),
          isGroup: bool(item?.isGroup),
        };
      });
      // wxid、账号目录、wechatId 一律不出：模型只需要「叫什么、是不是群」。
      // total 是这次搜索命中的条数（搜索接口给的是整本通讯录的总数，拿它会让模型说成「匹配到几千个」）。
      return { total: all.length, items };
    },
  },
  {
    name: 'self_status',
    group: 'read',
    brief: '看她自己的运行状态：桥接在不在线、UIA 和 ffmpeg 正常不、装了几个插件',
    parameters: emptyObject,
    available: () => true,
    async run({ invoke }) {
      const out = {};
      try { out.version = line((await invoke('status.read@1', {}))?.version, 20); } catch { /* 版本读不到不影响其它项 */ }
      try {
        const bridge = (await invoke('wechat.status@1', {}))?.bridge || {};
        out.bridge = {
          online: bool(bridge.online),
          uia: bridge.uia == null ? null : bool(bridge.uia),
          ffmpeg: bridge.ffmpeg == null ? null : bool(bridge.ffmpeg),
          lastSeenSec: bridge.lastSeenSec == null ? null
            : (Number.isFinite(Number(bridge.lastSeenSec)) ? Number(bridge.lastSeenSec) : null),
        };
      } catch { out.bridge = { online: false, reason: 'no_gateway' }; }
      try {
        const plugins = await invoke('plugins.status@1', {});
        out.plugins = { enabled: bool(plugins?.enabled), count: (Array.isArray(plugins?.items) ? plugins.items : []).length };
      } catch { /* 插件汇总读不到就省略 */ }
      return out;
    },
  },
  {
    name: 'diary_read',
    group: 'read',
    ownerOnly: true,
    privateOnly: true,
    brief: '读她自己的日记：某一天（YYYY-MM-DD）或最近一篇',
    parameters: {
      type: 'object', additionalProperties: false, properties: { day: { type: 'string', maxLength: 20 } },
    },
    available: ({ bot }) => Boolean(bot?.diary),
    async run({ args, invoke }) {
      const out = await invoke('diary.read@1', { day: line(args.day, 20) });
      if (!out?.found) return { day: line(args.day, 20) || 'latest', found: false };
      return { day: line(out.day, 20), found: true, text: clip(out.text, 1200) };
    },
  },
  {
    name: 'moments_read',
    group: 'read',
    ownerOnly: true,
    privateOnly: true,
    brief: '看本地朋友圈快照：最近 8 条（昵称、正文片段、图/视频数、她点过赞没）',
    parameters: emptyObject,
    available: ({ bot }) => Boolean(bot?.moments),
    async run({ invoke }) {
      const latest = (await invoke('moments.latest@1', {}))?.latest;
      if (!latest || !Array.isArray(latest.items) || !latest.items.length) {
        return { found: 0, hint: '本地还没有朋友圈快照；需要先在启动器「朋友圈」页读取一次，别编造动态' };
      }
      const items = latest.items.slice(0, 8).map(item => ({
        nickname: line(item?.nickname, 40),
        text: clip(item?.text, 120),
        time: Number(item?.create_time) || 0,
        imageCount: Number(item?.imageCount) || 0,
        videoCount: Number(item?.videoCount) || 0,
        likedByMe: bool(item?.likedByMe),
      }));
      return { found: items.length, savedAt: Number(latest.savedAt) || 0, items };
    },
  },
  {
    name: 'voice_status',
    group: 'read',
    brief: '看语音能不能发：开了没、私聊/群开关、概率、音色（不含厂商和指令）',
    parameters: emptyObject,
    available: ({ msg }) => msg?.platform === 'wechat',
    async run({ invoke }) {
      const config = (await invoke('voice.settings@1', {}))?.config || {};
      // 厂商、地址、Key 和「语气指令」都留在宿主：那些是部署配置，不是她该说出去的话。
      return {
        enabled: bool(config.Enabled),
        private: config.Private !== false,
        groups: config.Groups !== false,
        probability: Number.isFinite(Number(config.Probability)) ? Number(config.Probability) : 0,
        voice: line(config.Voice, 60),
      };
    },
  },
  {
    name: 'moments_interact',
    group: 'write',
    ownerOnly: true,
    privateOnly: true,
    brief: '点赞 / 取消赞 / 评论 / 回复朋友圈（要发布者昵称和正文关键词，只排队，不保证已送达）',
    parameters: {
      type: 'object', additionalProperties: false, required: ['action', 'publisher', 'keyword'],
      properties: {
        action: { type: 'string', enum: ['like', 'unlike', 'comment', 'reply'] },
        publisher: { type: 'string', minLength: 1, maxLength: 40 },
        keyword: { type: 'string', minLength: 1, maxLength: 40 },
        content: { type: 'string', maxLength: 300 },
        replyTo: { type: 'string', maxLength: 40 },
      },
    },
    available: ({ bot }) => Boolean(bot?.moments),
    async run({ msg, args, invoke }) {
      // 原先是「主人点按钮」；聊天里把「这条消息明确要求了这个动作」当作那次点击。
      const said = String(msg?.text || msg?.cleanText || '');
      if (DECLINE.test(said)) {
        return { ok: false, reason: 'master_declined', hint: '主人这条在制止，不要执行' };
      }
      if (!CONSENT[args.action] || !CONSENT[args.action].test(said)) {
        return { ok: false, reason: 'needs_master_word', hint: '主人这条没明确让你去互动；先问一句要不要点，别自己动手' };
      }
      // 「赞」这个字同时出现在赞和取消赞里：主人说的是取消，模型填了 like 时不能当成同意。
      if (args.action === 'like' && /(取消|撤回|撤了)[^。！？\n]{0,4}赞/.test(said)) {
        return { ok: false, reason: 'action_mismatch', hint: '主人说的是取消赞，动作选反了' };
      }
      const content = line(args.content, 300);
      if ((args.action === 'comment' || args.action === 'reply') && !content) {
        return { ok: false, reason: 'missing_content', hint: '评论/回复得先说清写什么' };
      }
      if (args.action === 'reply' && !line(args.replyTo, 40)) {
        return { ok: false, reason: 'missing_reply_to', hint: '回复评论要说明回复谁' };
      }
      // 账号必须用桥接当前确认的那个：模型不能指定、也不能从输入里带。
      let bridge = {};
      try { bridge = (await invoke('wechat.status@1', {}))?.bridge || {}; } catch { bridge = {}; }
      if (!(bridge.online === true && bridge.accountOk === true && bridge.account)) {
        return { ok: false, reason: 'bridge_offline', hint: '桥接没在线或账号没确认，先在启动器里确认账号' };
      }
      const job = await invoke('moments.action@1', {
        action: args.action,
        publisher: line(args.publisher, 40),
        keyword: line(args.keyword, 40),
        content,
        replyTo: line(args.replyTo, 40),
        account: bridge.account,
      });
      return {
        ok: true, queued: true, id: String(job?.id || '').slice(0, 64), action: args.action,
        unconfirmed: true, note: '只是界面操作排队，微信那边没确认；别重复点，等回执再看结果',
      };
    },
  },
];

module.exports = { SPECS, CONSENT };
