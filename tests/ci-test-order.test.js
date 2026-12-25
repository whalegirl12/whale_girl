'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { loadPlan, ciTaskIds, ciPlanTaskIds } = require('../scripts/test-tasks');

test('CI 在 Node 调用桥接回归之前安装 Python 测试依赖', () => {
  const workflow = fs.readFileSync(path.join(__dirname, '..', '.github/workflows/tests.yml'), 'utf8');
  const plan = loadPlan(path.resolve(__dirname, '..'));
  const ids = ciTaskIds(workflow);
  const install = workflow.indexOf('run: python -m pip install');
  const nodeTests = workflow.indexOf('node scripts/test-tasks.js --task node-tests');
  const pythonTests = workflow.indexOf('node scripts/test-tasks.js --task python-tests');
  assert.ok(install >= 0, '桥接回归需要显式安装 Python 依赖');
  assert.ok(nodeTests >= 0 && pythonTests >= 0, 'Node 和 Python 回归都必须保留');
  assert.ok(install < nodeTests && install < pythonTests,
    'Node 也会运行 Python 桥接用例，依赖不能等到 Node 测试结束才安装');
  const command = workflow.slice(install).split(/\r?\n/)[0];
  for (const dependency of ['pillow', 'cryptography', 'requests']) {
    assert.match(command, new RegExp(`\\b${dependency}\\b`));
  }
  assert.deepEqual(ids, ciPlanTaskIds(plan), 'CI 必须按共同清单执行全部 CI 任务');
  const preflight = ids.indexOf('python-dependencies');
  assert.ok(preflight >= 0 && preflight < ids.indexOf('node-tests') && preflight < ids.indexOf('python-tests'),
    '本地与 CI 都必须在两组回归前核验 Python 依赖');
  const dependencyCommand = plan.tasks.find(task => task.id === 'python-dependencies').commands.flat().join(' ');
  for (const module of ['PIL', 'cryptography', 'requests']) {
    assert.match(dependencyCommand, new RegExp(`\\b${module}\\b`));
  }
  const node = plan.tasks.find((task) => task.id === 'node-tests').commands.flat();
  assert.ok(node.includes('--test') && node.includes('tests/*.test.js'), 'Node 实际执行测试 glob');
  const python = plan.tasks.find((task) => task.id === 'python-tests').commands.flat();
  assert.ok(python.includes('unittest') && python.includes('discover') && python.includes('test_*.py'),
    'Python 实际执行 unittest discovery');
});

test('CI 并行执行 Node、Python 与 Flutter，并由原有必需检查汇总', () => {
  const workflow = fs.readFileSync(path.join(__dirname, '..', '.github/workflows/tests.yml'), 'utf8');
  assert.match(workflow, /fail-fast: false/);
  assert.match(workflow, /suite: \[node, python, flutter\]/);
  assert.doesNotMatch(workflow, /setup-dotnet|matrix\.suite == 'legacy'/);
  const suites = {
    node: ['environment', 'actionlint', 'layers', 'release-check', 'privacy',
      'node-tests', 'doctor'],
    python: ['python-tests', 'bridge-selftests'],
    flutter: ['flutter-analyze', 'flutter-test', 'launcher-build'],
  };
  const steps = workflow.split(/^      - name:/m);
  for (const [suite, tasks] of Object.entries(suites)) {
    for (const task of tasks) {
      const step = steps.find(text => text.includes(`--task ${task} `));
      assert.ok(step?.includes(`if: always() && matrix.suite == '${suite}'`), `缺少${suite}回归套件：${task}`);
    }
  }
  const pythonDependencies = steps.find(text => text.includes('--task python-dependencies '));
  assert.ok(pythonDependencies?.includes(
    "if: always() && (matrix.suite == 'node' || matrix.suite == 'python')"));
  for (const task of suites.flutter) {
    const step = steps.find(text => text.includes(`--task ${task} `));
    assert.ok(step?.includes(
      "if: always() && matrix.suite == 'flutter' && (github.event_name != 'pull_request' || steps.changed.outputs.flutter == 'true')"),
    `${task} 必须只在 PR 的 Flutter 改动中运行，并在 main 上始终运行`);
  }
  assert.ok(workflow.includes("$flutter = Matches @('^launcher_flutter/"), 'PR 改动检测必须覆盖 launcher_flutter');
  const gate = workflow.slice(workflow.indexOf('\n  gate:'));
  assert.match(gate, /name: 测试 \/ 分层 \/ 编译/);
  assert.match(gate, /needs: \[checks\]/);
  assert.match(gate, /if: always\(\)/);
  assert.match(gate, /needs\.checks\.result \}\}" != "success"[^]+exit 1/);
  assert.doesNotMatch(gate, /needs\.ffmpeg/);
});

test('PR 改动检测使用浅克隆中实际检出的合并基线', () => {
  const workflow = fs.readFileSync(path.join(__dirname, '..', '.github/workflows/tests.yml'), 'utf8');
  assert.match(workflow, /fetch-depth:.*2/);
  assert.match(workflow, /git diff --name-only HEAD\^1 HEAD/);
  assert.doesNotMatch(workflow, /git diff --name-only \$\{\{ github\.event\.pull_request\.base\.sha/);
});
