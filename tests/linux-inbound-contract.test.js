'use strict';

// X-02 跨端契约：Linux 桥组出的数据库入站载荷，必须被真实内核网关识别为
// 群聊/私聊、@自己、@别人，而不是退回只靠正文别名匹配。
const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { normalizeInbound } = require('../src/adapters/gateway');

const ROOT = path.resolve(__dirname, '..');
const PYTHON = process.env.WHALE_TEST_PYTHON || (process.platform === 'win32' ? 'python' : 'python3');
const DELIM = '\u2005';

const PYTHON_DRIVER = [
  'import json, sys',
  'from bridge_linux import daemon',
  'from bridge_linux.mentions import resolve_self_names',
  'data = json.loads(sys.argv[1])',
  'names = resolve_self_names(data["config"])',
  'out = [daemon.database_inbound_payload(case["message"], chat_id=case["chat_id"],',
  '       chat_type=case["chat_type"], chat_title=case["chat_title"],',
  '       own_username=case["own_username"], self_names=names) for case in data["cases"]]',
  'sys.stdout.write(json.dumps(out, ensure_ascii=False))',
].join('\n');

function payloads() {
  const request = {
    config: { persona: { name: '鲸鲸', aliases: ['小鲸', '鲸鱼娘', '所有人'] } },
    cases: [
      {
        name: 'groupSelf',
        message: { type: '文本', content: 'wxid_friend:\n@鲸鲸' + DELIM + '今天吃什么',
          sender_username: 'wxid_friend', msg_id: 'room_1:m:1' },
        chat_id: 'room_1@chatroom', chat_type: 'group', chat_title: '深海鱼塘', own_username: 'wxid_self',
      },
      {
        name: 'groupOther',
        message: { type: '文本', content: '@张三' + DELIM + '你来看看',
          sender_username: 'wxid_friend', msg_id: 'room_1:m:2' },
        chat_id: 'room_1@chatroom', chat_type: 'group', chat_title: '深海鱼塘', own_username: 'wxid_self',
      },
      {
        name: 'groupAll',
        message: { type: '文本', content: '@所有人' + DELIM + '开会',
          sender_username: 'wxid_friend', msg_id: 'room_1:m:3' },
        chat_id: 'room_1@chatroom', chat_type: 'group', chat_title: '深海鱼塘', own_username: 'wxid_self',
      },
      {
        name: 'privateSelf',
        message: { type: '文本', content: '@鲸鲸 在吗',
          sender_username: 'wxid_friend', msg_id: 'wxid_friend:m:4' },
        chat_id: 'wxid_friend', chat_type: 'private', chat_title: '朋友', own_username: 'wxid_self',
      },
    ],
  };
  const run = spawnSync(PYTHON, ['-B', '-c', PYTHON_DRIVER, JSON.stringify(request)], {
    cwd: ROOT,
    env: { ...process.env, PYTHONIOENCODING: 'utf-8', PYTHONUTF8: '1' },
    encoding: 'utf8',
    timeout: 30000,
  });
  assert.ifError(run.error);
  assert.equal(run.status, 0, run.stderr);
  const out = JSON.parse(run.stdout);
  assert.equal(out.length, request.cases.length);
  return Object.fromEntries(request.cases.map((item, index) => [item.name, out[index]]));
}

test('Linux DB payload is normalized by the real gateway into structured addressing', () => {
  const raw = payloads();
  const normalize = (payload) => normalizeInbound(payload, 'wechat', { local: Boolean(payload.local) });

  const self = normalize(raw.groupSelf);
  assert.equal(self.chatType, 'group');
  assert.equal(self.chatId, 'room_1@chatroom');
  assert.equal(self.senderId, 'wxid_friend');
  assert.equal(self.chatTitle, '深海鱼塘');
  assert.equal(self.atMe, true);
  assert.deepEqual(self.mentionedNames, []);
  assert.deepEqual(self.selfNames, ['鲸鲸', '小鲸', '鲸鱼娘']);
  assert.equal(self.replyToBot, false);
  assert.equal(self.replyToName, '');
  assert.equal(self.replyToUserId, '');
  assert.equal(self.contentSource, 'text');

  const other = normalize(raw.groupOther);
  assert.equal(other.atMe, false);
  assert.deepEqual(other.mentionedNames, ['张三']);
  assert.equal(other.contentSource, 'text');

  const everyone = normalize(raw.groupAll);
  assert.equal(everyone.atMe, false);
  assert.deepEqual(everyone.mentionedNames, []);

  const direct = normalize(raw.privateSelf);
  assert.equal(direct.chatType, 'private');
  assert.equal(direct.atMe, false);
  assert.deepEqual(direct.mentionedNames, []);
  assert.deepEqual(direct.selfNames, ['鲸鲸', '小鲸', '鲸鱼娘']);
  assert.equal(direct.contentSource, 'text');
});
