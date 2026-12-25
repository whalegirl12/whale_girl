'use strict';

/**
 * M-10 回归：configPatch ↔ persona/store 的循环依赖收口。
 *
 * 1) 静态 require 图（含函数体内按需 require）不得再出现任何环；
 * 2) 加载 persona/store 不得把 infra/configPatch 拖进来；
 * 3) 行为保持不变：重载配置时仍会把 data/persona.json 合并进运行中的 config。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '..');
const SRC = path.join(ROOT, 'src');

function walk(dir, out = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(full, out);
    else if (ent.name.endsWith('.js')) out.push(full);
  }
  return out;
}

/** 只看 src 内的静态 require（相对路径，按 require 字面量解析；与 scripts/check-layers.js 同口径）。 */
function staticGraph() {
  const graph = new Map();
  for (const abs of walk(SRC)) {
    const rel = path.relative(SRC, abs).replace(/\\/g, '/');
    const text = fs.readFileSync(abs, 'utf8');
    const deps = new Set();
    const re = /require\(\s*['"](\.[^'"]+)['"]\s*\)/g;
    let m;
    while ((m = re.exec(text))) {
      let target = path.posix.normalize(path.posix.join(path.posix.dirname(rel), m[1].replace(/\\/g, '/')));
      if (!target.endsWith('.js') && !target.endsWith('.json')) target += '.js';
      if (!target.endsWith('.js')) continue;
      if (!fs.existsSync(path.join(SRC, target))) continue;
      deps.add(target);
    }
    graph.set(rel, [...deps]);
  }
  return graph;
}

function findCycles(graph) {
  let index = 0;
  const stack = [];
  const onStack = new Set();
  const indices = new Map();
  const low = new Map();
  const cycles = [];
  function visit(v) {
    indices.set(v, index);
    low.set(v, index);
    index += 1;
    stack.push(v);
    onStack.add(v);
    for (const w of graph.get(v) || []) {
      if (!indices.has(w)) {
        visit(w);
        low.set(v, Math.min(low.get(v), low.get(w)));
      } else if (onStack.has(w)) {
        low.set(v, Math.min(low.get(v), indices.get(w)));
      }
    }
    if (low.get(v) === indices.get(v)) {
      const comp = [];
      let w;
      do {
        w = stack.pop();
        onStack.delete(w);
        comp.push(w);
      } while (w !== v);
      if (comp.length > 1) cycles.push(comp.sort());
    }
  }
  for (const v of graph.keys()) if (!indices.has(v)) visit(v);
  return cycles;
}

test('src 静态 require 图无环（含函数内按需 require），configPatch ↔ persona/store 不再成环', () => {
  const graph = staticGraph();
  assert.ok(graph.has('infra/configPatch.js'));
  assert.ok(graph.has('persona/store.js'));
  assert.ok(graph.has('infra/configWriter.js'));
  const cycles = findCycles(graph);
  assert.deepEqual(cycles, [], '存在静态 require 环：' + cycles.map(c => c.join(' -> ')).join(' | '));
  // 依赖方向必须保持 configPatch → persona/store → configWriter，而 configWriter 不回头依赖上层。
  assert.ok(graph.get('infra/configPatch.js').includes('persona/store.js'));
  assert.ok(graph.get('persona/store.js').includes('infra/configWriter.js'));
  assert.ok(!graph.get('persona/store.js').includes('infra/configPatch.js'));
  assert.ok(!(graph.get('infra/configWriter.js') || []).some(dep => dep.startsWith('persona/') || dep.startsWith('http/') || dep.startsWith('pipeline/')));
});

test('加载 persona/store 不会顺带加载 infra/configPatch（单向边界）', () => {
  const output = execFileSync(process.execPath, ['-e', [
    "const store = require('./src/persona/store');",
    "const loaded = Object.keys(require.cache).map(p => p.replace(/\\\\/g, '/')).filter(p => p.endsWith('/src/infra/configPatch.js'));",
    "process.stdout.write(JSON.stringify({ loaded, save: typeof store.save, apply: typeof store.apply }));",
  ].join(' ')], { cwd: ROOT, encoding: 'utf8' });
  const result = JSON.parse(output);
  assert.deepEqual(result.loaded, [], 'persona/store 不得 require configPatch');
  assert.equal(result.save, 'function');
  assert.equal(result.apply, 'function');
});

test('重载配置时仍把 persona.json 合并进运行中的 config（打破循环后行为不变）', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-config-cycle-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    server: { port: 0, openBrowser: false },
    persona: { name: '配置里的旧称呼' },
    chat: { emojiChance: 0 },
  }, null, 2));
  const { loadConfig } = require('../src/infra/config');
  const { applyConfigPatch } = require('../src/infra/configPatch');
  const cfg = loadConfig({ root, env: {} });
  fs.mkdirSync(cfg.paths.dataDir, { recursive: true });
  fs.writeFileSync(path.join(cfg.paths.dataDir, 'persona.json'), JSON.stringify({ name: '人设文件里的称呼' }));
  const runtime = { config: cfg, logger: { info() {}, warn() {} }, offlineConfiguration: true };

  applyConfigPatch(runtime, { 'chat.emojiChance': 0.25 });

  assert.equal(runtime.config.chat.emojiChance, 0.25, '补丁本身生效');
  assert.equal(runtime.config.persona.name, '人设文件里的称呼', '重载仍要合并 persona.json，否则改设置会把称呼盖回默认');
  const onDisk = JSON.parse(fs.readFileSync(path.join(root, 'config.json'), 'utf8'));
  assert.equal(onDisk.chat.emojiChance, 0.25);
  assert.equal(onDisk.persona.name, '配置里的旧称呼', 'persona.json 的合并只影响内存，不改写 config.json 的人设名');
});
