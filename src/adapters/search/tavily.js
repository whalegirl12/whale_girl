 'use strict';
const { postJson, searchError } = require('./transport');
async function search(query, opts = {}) {
  if (!opts.apiKey) throw searchError('tavily_key_missing');
  const json = await postJson('https://api.tavily.com/search', {
    query, search_depth: 'basic', max_results: 6, include_answer: false,
  }, { ...opts, headers: { Authorization: 'Bearer ' + opts.apiKey } });
  if (!Array.isArray(json?.results)) throw searchError('invalid_response');
  return json.results.filter(row => row?.title && /^https?:\/\//i.test(row.url)).map(row => ({
    title: String(row.title).slice(0, 200), url: row.url,
    snippet: String(row.content || '').slice(0, 2000), provider: 'tavily',
    fetchedAt: new Date().toISOString(), publishedAt: row.published_date || null,
  }));
}
module.exports = { search };
