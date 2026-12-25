'use strict';

const { LlmError, FRIENDLY } = require('../llm/client');

const MARKER = /<\/?[｜|]DSML[｜|]/;
const PREFIX = '<[｜|]DSML[｜|]\\s*';
const CLOSE = '</[｜|]DSML[｜|]\\s*';
const invalid = () => new LlmError(FRIENDLY.default, {
  code: 'agent_invalid_response', detail: 'incomplete or malformed DSML tool request',
});

// 只转换完整工具信封；名称、参数 schema、权限和预算仍由 agentLoop 统一校验。
function parseDsmlToolRequest(text, finishReason) {
  if (typeof text !== 'string' || !MARKER.test(text)) return null;
  if (finishReason === 'length' || Buffer.byteLength(text) > 64 * 1024) throw invalid();
  const envelope = text.trim().match(new RegExp('^' + PREFIX + '(calls|function_calls)>([\\s\\S]*)' + CLOSE + '\\1>$'));
  if (!envelope) throw invalid();
  const invoke = new RegExp('\\s*' + PREFIX + 'invoke\\s+name="([A-Za-z0-9_-]{1,128})"\\s*>([\\s\\S]*?)' + CLOSE + 'invoke>', 'y');
  const parameter = new RegExp('\\s*' + PREFIX + 'parameter\\s+name="([^"<>\\s]+)"\\s+string="(true|false)"\\s*>([\\s\\S]*?)' + CLOSE + 'parameter>', 'y');
  const calls = [];
  const body = envelope[2];
  let at = 0;
  while (body.slice(at).trim()) {
    invoke.lastIndex = at;
    const call = invoke.exec(body);
    if (!call) throw invalid();
    at = invoke.lastIndex;
    const entries = new Map();
    let offset = 0;
    while (call[2].slice(offset).trim()) {
      parameter.lastIndex = offset;
      const value = parameter.exec(call[2]);
      if (!value || entries.has(value[1]) || MARKER.test(value[3])) throw invalid();
      offset = parameter.lastIndex;
      let argument = value[3];
      if (value[2] === 'false') {
        try { argument = JSON.parse(argument); } catch { throw invalid(); }
      }
      entries.set(value[1], argument);
    }
    calls.push({ name: call[1], arguments: Object.fromEntries(entries) });
  }
  if (!calls.length) throw invalid();
  return calls;
}

module.exports = { parseDsmlToolRequest };
