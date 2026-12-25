 'use strict';

// 使用宿主传入的本地年份，避免跨年或时区导致相对年份漂移。
function anchorYears(text, year) {
  return String(text || '').replace(/前年|去年|今年/g, word => String(year - ({ 前年: 2, 去年: 1, 今年: 0 }[word])) + '年');
}
function requiredSearch(text) {
  const s = String(text || '');
  if (/虚构|编个|写.*(?:小说|故事|诗)/.test(s)) return false;
  const topic = /榜单|排名|销量|冠军|获奖|票房|top\s*\d+/i.test(s);
  const time = /今年|去年|前年|最新|目前|现在|20\d{2}/.test(s);
  const question = /[?？]|谁|哪些|多少|什么|查|搜|告诉|列出|给我|top\s*\d+/i.test(s);
  return topic && time && question;
}
function requestedYears(query) {
  return [...new Set(String(query).replace(/\b(?:after|before):\S+/gi, '').match(/\b20\d{2}\b/g) || [])];
}
function matchesYears(query, item) {
  const years = requestedYears(query);
  if (!years.length) return true;
  // 发布年份和事件年份可能不同，只用标题、正文判断所述事件。
  const evidence = `${item.title || ''} ${item.snippet || ''}`;
  const found = requestedYears(evidence);
  return !found.length || years.some(year => found.includes(year));
}
function isListQuery(text) { return /榜单|排名|名单|前\s*\d+|top\s*\d+/i.test(text); }
module.exports = { anchorYears, requiredSearch, requestedYears, matchesYears, isListQuery };
