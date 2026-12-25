'use strict';
const { json, readBody } = require('../util');
const { isLoopbackRequest } = require('../security');
const { store } = require('../../memory/knowledge');
module.exports = function register(router) {
  const admin = { admin: true };
  function route(method, url, run) {
    router[method](url, async (runtime, req, res) => {
      if (!isLoopbackRequest(req)) return json(res, 403, { ok: false, error: '知识管理仅允许本机操作' });
      try { return json(res, 200, { ok: true, ...await run(store(runtime.config), method === 'get' ? {} : await readBody(req)) }); }
      catch (e) {
        // readBody 的体积错误（413）和 JSON 语法错误（400）是传输层契约，不能被业务 catch 折成别的状态码。
        if (e && e.statusCode === 413) return json(res, 413, { ok: false, error: e.message });
        return json(res, 400, { ok: false, error: /^knowledge_/.test(e.message) ? e.message : '知识库读取或保存失败，请检查数据文件和权限' });
      }
    });
  }
  route('get', '/api/knowledge', kb => ({ entries: kb.list(admin) }));
  route('post', '/api/knowledge/save', (kb, body) => ({ entry: kb.put(admin, body) }));
  route('post', '/api/knowledge/delete', (kb, body) => ({ removed: kb.remove(admin, body.id) }));
  route('post', '/api/knowledge/import', (kb, body) => kb.importDocument(admin, body));
};
