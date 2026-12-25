'use strict';

/**
 * 主人判定的唯一实现（src/core/master.js）：微信里认 wxid，网页等没有稳定 id 的渠道才认昵称；
 * 配了真 wxid 时昵称冒充无效，但 wxid 栏里错填成微信号时要能提示、别把主人永远挡在外面。
 */
const test = require('node:test');
const assert = require('node:assert/strict');

const { matchMaster, masterWarnings, looksLikeWxid, isVerifiedOwner } = require('../src/core/master');

const cfg = (names, wxids) => ({ persona: { master: { names, wxids } } });
const wechat = (senderId, senderName) => ({ platform: 'wechat', senderId, senderName });

test('wxid 对上就是主人，昵称改成什么都认', () => {
  const r = matchMaster(cfg(['阿鲸'], ['wxid_master_test']), wechat('wxid_master_test', '随便改的昵称'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'wxid');
});

test('配了真 wxid 时，光把昵称改成主人名字冒充不了', () => {
  const r = matchMaster(cfg(['阿鲸'], ['wxid_master_test']), wechat('wxid_fake', '阿鲸'));
  assert.equal(r.isMaster, false);
  assert.equal(r.reason, 'name_blocked');
  assert.equal(r.nameHit, true);
});

test('wxids 错填成微信号（不是 wxid_ 开头）时，昵称还能兜底', () => {
  const r = matchMaster(cfg(['阿鲸'], ['my_own_wechat_id']), wechat('wxid_master_test', '阿鲸'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'nickname');
  assert.deepEqual(r.hardIds, []);
});

test('三号合一：wxid 栏填自定义微信号或昵称时，凭联系人缓存仍认回同一个人', () => {
  const contact = { wxid: 'wxid_master_test', wechatId: 'my_own_wechat_id', name: '阿鲸', remark: '' };
  const contacts = { get: (id) => (id === contact.wxid ? contact : null) };
  for (const form of ['wxid_master_test', 'my_own_wechat_id', '阿鲸']) {
    const c = { persona: { master: { names: [], wxids: [form] } } };
    assert.equal(matchMaster(c, wechat('wxid_master_test', '别的昵称'), contacts).isMaster, true, form);
  }
  // 缓存里另一个人的标识对不上主人名单，不能因为昵称相同就放行
  const fake = { ...contact, wxid: 'wxid_fake', wechatId: 'fake_wechat_id' };
  const lookup = { get: (id) => (id === fake.wxid ? fake : contact) };
  const c = { persona: { master: { names: [], wxids: ['my_own_wechat_id'] } } };
  assert.equal(matchMaster(c, wechat('wxid_fake', '阿鲸'), lookup).isMaster, false);
  // 不传缓存时保持旧行为
  assert.equal(matchMaster(cfg([], ['my_own_wechat_id']), wechat('wxid_master_test', '阿鲸')).isMaster, false);
});

test('一条真 wxid + 一条错填的，仍然只认真 wxid', () => {
  const r = matchMaster(cfg([], ['my_own_wechat_id', 'wxid_master_test']), wechat('wxid_fake', '阿鲸'));
  assert.equal(r.isMaster, false);
});

test('没配主人时谁都不是主人，也不叫主人', () => {
  for (const id of ['wxid_any', '']) {
    const r = matchMaster(cfg([], []), wechat(id, '阿鲸'));
    assert.equal(r.isMaster, false);
  }
});

test('没有稳定 id 的渠道（网页）按昵称认（忽略大小写）', () => {
  const r = matchMaster(cfg(['A-Jing'], ['wxid_master_test']), { platform: 'web', senderId: 'web-u-abc', senderName: 'a-jing' });
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'nickname');
});

test('大小写和首尾空格都能容错（昵称列表容易带空格）', () => {
  const r = matchMaster(cfg(['  阿鲸 '], ['  WXID_MASTER_TEST  ']), wechat('wxid_master_test', '阿鲸'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'wxid');
});

test('wxids 里填微信号会给出人话告警', () => {
  const warn = masterWarnings(cfg(['阿鲸'], ['my_own_wechat_id']));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /不是 wxid/);
});

test('主人 wxid 填成机器人自己的账号时给出提示', () => {
  const warn = masterWarnings({
    persona: { master: { names: [], wxids: ['wxid_master_test_c248'] } },
    wechat: { account: 'wxid_master_test_c248' },
  });
  assert.equal(warn.length, 1);
  assert.match(warn[0], /机器人当前登录的账号/);
});

test('只填昵称时提醒可能被冒充', () => {
  const warn = masterWarnings(cfg(['阿鲸'], []));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /只靠昵称/);
});

test('没配主人时提醒未设置', () => {
  const warn = masterWarnings(cfg([], []));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /还没设置主人/);
});

test('选择式配置的名字和 wxid 成对时没有告警', () => {
  assert.deepEqual(masterWarnings(cfg(['阿鲸'], ['wxid_master_test'])), []);
});

test('选中的多个联系人分别按各自完整 ID 生效，显示微信号不参与授权', () => {
  const config = cfg(['联系人甲', '联系人乙'], ['wxid_test_selected', 'legacy_db_username']);
  config.persona.master.ownerContacts = { entries: [
    { name: '联系人甲', wxid: 'wxid_test_selected', wechatId: 'display_account_one' },
    { name: '联系人乙', wxid: 'legacy_db_username', wechatId: 'display_account_two' },
  ] };
  for (const id of config.persona.master.wxids) {
    assert.equal(isVerifiedOwner(config, wechat(id, '新昵称')), true);
  }
  assert.equal(isVerifiedOwner(config, wechat('display_account_two', '联系人乙')), false);
  config.persona.master.wxids.shift();
  assert.equal(matchMaster(config, wechat('another_account', '联系人乙')).isMaster, false);
  assert.deepEqual(masterWarnings(config), []);
});

test('含有合法后缀的内部 ID 保留全部字符，旧目录值需要重新选择联系人', () => {
  const config = cfg([], ['wxid_test_selected_c248']);
  assert.equal(isVerifiedOwner(config, wechat('wxid_test_selected_c248', '联系人')), true);
  assert.equal(isVerifiedOwner(config, wechat('wxid_test_selected', '联系人')), false);
});

test('looksLikeWxid 认得清 wxid 和微信号', () => {
  assert.equal(looksLikeWxid('wxid_master_test'), true);
  assert.equal(looksLikeWxid('my_own_wechat_id'), false);
  assert.equal(looksLikeWxid('阿鲸'), false);
  assert.equal(looksLikeWxid(''), false);
});
