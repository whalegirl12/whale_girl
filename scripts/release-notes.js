'use strict';

const fs = require('node:fs');
const path = require('node:path');

const POPUP_SECTION = /^### 更新弹窗摘要[ \t]*\r?\n([\s\S]*?)(?=^### |$(?![\s\S]))/m;
// 版本标题下的发布状态行（已发布 / 未发布 / 随下一版发布）是给维护者看的，
// 不该进 GitHub / 更新弹窗正文。
const RELEASED_MARKER = /^>[ \t]*(?:已发布|未发布|未单独发布)[^\r\n]*(?:\r?\n)?/gm;
const INSTALL_GUIDANCE = '### 安装说明\n\n精简升级包（文件名含 `-slim`）仅供启动器内检查更新时使用；手动下载、首次安装、迁移或修复请使用完整安装包。';

function versionNotes(changelog, version) {
  const escaped = String(version).replace(/^v/, '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const match = String(changelog).match(new RegExp('^##\\s+v?' + escaped + '\\s*\\r?\\n([\\s\\S]*?)(?=^##\\s|$(?![\\s\\S]))', 'm'));
  if (!match || !match[1].trim()) throw new Error('没有找到该版本的更新说明');
  return match[1].replace(RELEASED_MARKER, '').trim();
}

function releaseNotes(changelog, version) {
  const details = versionNotes(changelog, version).replace(POPUP_SECTION, '').trim();
  if (!details) throw new Error('没有找到该版本的详细更新说明');
  return `${details}\n\n${INSTALL_GUIDANCE}`;
}

function popupSummary(changelog, version) {
  const summary = versionNotes(changelog, version).match(POPUP_SECTION)?.[1].trim();
  if (!summary) throw new Error('没有找到该版本的更新弹窗摘要');
  const lines = summary.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  if (lines.length > 5 || lines.some((line) => !/^- \S/.test(line) || line.replace(/^- /, '').length > 15)) {
    throw new Error('更新弹窗摘要须为 1～5 条，每条最多 15 个字符');
  }
  return lines.join('\n');
}

if (require.main === module) {
  try {
    const [, , version, option] = process.argv;
    const changelog = fs.readFileSync(path.join(__dirname, '..', 'docs', 'CHANGELOG.md'), 'utf8');
    const format = option === '--summary' ? popupSummary : releaseNotes;
    process.stdout.write(format(changelog, version || '') + '\n');
  }
  catch (err) { console.error(err.message); process.exitCode = 1; }
}

module.exports = { releaseNotes, popupSummary };
