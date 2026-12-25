 'use strict';
const links = require('../links');
const { remaining } = require('./transport');
const { isListQuery, matchesYears } = require('../../core/search/temporal');
async function enrich(query, value, opts, deps = {}) {
  if (!isListQuery(query) || !value?.items?.length || opts.signal?.aborted) return value;
  const fetch = deps.fetchPage || links.fetchUrl;
  const parse = deps.parsePage || links.parsePageBounded;
  const items = await Promise.all(value.items.map(async (item, index) => {
    if (index >= 2 || remaining(opts) <= 0) return item;
    try {
      const page = await fetch(item.url, { timeoutMs: remaining(opts), deadline: opts.deadline, signal: opts.signal });
      if (!page.ok || opts.signal?.aborted || remaining(opts) <= 0) return item;
      const info = await parse(page.body, page.finalUrl || item.url, {
        timeoutMs: remaining(opts), signal: opts.signal, articleLimit: 10000,
      });
      if (!info.article || !matchesYears(query, { title: info.title, snippet: info.article })) return item;
      return { ...item, snippet: info.article.slice(0, 10000), contentKind: 'article' };
    } catch { return item; }
  }));
  return { ...value, items };
}
module.exports = { enrich };
