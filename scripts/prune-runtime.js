'use strict';

const fs = require('node:fs');
const path = require('node:path');

// 显式列出开发期文件；不按名称递归删除，避免误删 win32ui 和业务动态导入的模块。
const removable = [
  'PyWin32.chm', 'win32/Demos', 'win32/include', 'win32/libs',
  'win32com/demos', 'win32com/HTML', 'win32com/include', 'win32com/libs',
  'win32comext/axscript/demos', 'pythonwin/pywin/Demos',
  'numpy/f2py', 'numpy/_core/include', 'numpy/_core/lib',
];

function sizeOf(file) {
  const stat = fs.lstatSync(file);
  if (stat.isSymbolicLink()) throw new Error(`裁剪路径不允许符号链接：${file}`);
  return stat.isDirectory()
    ? fs.readdirSync(file).reduce((sum, name) => sum + sizeOf(path.join(file, name)), 0)
    : stat.size;
}

function prune(root) {
  const site = path.join(path.resolve(root), 'python/Lib/site-packages');
  if (!fs.existsSync(path.join(site, 'numpy/__init__.py')) || !fs.existsSync(path.join(site, 'win32/lib'))) {
    throw new Error('目标不是完整的 Windows Python 运行库，拒绝裁剪');
  }
  const targets = [...removable];
  for (const name of fs.readdirSync(site)) {
    if (!/^(pip|setuptools|wheel)-[^/]+\.dist-info$/.test(name)) continue;
    // 构建工具本体已移除，许可证仍原样保留在同一 dist-info 目录。
    for (const child of fs.readdirSync(path.join(site, name))) {
      if (!/^(licenses?|copying|notice)(\.|$)/i.test(child)) targets.push(`${name}/${child}`);
    }
  }
  const present = [];
  // 先检查所有路径，再开始删除；任何链接都不能把删除范围带出运行库。
  for (const rel of targets) {
    const target = path.resolve(site, rel);
    if (!target.startsWith(site + path.sep)) throw new Error(`裁剪路径越界：${rel}`);
    let parent = target;
    while (parent !== site) {
      if (fs.existsSync(parent) && fs.lstatSync(parent).isSymbolicLink()) throw new Error(`裁剪路径不允许符号链接：${rel}`);
      parent = path.dirname(parent);
    }
    if (fs.existsSync(target)) present.push({ path: target, bytes: sizeOf(target), relative: rel });
  }
  for (const item of present) fs.rmSync(item.path, { recursive: true });
  return { bytes: present.reduce((sum, item) => sum + item.bytes, 0), paths: present.map((item) => item.relative) };
}

if (require.main === module) {
  try {
    const result = prune(path.resolve(process.argv[2] || path.join(__dirname, '../runtime')));
    console.log(`运行库保守裁剪：${result.paths.length} 项，减少 ${(result.bytes / 1048576).toFixed(2)} MiB`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}

module.exports = { prune, removable };
