'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { render, releaseVersion } = require('./render-website-releases');
const { describeError } = require('../src/infra/errors');
const { validateSupport } = require('./website-support');
const { COMMIT_ID } = require('./fetch-website-data');
const { SNAPSHOT_FILE, validateSnapshot } = require('./website-supporters');
const APP = 'https://github.com/whalegirl12/whale_girl';
const APP_PATH = new URL(APP).pathname;
const MARKET = 'https://github.com/Muzi0336/WG-plugins';
const ORIGIN = 'https://wgirl.zyyc.cc/';
const INDEXES = new Set(['index-v5.json', 'index-personas.json']);
const dateFormat = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Asia/Shanghai', dateStyle: 'short' });
const e = value => String(value ?? '').replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const date = value => dateFormat.format(new Date(value));
const link = (href, text, className = 'text-link') => `<a class="${className}" href="${e(href)}" target="_blank" rel="noopener noreferrer">${e(text)} <span aria-hidden="true">↗</span></a>`;
const isRelease = item => item && !item.draft && item.tag_name && item.published_at && Number.isFinite(Date.parse(item.published_at));

function releaseSlug(tag) {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/.test(tag)) throw new Error('发行版本标识无效');
  return tag;
}

function releaseTitle(item) { return String(item.name || item.tag_name); }
function size(bytes) {
  return bytes >= 1048576 ? `${(bytes / 1048576).toFixed(1)} MiB` : `${(bytes / 1024).toFixed(1)} KiB`;
}

function withoutComments(text) {
  const fragments = [];
  let cursor = 0;
  for (;;) {
    const start = text.indexOf('<!--', cursor);
    if (start === -1) { fragments.push(text.slice(cursor)); break; }
    fragments.push(text.slice(cursor, start));
    // 保留边界，避免删除后将两侧碎片重新拼成 HTML 标记；输出仍须逐段转义。
    fragments.push('\n');
    const end = text.indexOf('-->', start + 4);
    if (end === -1) break;
    cursor = end + 3;
  }
  return fragments.join('');
}

function notes(body) {
  // 不执行发行说明中的 HTML，也不将第三方 Markdown 链接变成可执行 URL。
  const lines = withoutComments(String(body || '此版本未提供更新说明，请查看 GitHub 发行页。')).split(/\r?\n/);
  let code = false;
  let list = false;
  let headingIndex = 0;
  const headings = [];
  const result = [];
  for (const line of lines) {
    if (/^\s*```/.test(line)) {
      if (list) { result.push('</ul>'); list = false; }
      result.push(code ? '</code></pre>' : '<pre><code>'); code = !code; continue;
    }
    if (code) { result.push(e(line) + '\n'); continue; }
    const bullet = /^\s*(?:[-*+]\s+|\d+\.\s+)(.*)$/.exec(line);
    if (bullet) {
      if (!list) { result.push('<ul>'); list = true; }
      result.push(`<li>${e(bullet[1])}</li>`); continue;
    }
    if (list) { result.push('</ul>'); list = false; }
    const heading = /^#{1,6}\s+(.*)$/.exec(line);
    if (heading) {
      const id = `note-${headingIndex++}`;
      headings.push({ id, title: heading[1] });
      result.push(`<h2 id="${id}">${e(heading[1])}</h2>`);
    }
    else if (/^>/.test(line)) result.push(`<blockquote>${e(line.replace(/^>\s?/, ''))}</blockquote>`);
    else if (line.trim()) result.push(`<p>${e(line)}</p>`);
  }
  if (list) result.push('</ul>');
  if (code) result.push('</code></pre>');
  return { html: result.join('\n'), headings };
}

function header(prefix, current) {
  const nav = [['', '首页'], ['downloads/', '下载中心'], ['guide/', '使用教程'], ['plugins/', '插件市场'], ['support/', '支持我们'], ['team/', '团队']];
  return `<a class="skip" href="#main">跳转到主要内容</a><header class="header"><nav class="nav wrap" aria-label="主导航">
    <a class="brand" href="${prefix}" aria-label="鲸鲸首页"><img class="brand-icon" src="${prefix}images/launcher-icon.png" alt="" width="256" height="256"><span>鲸鲸 <span class="brand-en">Whale Girl</span></span></a>
    <button class="menu-toggle icon-button" aria-label="打开导航" aria-expanded="false" aria-controls="nav-links"><span></span><span></span></button>
    <div class="nav-links" id="nav-links">${nav.map(([route, text]) => `<a href="${prefix}${route}"${route === current ? ' aria-current="page"' : ''}>${text}</a>`).join('')}</div>
    <div class="nav-actions"><button id="theme-toggle" class="icon-button" aria-label="切换明暗主题"><svg class="sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"/></svg><svg class="moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M20 15A9 9 0 0 1 9 4a9 9 0 1 0 11 11Z"/></svg></button><a class="button small" href="${prefix}downloads/">免费下载 <span aria-hidden="true">↗</span></a></div>
  </nav></header>`;
}

function footer(prefix) {
  return `<footer class="footer wrap"><div class="footer-top"><a class="brand" href="${prefix}"><img class="brand-icon" src="${prefix}images/launcher-icon.png" alt="" width="256" height="256">鲸鲸 <span class="brand-en">Whale Girl</span></a><span>A little whale in your digital world.</span>${link(APP, 'GitHub')}</div><div class="footer-bottom"><span>© <span id="year">2026</span> Whale Girl. 开源，让美好继续发生。</span><div><a href="${prefix}#supporters">打赏致谢</a><a href="${prefix}support/transparency/">打赏公示</a>${link(`${APP}/blob/main/docs/PRIVACY.md`, '隐私说明')}${link(`${APP}/blob/main/LICENSE`, '开源许可')}</div></div></footer>`;
}

function layout(route, title, description, content, current) {
  const depth = route.split('/').filter(Boolean).length;
  const prefix = depth ? '../'.repeat(depth) : './';
  const page = route.startsWith('downloads/') && depth > 1 ? 'release' : route.startsWith('plugins/') && depth > 1 ? 'plugin' : depth > 1 ? 'transparency' : route.split('/')[0];
  return `<!doctype html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="theme-color" content="#ffffff"><meta name="description" content="${e(description)}"><title>${e(title)} — 鲸鲸 Whale Girl</title><link rel="canonical" href="${ORIGIN}${route}"><link rel="icon" href="${prefix}images/launcher-icon.png" type="image/png"><script src="${prefix}theme.js"></script><link rel="stylesheet" href="${prefix}style.css"><link rel="stylesheet" href="${prefix}pages.css"><link rel="stylesheet" href="${prefix}polish.css"><script src="${prefix}site-motion.js" defer></script><script src="${prefix}site.js" defer></script></head><body class="content-page page-${page}" data-page="${page}">${ambient()}${header(prefix, current)}<main id="main" class="wrap page-main">${pageBrand(prefix, page)}${content}</main>${footer(prefix)}</body></html>\n`;
}

function pageBrand() {
  return '';
}

function ambient() {
  return '<div class="site-ambient" aria-hidden="true"><div class="ambient-glow"></div><svg viewBox="0 0 1400 700" preserveAspectRatio="none"><path class="current current-one" d="M-100 430C200 80 650 850 1500 150"/><path class="current current-two" d="M-100 500C350 150 800 780 1500 240"/><path class="current current-three" d="M-100 550C500 250 900 730 1500 340"/></svg><i class="ambient-dot dot-a"></i><i class="ambient-dot dot-b"></i><i class="ambient-dot dot-c"></i></div>';
}

function intro(kicker, title, description) {
  return `<div class="page-intro"><div><p class="eyebrow">${e(kicker)}</p><h1>${title}</h1></div><p class="page-lead">${description}</p></div>`;
}

function guidePage() {
  return intro('使用教程', '让鲸鲸回你第一条微信', '从下载、配置模型到微信里收到回复。已装好的用户也可以直接跳到对应功能。') + `
  <article class="guide-content prose">
    <nav class="info-panel" aria-label="本页教程目录">
      <h2>本页目录</h2>
      <div class="inline-links"><a href="#install">下载与安装</a><a href="#model">配置模型</a><a href="#wechat-bridge">接入微信</a><a href="#first-reply">测试第一条回复</a><a href="#workbench-43">4.3 功能设置</a><a href="#troubleshooting">常见问题</a><a href="#phone-control">手机远程控制</a><a href="#plugins">安装插件</a><a href="#data">备份与隐私</a><a href="#recovery">升级与恢复</a></div>
    </nav>

    <section class="page-section" aria-labelledby="install">
      <h2 id="install">下载与安装</h2>
      <p>准备一台 Windows 10 或 11 电脑、已登录的微信 4.x 桌面版，以及一个可用的模型 API Key。第一次建议用微信小号和测试群。</p>
      <ol class="steps">
        <li>打开<a href="../downloads/">下载中心</a>，选择最新正式发行，在发行文件里下载以 <code>-setup.exe</code> 结尾的 Windows 安装包。</li>
        <li>运行安装包。安装路径建议使用英文，例如 <code>D:\\whale-girl</code>。安装包自带运行环境。</li>
        <li>从桌面打开「鲸鲸」。已有旧版的用户可先阅读<a href="#data">备份与更新说明</a>。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="model">
      <h2 id="model">配置模型</h2>
      <ol class="steps">
        <li>以 DeepSeek 为例，在<a href="https://api-docs.deepseek.com/zh-cn/">DeepSeek 官方 API 文档</a>点「申请一个 API key」，登录平台创建并复制 Key。</li>
        <li>打开「设置 → API 接入 → 聊天」，在「服务商」选择 DeepSeek，填入 API Key，选择可用的模型。使用其他服务商时，选择对应的预设并填写它的 Key。</li>
        <li>保存设置。模型调用按你选择的服务商规则计费，分享截图或日志前请遮住 Key。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="wechat-bridge">
      <h2 id="wechat-bridge">接入微信</h2>
      <ol class="steps">
        <li>在同一台电脑登录要让鲸鲸使用的微信账号。微信和鲸鲸以同一级别的权限运行，通常双击正常打开两个程序即可。</li>
        <li>在鲸鲸点右上角「启动」。打开左侧「微信桥接」，等账号列表出现后，点你要用的账号卡。只有一个账号也建议核对一下昵称。列表为空时点「刷新账号」，并确认微信已登录、主窗口已打开。</li>
        <li>打开「状态」，确认内核已运行、桥接在线、微信账号已确认。回到「设置 → API 接入 → 聊天」，点「测试连通」。模型调用成功后，保持电脑解锁、微信主窗口可用，再测试微信回复。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="first-reply">
      <h2 id="first-reply">测试第一条回复</h2>
      <ol class="steps">
        <li><strong>先测私聊。</strong>用另一个微信号给机器人账号发一句「你好，能看到我吗？」。机器人账号收到消息并发出一条回复后，再测群聊。</li>
        <li><strong>再测群聊。</strong>把两个号加入同一个测试群，用另一个号在输入框里输入 @，从微信弹出的成员列表里选中机器人账号，然后发一句「在吗？」。</li>
        <li><strong>限制发言范围。</strong>如果你只想让它在测试会话回消息，打开「微信桥接 → 发言范围 · 黑白名单」，勾选测试私聊和测试群，再开启「仅允许白名单会话发言」。开启后，空白名单会暂停所有会话发言。需要暂停整个程序时，点右上角「停止」。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="workbench-43">
      <h2 id="workbench-43">4.3 功能设置</h2>
      <p>下面按 4.3 的工作台布局说明。正式下载以<a href="../downloads/">下载中心</a>为准。较早版本的同类入口可能在同一页的其他位置。</p>

      <h3 id="wechat-options">微信桥接与群聊</h3>
      <ol class="steps">
        <li><strong>账号。</strong>平常用「微信桥接」的账号卡切换。需要手动填写账号 ID 或调整双开守卫时，再展开「账号与图片兼容」。双开时，核对机器人用的是哪个号再开始测试。</li>
        <li><strong>文字发送。</strong>「自动」优先尝试后台文字发送，能安全回退时才使用前台。微信找不到会话、文字一直发不出时，可在电脑解锁并打开微信主窗口后试「仅前台」。表情包、录制语音和发表朋友圈会切到微信前台；开启朋友圈发表后，页面会直接显示文字也使用前台发送。</li>
        <li><strong>看图和编码。</strong>默认从本地图片缓存取图。配置了看图模型但取不到图时，可展开「账号与图片兼容」试「允许窗口截图（实验性）」，先留在测试会话观察效果。遇到后台文字乱码，再展开「后台发送兼容」检查编码。平时用自动，旧微信的 GBK 和新微信的 UTF-16 都是兼容选项。</li>
        <li><strong>群聊回复和拍一拍。</strong>在「设置 → 高级模式 → 群聊」选择「被点名时回复」或「允许偶尔插话」。后者可调插话概率，例如 0.06 约为 6%。拍一拍在「微信桥接」单独启用，开启后再设置回话和回拍概率。</li>
      </ol>

      <h3 id="personas">人设和主人</h3>
      <ol class="steps">
        <li>在「人设」填写角色名字、性格、职业。希望群里能通过名字叫到它时，务必核对人设名字和微信里别人看到的昵称，或将常用叫法加到别名。</li>
        <li>在「身份关系」搜索自己的微信联系人并点击对应结果，以账号 ID 绑定主人。她喊你什么属于称呼，可另填。</li>
        <li>想补充说话风格时展开「自定义补充提示词」，写一句具体要求，例如「回复简短一点，遇到没把握的事情先问一句」。在「聊天篇幅」调整私聊和群聊的字数，再回测试会话验证。</li>
      </ol>

      <h3 id="stickers">表情包</h3>
      <ol class="steps">
        <li>打开「表情包」，勾选「启用表情包（实验性）」。点击「打开文件夹」，打开要使用的分类目录，将支持的图片或 GIF 放进去，返回启动器点「刷新」。</li>
        <li>在表情包页下方，把测试会话设为「文件传输助手」，保持微信窗口可用，然后点「排队测试发送」。到微信里确认图片确实到了，再回测试私聊试「发个开心的表情包」。</li>
      </ol>

      <h3 id="voice-send">微信语音发送</h3>
      <ol class="steps">
        <li>打开「语音发送」并启用实验性开关。如果 Windows 中没有 VB-CABLE 设备，点击页面底部的「安装 VB-CABLE 官方驱动」，在驱动窗口点 <strong>Install Driver</strong>，按提示重启。</li>
        <li>把微信的麦克风设为 <strong>CABLE Output</strong>，鲸鲸的播放输出选 <strong>CABLE Input</strong>。微信「设置 → 快捷键 → 发语音」和鲸鲸「微信录音快捷键」要设成同一组按键，教程以 <strong>Ctrl+Tab</strong> 为例。</li>
        <li>在鲸鲸选语音厂商，点「打开当前厂商的 Key 页面」，创建并填写语音 Key。以 BreezeBlue 为例，可先用「中英双语版」和「大肥鱼（机灵版）」。聊天模型负责写回复，语音模型负责把回复读出来。</li>
        <li>先测 API Key，再点「发送测试语音到文件传输助手」。等测试结束后，到文件传输助手点开听。能听到声音后，再调随机发送概率，或在测试私聊里说「发一条语音听听」。</li>
      </ol>

      <h3 id="moments">朋友圈</h3>
      <ol class="steps">
        <li><strong>先读缓存。</strong>在「朋友圈」点「读取最近 20 条」。想筛某条动态就输入正文关键词，想只看自己的动态就勾「只看自己」。读不到时，可先在微信打开朋友圈让本地缓存更新，再回来读。</li>
        <li><strong>手动互动。</strong>在「读取本地缓存」填一个有辨识度的正文关键词，再展开「手动互动」，填写发布者在朋友圈里显示的准确昵称并选择动作。评论时填写正文，回复评论时再填写被回复人的昵称。点「执行所选互动」后，到微信里核对结果。状态未确认时先检查，避免重复操作。</li>
        <li><strong>试发表。</strong>用测试号勾选「启用朋友圈发表（强制前台）」并保存，保持电脑解锁，点「立即发表一条」。这一步会真实发表，文案可能参考近期聊天，包含群聊、私聊与主人对话。</li>
        <li><strong>设置定时和配图。</strong>测试成功后再勾选「定时自动发表」，填写间隔和每天上限并保存。初次可设为每天最多 1 条。想配图时打开开心、傲娇或炸毛图片目录，放入 PNG 或 JPG，再选「按情绪配一张图片」。</li>
      </ol>

      <h3 id="reminders">日记、提醒和主动搭话</h3>
      <p>打开「主动与提醒」。先在人设里绑定主人。不同功能各有开关，建议先单独测试一项。日记可以先试写一篇，再决定是否每天自动写和是否发给主人。主动搭话可以先选「只找主人」，确认接收对象后再调整时间段和次数。</p>
    </section>

    <section class="page-section" aria-labelledby="troubleshooting">
      <h2 id="troubleshooting">常见问题</h2>
      <details><summary>微信账号没识别，或者桥接起不来</summary><p>先确认微信已在同一台电脑登录，微信和鲸鲸以同一级别权限运行。回到「微信桥接」检查账号选择和日志，再启动一次。</p></details>
      <details><summary>桥接在运行，但鲸鲸没回复</summary><p>先从另一个微信号在测试群实际 @ 机器人账号，确认测试群在允许发言范围内。再看日志有没有收到这条消息，以及模型请求是否报错。鉴权报错时核对服务商与 Key，余额或限流报错时检查服务商账户。</p></details>
      <details><summary>日志显示生成了回复，微信里没有消息</summary><p>确认电脑没有锁屏、微信窗口没有最小化，且桥接绑定的是测试群里的机器人账号。查看「微信桥接」日志里的发送结果。</p></details>
      <p>还卡住时，打开「诊断 → 导出日志」，提交鲸鲸版本、微信版本和复现步骤。发送前检查日志及截图里的账号、Key 和聊天原文。<a href="${APP}/issues">去 GitHub 反馈</a></p>
    </section>

    <section class="page-section" aria-labelledby="phone-control">
      <h2 id="phone-control">手机远程控制</h2>
      <p>适用于包含手机控制台的鲸鲸版本，例如 4.2.0。使用普通权限启动微信和鲸鲸，电脑与手机要能加入同一个 Tailscale 网络。</p>
      <ol class="steps">
        <li>安装时保留「安装手机远程控制」。打开安装目录中的「手机远程控制」文件夹。如果希望让手机启动内核，在鲸鲸「状态」页展开「主机与远程控制」，勾选「允许手机启动内核」。</li>
        <li>在电脑双击「1 - 下载或安装 Tailscale」。手机也安装 Tailscale，确认两台设备已连接到同一个网络。</li>
        <li>双击「2 - 一键打开控制台」，记下配对 Key，保持窗口开启。再双击「3 - 一键复制手机访问地址」，按提示完成首次授权。</li>
        <li>在手机浏览器打开复制的地址，输入配对 Key。能看到「主机」状态，就完成配对。配对 Key 只在自己的设备上使用。</li>
      </ol>
      <details><summary>手机打不开地址，或电脑显示离线</summary><p>检查手机的 Tailscale 已连接，并确认电脑在线且第 2 步窗口仍开着。遇到 DNS 错误时核对手机的 Tailscale DNS 设置。电脑睡眠或断网会让控制台离线，锁屏也会影响依赖截图的功能。</p></details>
      <p><a href="${APP}/blob/main/tools/remote-console/README.md">查看手机控制的完整排障说明</a></p>
    </section>

    <section class="page-section" aria-labelledby="plugins">
      <h2 id="plugins">安装插件</h2>
      <p>在<a href="../plugins/">插件市场</a>查看插件用途、权限和最低客户端版本。然后在鲸鲸启动器的「插件市场」安装，也可以下载 ZIP 后选择「从本地安装」。根据插件卡片提示启用并配置。</p>
      <p>4 级 Node 插件以当前系统用户权限运行，不是沙箱，启用前必须单独确认「授予完整系统权限」。授权前核对作者和用途。</p>
    </section>

    <section class="page-section" aria-labelledby="data">
      <h2 id="data">备份、更新与隐私</h2>
      <p>更新前请退出启动器、内核和桥接，复制完整安装目录到另一处。至少保存完整 <code>data/</code>（包含记忆、<code>data/config.json</code>、<code>data/plugins/</code>）以及旧版根目录的 <code>config.json</code>（若存在）。常规更新可在启动器里点「检查更新」。备份可能包含聊天、记忆、配置和密钥，请仅保存在自己的设备上。</p>
      <p>记忆保存在本机。调用配置好的云模型时，模型请求会发往对应服务商。详见<a href="${APP}/blob/main/docs/PRIVACY.md">鲸鲸隐私政策</a>。</p>
    </section>
    <section class="page-section" aria-labelledby="recovery">
      <h2 id="recovery">从 4.2.1 升级到 4.3：更新与恢复</h2>
      <p>以下是 Windows WPF 启动器从 4.2.1 升到 4.3 的历史流程。直接使用 Flutter 启动器请参见<a href="#flutter-legacy-plugins">旧插件升级</a>。请先核对下载中心的正式发布版本；开发中的版本不等于已发布版本。</p>
      <ol>
        <li><strong>更新前备份。</strong>退出鲸鲸及桥接，复制完整安装目录，并保留这份升级前的完整备份。不要只备份启动器 EXE，也不要让两个版本同时使用同一份数据。</li>
        <li><strong>安装并首次启动。</strong>从启动器检查更新，或在<a href="../downloads/">下载中心</a>下载官方安装包并选择原安装目录。安装器保留用户数据，但首次启动会转换旧记忆，并扫描旧协议插件。</li>
        <li><strong>等待记忆转换。</strong>首次启动会在内核和桥接启动前自动检查旧记忆，校验备份 <code>data/backups/memory-pre-v3-*.zip</code>，默认保留 30 天。它只覆盖记忆文件，不能替代完整备份，也不包含全部配置和插件。转换失败时会保留备份、原目录和提示信息并阻止启动，下次启动自动重试；不要直接删除数据或锁文件。</li>
        <li><strong>旧版插件迁移。</strong>此 Windows 历史版本由 WPF 启动器自动停用旧协议插件，并尝试换成同 ID、同作者的兼容包。直接升级至 Flutter 启动器时，请使用下方的批量升级步骤。</li>
        <li><strong>检查实际使用。</strong>核对模型与微信配置、记忆数量和插件设置，测试一条私聊回复，确认正常后再继续使用；妥善保留升级前备份。</li>
      </ol>
      <h3 id="flutter-legacy-plugins">Flutter 启动器的旧插件升级（4.6.0 起）</h3>
      <ol>
        <li>升级前退出鲸鲸、内核和桥接，备份整个安装目录。至少保留完整 <code>data/</code> 和旧版根目录的 <code>config.json</code>（若存在）。</li>
        <li>在「插件市场 → 已安装」选择「预览全部升级」。市场需要提供同 ID、同作者且适用当前鲸鲸版本的新协议包。</li>
        <li>核对可保留和需重填的设置，选择「备份并全部升级」。启动器逐项校验备份、安装停用的新版，并在列表中汇总结果。备份在插件所在数据目录的 <code>backups/plugin-pre-protocol/</code> 内。请在新版插件设置中重新配置密钥并确认权限。</li>
        <li>旧包无法识别、没有兼容新版或下载失败时，原件会保留。升级中断后，重新打开市场并刷新以恢复或确认结果。</li>
      </ol>
      <h3>更新失败或需要手工恢复旧版</h3>
      <ol>
        <li>完全退出启动器、内核与桥接，把当前完整目录另存，保留升级后新增的数据与错误提示。</li>
        <li>优先恢复升级前复制的整个安装目录；也可从<a href="../downloads/">官网下载历史安装包</a>安装到单独目录，再恢复与该版本配套的升级前完整数据和配置。</li>
        <li>只启动恢复后的一个实例，核对配置、记忆与微信连接。不要将升级后的新记忆格式直接覆盖给旧程序，也不要混合新旧插件目录。</li>
      </ol>
      <p>只有记忆 ZIP 时，请先解压到独立临时目录核对内容；它不能还原完整安装环境。没有升级前完整备份时，保留当前数据并联系项目维护者，根据提示排查，避免反复覆盖。启动器不再提供历史版本入口，恢复说明和历史下载统一在官网维护。</p>
    </section>
  </article>`;
}

function searchFilters(label, placeholder, selects = '') {
  return `<div class="filter-bar" data-filters hidden><label class="search-field">${e(label)}<input type="search" placeholder="${e(placeholder)}" autocomplete="off"></label>${selects}</div><p class="filter-status" id="filter-status" role="status" aria-live="polite"></p>`;
}

function selectFilter(label, key, options) {
  return `<label>${e(label)}<select data-key="${key}"><option value="">全部</option>${options.map(([value, text]) => `<option value="${e(value)}">${e(text)}</option>`).join('')}</select></label>`;
}

// 小头像随页面到达，旧浏览器仍可选择原始 PNG。
function memberAvatar(member, prefix) {
  const png = `<img class="person-avatar" src="${prefix}images/team/${e(member.login)}.png" alt="" width="96" height="96">`;
  if (!member.avatarWebp) return png;
  return `<picture><source type="image/webp" srcset="data:image/webp;base64,${member.avatarWebp}">${png}</picture>`;
}

function teamCards(team, prefix, preview = false) {
  return `<div class="team-grid">${team.members.map(member => `<article class="person-card"><div class="person-heading">${memberAvatar(member, prefix)}<div><h${preview ? '3' : '2'}>${e(member.name || member.login)}</h${preview ? '3' : '2'}><p class="person-role">${e(member.role)}</p></div></div>${preview ? '' : `<blockquote>${e(member.message)}</blockquote>`}${link(`https://github.com/${member.login}`, member.name ? '@' + member.login : 'GitHub')}</article>`).join('')}</div>`;
}

// Android has an independent prerelease channel. Keep it out of desktop update feeds.
function androidDownload() {
  const repo = 'https://github.com/whalegirl12/whale_girl_android';
  const version = '0.7.3';
  const files = repo + '/releases/download/v' + version;
  return ['<section id="android" class="info-panel android-download" aria-labelledby="android-heading">',
    '<div><span class="tag">正在测试</span>',
    '<h2 id="android-heading">鲸鲸 Android ' + version + '</h2>',
    '<p><strong>目前仍在测试阶段，尚非正式版。</strong>请保持竖屏、亮屏解锁。建议先用备用机测试一个私聊。启用自动回复会真实发送消息，并可能产生模型费用。</p>',
    '<p>已设置 TalkBack 快捷方式时，同时长按音量＋和音量－约 3 秒即可启停。不同机型的设置可能不同。</p>',
    '<div class="android-help"><a class="text-link" href="' + repo + '/blob/v' + version + '/docs/TESTING.md">安装教程 ↗</a>',
    '<a class="text-link" href="' + repo + '/blob/v' + version + '/docs/COMPATIBILITY.md">设备兼容 ↗</a>',
    '<a class="text-link" href="' + repo + '/releases/tag/v' + version + '">版本说明和校验值 ↗</a></div></div>',
    '<div class="android-files"><a class="button" href="' + files + '/WhaleGirl-' + version + '.apk">下载通用版 APK</a>',
    '<a class="button secondary" href="' + files + '/WhaleGirl-' + version + '-arm64-v8a.apk">下载 ARM64 版 APK</a>',
    '<p>两个包任选其一。机型不确定时选通用版。</p></div></section>'].join('');
}

function downloads(releases, latest) {
  const years = [...new Set(releases.map(item => date(item.published_at).slice(0, 4)))].sort().reverse();
  return intro('DOWNLOAD / RELEASE ARCHIVE', '把鲸鲸带回你的日常。', '下载 Windows 正式版、安卓测试版，或查看历史版本。')
    + `<div class="download-overview"><section class="highlight-panel"><div><span class="tag"><span class="live-dot"></span>最新正式发行</span><h2>${e(releaseTitle(latest))}</h2><p>发布于 ${date(latest.published_at)} · Windows · ${latest.assets?.length || 0} 个发行文件</p><a class="button" href="./${releaseSlug(latest.tag_name)}/">查看下载与更新说明 <span aria-hidden="true">↗</span></a></div><span class="release-mark" aria-hidden="true">${e(releaseVersion(latest.tag_name))}</span></section><aside class="install-brief info-panel"><p class="eyebrow">FIRST HELLO</p><h2>三步，开始相处。</h2><ol><li>下载对应版本的安装文件</li><li>准备微信账号与模型 API Key</li><li>在桌面启动器中配置并启动</li></ol><a class="text-link" href="../guide/#install">阅读安装教程 <span aria-hidden="true">↗</span></a></aside></div>`
    + androidDownload()
    + `<section class="page-section" aria-labelledby="history-heading"><div class="section-heading"><div><p class="eyebrow">RELEASE ARCHIVE</p><h2 id="history-heading">下载历史</h2></div>${link(`${APP}/releases`, 'GitHub 发行记录')}</div>`
    + searchFilters('搜索版本', '版本号或更新标题', selectFilter('发布年份', 'year', years.map(year => [year, year])) + selectFilter('发行类型', 'kind', [['stable', '正式版'], ['preview', '预览版']]))
    + `<div class="archive-list">${releases.map(item => `<article class="archive-row" data-filter-item data-search="${e(item.tag_name + ' ' + releaseTitle(item))}" data-year="${date(item.published_at).slice(0, 4)}" data-kind="${item.prerelease ? 'preview' : 'stable'}"><div class="archive-version"><span class="timeline-dot"></span><strong>${e(item.tag_name)}</strong><span>${item.prerelease ? '预览版' : item.tag_name === latest.tag_name ? '最新正式版' : '正式版'}</span></div><div class="archive-description"><h3><a href="./${releaseSlug(item.tag_name)}/">${e(releaseTitle(item))}</a></h3><span>${item.assets?.length || 0} 个发行文件</span></div><time datetime="${date(item.published_at)}">${date(item.published_at)}</time><a class="text-link" href="./${releaseSlug(item.tag_name)}/" aria-label="查看 ${e(item.tag_name)} 下载页面">版本详情 <span aria-hidden="true">↗</span></a></article>`).join('')}</div><p class="empty-state" id="filter-empty" hidden>没有找到符合条件的版本，试试其他关键词。</p></section>`;
}

function packageHint(name) {
  if (!/\.(exe|tar\.gz|dmg|apk)$/.test(name)) return '';
  const slim = /-slim\./.test(name);
  if (name.startsWith('whale-docker-')) return slim ? '精简包 · 更新现有容器' : '完整包 · 首次在线部署';
  return slim ? '精简包 · 复用已有运行环境' : '完整包 · 首次安装或修复运行环境';
}

function releasePage(item, latest) {
  const slug = releaseSlug(item.tag_name);
  const renderedNotes = notes(item.body);
  const assets = (item.assets || []).filter(asset => {
    try {
      const url = new URL(asset.browser_download_url);
      return url.protocol === 'https:' && url.origin === 'https://github.com' && !url.username && !url.password
        && url.pathname.startsWith(`${APP_PATH}/releases/download/${encodeURIComponent(item.tag_name)}/`)
        && Number.isSafeInteger(asset.size) && asset.size >= 0;
    } catch { return false; }
  });
  return `<a class="back-link" href="../">← 全部发行版本</a>`
    + intro(item.prerelease ? 'PREVIEW RELEASE' : 'WHALE GIRL / RELEASE', e(releaseTitle(item)), `<time datetime="${date(item.published_at)}">${date(item.published_at)}</time> · ${item.prerelease ? '预览版' : '正式版'}`)
    + (item.prerelease ? '<div class="notice">这是预览版本，可能存在不稳定行为。安装前请备份配置与数据。</div>' : item.tag_name !== latest.tag_name ? '<div class="notice">这是历史版本，可能缺少后续修复。恢复旧版前请阅读<a href="../../guide/#recovery">升级与恢复步骤</a>，并使用配套的升级前完整备份。</div>' : '')
    + `<div class="release-layout"><section class="release-notes"><p class="eyebrow">WHAT CHANGED</p><h2>完整更新说明</h2>${renderedNotes.html}</section>
      <aside class="release-downloads info-panel"><p class="eyebrow">OFFICIAL RELEASE FILES</p><h2>下载 ${e(slug)}</h2><p>选择这个版本的官方发行文件。Windows 安装包通常以 <code>-setup.exe</code> 结尾。</p>
      <div class="asset-list">${assets.length ? assets.map(asset => `<article class="asset-row"><div><h3>${e(asset.name)}</h3>${packageHint(asset.name) ? `<p>${packageHint(asset.name)}</p>` : ''}<p>${size(asset.size)}</p>${/^sha256:[a-f0-9]{64}$/i.test(asset.digest || '') ? `<p class="hash">SHA-256 <code>${e(asset.digest.slice(7))}</code></p>` : ''}</div>${link(asset.browser_download_url, '下载文件', 'button secondary')}</article>`).join('') : '<p class="empty-state">此版本未附带可下载文件，请查看原始发行页。</p>'}</div>
      <p>如提供 <code>SHA256SUMS.txt</code>，请一并下载并核对。</p><div class="stack-links">${link(`${APP}/releases/tag/${encodeURIComponent(slug)}`, '原始发行页')}${link(`${APP}/blob/main/docs/DOWNLOAD.md`, '下载与校验指南')}</div>
      <nav class="note-toc" aria-label="更新说明目录"><h3>本页目录</h3>${renderedNotes.headings.map(heading => `<a href="#${heading.id}">${e(heading.title)}</a>`).join('')}</nav></aside></div>`;
}

function pluginKind(item) { return item.Kind === 'persona' ? 'persona' : 'plugin'; }
const kinds = { persona: '人设预设', plugin: '插件' };

function atLeastVersion(value, minimum) {
  const parts = releaseVersion(String(value)).split('.');
  if (!parts.every(part => /^\d+$/.test(part))) return false;
  const floor = minimum.split('.').map(Number);
  for (let i = 0; i < Math.max(parts.length, floor.length); i += 1) {
    const difference = Number(parts[i] || 0) - (floor[i] || 0);
    if (difference) return difference > 0;
  }
  return true;
}

function validatePlugins(plugins, commit) {
  if (!Array.isArray(plugins) || !COMMIT_ID.test(commit)) throw new Error('插件市场快照无效');
  const ids = new Set();
  return plugins.map(item => {
    if (!/^[a-z][a-z0-9-]{0,79}$/.test(item.Id) || ids.has(item.Id)) throw new Error('插件 ID 无效或重复');
    ids.add(item.Id);
    if (!INDEXES.has(item.SourceIndex) || ![1, 5].includes(item.Api) || !item.Name || !item.Author
      || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.Version) || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.MinAppVersion)
      || (item.MaxAppVersion !== undefined && !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.MaxAppVersion))
      || !/^[a-f0-9]{64}$/i.test(item.Sha256)) throw new Error(`插件清单无效：${item.Id}`);
    // 兼容上界和分段范围只做展示与核对，不参与下载校验；写错不如不写，所以格式和先后顺序都要挡。
    if (item.MaxAppVersion !== undefined && !atLeastVersion(item.MaxAppVersion, item.MinAppVersion)) {
      throw new Error(`插件兼容区间无效：${item.Id}`);
    }
    if (item.AppCompatibility !== undefined) {
      const ranges = item.AppCompatibility;
      if (!Array.isArray(ranges) || ranges.length < 1 || ranges.length > 2
        || ranges.some(range => !range || ![1, 2].includes(range.appEpoch)
          || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(range.minAppVersion)
          || (range.maxAppVersion !== undefined && (!/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(range.maxAppVersion)
            || !atLeastVersion(range.maxAppVersion, range.minAppVersion))))
        || new Set(ranges.map(range => range.appEpoch)).size !== ranges.length) {
        throw new Error(`插件兼容范围无效：${item.Id}`);
      }
    }
    const persona = item.Kind === 'persona';
    if (item.SourceIndex !== (persona ? 'index-personas.json' : 'index-v5.json')
      || (item.Kind && !['plugin', 'persona'].includes(item.Kind))
      || (persona && item.Api !== 1) || (!persona && (item.Api !== 5 || !item.Level || ![1, 2, 3, 4].includes(item.Level)))) {
      throw new Error(`插件类型与目录不符：${item.Id}`);
    }
    if (item.Hooks || item.Permissions) throw new Error(`旧接口字段不能进入市场目录：${item.Id}`);
    if (item.Level === 1 && !atLeastVersion(item.MinAppVersion, '4.3.0')) throw new Error(`插件最低客户端须为 4.3.0 或以上：${item.Id}`);
    const packageName = `${item.Id}-${item.Version}.zip`;
    const validDownloads = [`https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/${packageName}`, `https://raw.githubusercontent.com/Muzi0336/WG-plugins/${commit}/packages/${packageName}`];
    if (!validDownloads.includes(item.Download)) throw new Error(`插件下载地址无效：${item.Id}`);
    return { ...item, Download: validDownloads[1] };
  });
}

function pluginCards(plugins, prefix = './') {
  return `<div class="plugin-grid" data-motion-list>${plugins.map((item, index) => `<article class="plugin-card" data-filter-item data-order="${index}" data-name="${e(item.Name)}" data-author="${e(item.Author)}" data-kind="${pluginKind(item)}" data-search="${e([item.Name, item.Id, item.Author, item.Description].join(' '))}"><div class="card-top"><span class="plugin-emblem" aria-hidden="true">${pluginKind(item) === 'persona' ? 'P' : 'W'}<i></i></span><span class="tag">${kinds[pluginKind(item)]}</span><span class="plugin-api">等级 ${e(String(item.Level ?? "-"))}</span></div><h${prefix === './' ? '2' : '3'}><a href="${prefix}${item.Id}/">${e(item.Name)}</a></h${prefix === './' ? '2' : '3'}><p class="plugin-id">${e(item.Id)}</p><p class="plugin-description">${e(item.Description)}</p><dl class="plugin-meta"><div><dt>作者</dt><dd>${e(item.Author)}</dd></div><div><dt>版本</dt><dd>${e(item.Version)}</dd></div><div><dt>${item.MaxAppVersion ? '兼容客户端' : '最低客户端'}</dt><dd>${e(item.MaxAppVersion ? `${item.MinAppVersion} – ${item.MaxAppVersion}` : item.MinAppVersion)}</dd></div></dl><a class="text-link" href="${prefix}${item.Id}/">了解与下载 <span aria-hidden="true">↗</span></a></article>`).join('')}</div>`;
}

function pluginAuthorEntry() {
  const command = 'npx skills add Muzi0336/WG-plugins --skill whale-plugin-author --agent codex --global';
  return `<section id="author-skill" class="page-section author-skill" aria-labelledby="author-skill-title">
    <div><h2 id="author-skill-title">让 AI 帮你制作插件。</h2><p>给编码 AI 安装官方 whale-plugin-author，从模板开始，完成插件构建、测试与打包。</p>
    <p>Skill 安装到编码 AI，不是安装到鲸鲸的插件；不会自动启用插件或发送消息。</p>
    <div class="inline-links">${link('https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author', '查看官方 Skill')}${link(`${APP}/blob/main/docs/插件作者入门.md`, '阅读作者入门')}</div></div>
    <div class="author-skill-start"><h3>一条命令安装到 Codex</h3>
    <pre id="author-skill-command"><code>${command.split(' ').map(token => `<span>${e(token)}</span>`).join(' ')}</code></pre>
    <button type="button" class="button secondary" data-copy-prompt="author-skill-command" hidden>复制安装命令</button>
    <p>需要 Node.js 22.20.0+ 和 Git；已有同名 Skill 请先备份。</p>
    <p class="copy-status" data-copy-status role="status" aria-live="polite"></p></div>
  </section><script src="../author-skill.js" defer></script>`;
}

function pluginsPage(plugins, data) {
  const categories = [['', '全部插件'], ...Object.entries(kinds)];
  return intro('DISCOVER / COMMUNITY PLUGINS', '给鲸鲸，更多可能。', '人设、工具与消息扩展。找到适合自己的那一款，在桌面客户端中安装与管理。')
    + pluginAuthorEntry()
    + `<div class="catalog-layout"><aside class="catalog-sidebar"><p class="eyebrow">EXPLORE</p><h2>插件市场 <span>${plugins.length}</span></h2><div class="category-choices">${categories.map(([key, label]) => `<button type="button" data-kind-choice="${key}" aria-pressed="${key === ''}"><span>${label}</span><span>${key ? plugins.filter(item => pluginKind(item) === key).length : plugins.length}</span></button>`).join('')}</div><div class="sidebar-note"><span class="live-dot"></span> 同一来源快照<p>版本、作者与下载包均可追溯；收录不等于安全保证。</p></div>${link(`${MARKET}/blob/main/README.md`, '提交你的插件')}</aside><section class="catalog-content" aria-label="插件目录">`
    + searchFilters('搜索插件', '名称、用途、作者或插件 ID', selectFilter('插件类型', 'kind', Object.entries(kinds)) + '<label>排序<select data-sort><option value="catalog">目录顺序</option><option value="name">名称 A–Z</option><option value="author">作者 A–Z</option></select></label>')
    + (plugins.length ? pluginCards(plugins) : '<p class="empty-state">暂时没有已收录插件，欢迎提交你的作品。</p>')
    + '<p class="empty-state" id="filter-empty" hidden>没有找到符合条件的插件，试试其他关键词或类型。</p></section></div>'
    + `<section class="page-section split-panel"><div><p class="eyebrow">HOW IT WORKS</p><h2>先看清，再安装。</h2><ol class="steps"><li>打开插件详情，核对功能、权限和所需客户端版本。</li><li>在鲸鲸桌面启动器的「插件市场」安装；也可下载 ZIP，选择「从本地安装」。</li><li>在插件卡片中启用，并在「设置」内配置和使用。安装不等于授权。</li></ol></div><div class="info-panel"><h3>你的创意，也可以在这里。</h3><p>人设 ZIP 可以直接分享，无需 GitHub 账号。公开投稿通过市场仓库提交；没有账号也可请协作者代交。</p>${link(`${MARKET}/blob/main/README.md`, '阅读投稿指南')}${link(`${MARKET}/pulls`, '前往市场仓库')}</div></section>`
    + `<section class="page-section prose"><h2>收录不是安全保证。</h2><p>市场会尽量记录来源并检查安装包，但校验、模拟测试和数字签名都不代表无毒保证，也不是现实实名认证。安装前请核对作者、源码、权限、版本和对应版本的检测报告，备份数据并谨慎启用。</p><p>启动器会核对市场目录、下载地址、安装包摘要和包内清单，官方徽标另按随启动器发布的审核摘要匹配。数字签名功能用于继续加强来源与完整性验证，是否对某个版本启用，以启动器实际提示为准。签名、摘要和自动检查只能说明文件是否一致、流程是否跑过，不能证明插件行为无害或作者身份真实。</p><p>功能插件分为 1–4 级，清单格式为 <code>whale-plugin/1</code>。1–3 级在独立子进程中运行受限 Wasm，只能通过 <code>whale_plugin</code>（兼容别名 <code>whale</code>）的字节接口读写 JSON，没有文件、网络、进程或宿主调用权限；2 级可用于只读 Agent 工具，3 级声明聊天类扩展点或申请读取聊天内容时需单独确认聊天数据访问。4 级 Node 插件以当前系统用户权限运行，可读写文件、访问网络或启动进程，不是沙箱；清单中的宿主调用与数据访问只约束经宿主 SDK 发起的调用及宿主提供的数据。启用前需开启「插件、人设与主题」总开关（默认关闭），并按等级逐项确认权限，4 级必须确认「授予完整系统权限」；停用即撤销授权，更新后需重新启用并重新确认权限；已经产生的外部操作不会因此撤回。未写最高版本的插件在同一契约代次内跟随最新客户端；超出清单版本或代次范围后不会被加载或运行。</p><div class="inline-links">${link(`${MARKET}/tree/${data.sourceCommit}`, '查看本次目录快照')}${link(`${MARKET}/actions`, '检测记录')}${link(`${APP}/blob/main/docs/插件免责声明.md`, '第三方插件风险说明')}${link(`${APP}/blob/main/docs/插件作者入门.md`, '插件作者入门与 whale-plugin/1 协议速查')}${link(`${APP}/blob/main/docs/插件市场规范.md`, '插件市场规范')}</div><p>目录同步时间：${date(data.fetchedAt)}</p></section>`;
}

function pluginDetail(item, data) {
  const kind = pluginKind(item);
  const activation = kind === 'persona' ? '启用后，在插件卡片「设置」预览人设，并确认应用。'
    : '启用时按等级确认授权；停用即撤销授权，更新后需重新启用。';
  const fields = [
    ['ID', item.Id], ['作者', item.Author], ['版本', item.Version], ['类型', kinds[kind]],
    ['等级', `${item.Level ?? '-'} 级`],
    ['兼容客户端', item.MaxAppVersion ? `${item.MinAppVersion} – ${item.MaxAppVersion}` : `${item.MinAppVersion} 及以上`],
    ['许可证', item.License || '目录未声明'],
  ];
  return '<a class="back-link" href="../">← 浏览全部插件</a>'
    + intro(kinds[kind], e(item.Name), e(item.Description))
    + (kind === 'plugin' && item.Level === 4 ? `<div class="notice"><strong>4 级插件拥有完整系统权限。</strong>只启用信任的作者；停用或卸载不能撤销已经完成的操作。${atLeastVersion(data.latest.tag_name, item.MinAppVersion) ? '' : '所需客户端功能尚未正式发布，当前仅供开发测试；以 GitHub Releases 实际版本为准。'}</div>` : '')
    + `<div class="detail-grid"><div>
      <section class="info-panel"><h2>安装与使用</h2><ol class="steps">
        <li>核对客户端构建支持此插件所需的 API 与权限；最低声明版本是 ${e(item.MinAppVersion)}${item.MaxAppVersion ? `，最高声明版本是 ${e(item.MaxAppVersion)}` : ''}。</li>
        <li>下载 ZIP，在鲸鲸「插件市场 → 从本地安装」选择文件，不需要解压。</li>
        <li>${activation}</li></ol>${link(item.Download, '下载插件 ZIP', 'button')}
        <p class="notice">网页仅提供浏览和下载，不会连接你的本机程序。功能插件须核对具体客户端构建；开发版能力不等于旧客户端已支持。</p>
      </section>
      <section class="page-section"><h2>权限与数据</h2>
        ${kind === 'plugin' ? `<p>${e(item.Level ?? '-')} 级插件：${{ 1: '受限 Wasm 整数工具', 2: '受限 Wasm 文本工具（可用于只读 Agent 工具）', 3: '受限 Wasm 回复草稿（可申请聊天数据访问）', 4: 'Node.js 完整系统权限（不是沙箱）' }[item.Level] || '按清单声明'}</p>` : ''}
        ${item.DataAccess?.length ? `<h3>数据访问</h3><ul>${item.DataAccess.map(name => `<li><code>${e(name)}</code></li>`).join('')}</ul>` : ''}
        ${item.Calls?.length ? `<h3>宿主调用</h3><ul>${item.Calls.map(name => `<li><code>${e(name)}</code></li>`).join('')}</ul>` : ''}
      </section>
      <section class="page-section"><h2>版本记录</h2><p>${e(item.Version)} · 当前目录收录版本</p>
        <p>当前展示市场收录的版本，更多源码与变更请查看市场仓库。</p>${link(`${MARKET}/commits/main/plugins/${item.Id}`, '源码与变更历史')}
      </section>
    </div><aside class="info-panel metadata-panel"><h2>插件信息</h2>
      <dl class="plugin-meta">${fields.map(([label, value]) => `<div><dt>${e(label)}</dt><dd>${e(value)}</dd></div>`).join('')}</dl>
      <h3>包校验值</h3><p class="hash"><code>${e(item.Sha256)}</code></p>
      <div class="stack-links">${link(`${MARKET}/tree/${data.sourceCommit}/plugins/${item.Id}`, '查看源码')}${link(`${MARKET}/blob/${data.sourceCommit}/${item.SourceIndex}`, '目录原文')}${link(`${MARKET}/actions`, '检测记录')}${link(`${MARKET}/issues`, '反馈问题')}</div>
      <p>SHA-256 用于核对文件，不代表安全保证。检测结果请以对应版本的市场 Actions 报告为准。</p>
    </aside></div>`;
}

function validDay(value) {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value)
    && Number.isFinite(Date.parse(value)) && new Date(value).toISOString().slice(0, 10) === value;
}
function validateTips(tips) {
  if (!tips || !Array.isArray(tips.entries) || (tips.updatedAt !== null && !validDay(tips.updatedAt))
    || (tips.entries.length && !tips.updatedAt) || Object.keys(tips).some(key => !['updatedAt', 'entries'].includes(key))) throw new Error('打赏公示日期或记录无效');
  const ids = new Set();
  for (const item of tips.entries) {
    if (!/^tip-[a-z0-9-]+$/.test(item.id) || ids.has(item.id) || !validDay(item.date) || item.date > tips.updatedAt
      || typeof item.consent !== 'boolean') throw new Error('打赏公示记录 ID 或日期无效');
    ids.add(item.id);
    if (!Number.isSafeInteger(item.amountMinor) || item.amountMinor <= 0 || item.currency !== 'CNY') throw new Error('打赏金额须为人民币整数分');
    if (item.consent !== true && (item.name || item.message)) throw new Error('未获同意的记录必须匿名且不含留言');
    const allowed = new Set(['id', 'date', 'amountMinor', 'currency', 'name', 'message', 'consent', 'channel']);
    if (Object.keys(item).some(key => !allowed.has(key))) throw new Error('打赏公示含非公开字段');
    if (item.channel !== undefined && !/^[a-z][a-z0-9-]{0,63}$/.test(item.channel)) throw new Error('打赏公示渠道标识无效');
    if ((item.name && typeof item.name !== 'string') || (item.message && typeof item.message !== 'string')) throw new Error('打赏公示名称或留言格式无效');
  }
  if (!Number.isSafeInteger(tips.entries.reduce((sum, item) => sum + item.amountMinor, 0))) throw new Error('打赏金额汇总超出范围');
  return tips;
}

function supportPage(support) {
  const channels = support.channels.filter(channel => channel.enabled);
  const channelCards = channels.map((channel, index) => `<article class="support-channel" data-channel="${e(channel.id)}"><div class="channel-heading"><span class="channel-mark" aria-hidden="true">${String(index + 1).padStart(2, '0')}</span><span class="tag">${channel.type === 'qrcode' ? '扫码支持' : '平台支持'}</span></div><h2>${e(channel.name)}</h2><p>${e(channel.description)}</p>${channel.type === 'link' ? link(channel.url, channel.button, 'button') : `<details class="qr-details"><summary class="button secondary">${e(channel.button)} <span aria-hidden="true">＋</span></summary><div class="qr-content"><img src="../${e(channel.image)}" alt="${e(channel.name)}收款二维码" width="240" height="240" loading="lazy">${channel.url ? link(channel.url, '打开支持页面') : ''}</div></details>`}${channel.instructions ? `<p class="channel-instructions">${e(channel.instructions)}</p>` : ''}</article>`).join('');
  return intro('SUPPORT / THE PEOPLE BEHIND IT', e(support.title), e(support.lead))
    + `<div class="support-layout"><section class="support-story"><p class="eyebrow">A LITTLE SUPPORT. A LONGER STORY.</p><h2>谢谢你，<br>让创作继续。</h2><p>${e(support.message)}</p><div class="support-whale" aria-hidden="true"><span class="support-orbit"></span><img src="../whale.svg" alt="" width="640" height="420"><i></i><i></i></div><div class="support-story-bottom"><span class="tag">团队创作打赏</span><a class="text-link" href="./transparency/">查看打赏公示 <span aria-hidden="true">↗</span></a></div></section><section class="support-methods" aria-labelledby="support-methods-heading"><div class="section-heading"><div><p class="eyebrow">CHOOSE YOUR WAY</p><h2 id="support-methods-heading">用你喜欢的方式。</h2></div><span class="section-count">${channels.length} 个已开放渠道</span></div><div class="support-channels">${channelCards || '<p class="empty-state">暂未开放打赏渠道。反馈、测试和创作，也是一种支持。</p>'}</div><div class="support-assurance"><span class="live-dot"></span><p>官网不保存支付凭据，不会自动确认到账。请核对对应渠道的收款信息。</p></div></section></div>`
    + `<section class="page-section"><div class="section-heading"><div><p class="eyebrow">GIVE TIME. SHARE IDEAS.</p><h2>支持，不止一种方式。</h2></div><p>你的时间、经验与创意，同样珍贵。</p></div><div class="contribution-grid">${support.contributions.map((item, index) => `<article class="contribution-card"><span class="contribution-number">0${index + 1}</span><h3>${e(item.title)}</h3><p>${e(item.description)}</p>${item.url.startsWith('https:') ? link(item.url, item.button) : `<a class="text-link" href="../${e(item.url)}">${e(item.button)} <span aria-hidden="true">↗</span></a>`}</article>`).join('')}</div></section>`
    + `<section class="page-section faq-layout"><div><p class="eyebrow">BEFORE YOU SUPPORT</p><h2>关于这份支持</h2><p>量力而行，心意就很好。</p></div><div class="prose">${support.faq.map(item => `<details><summary>${e(item.question)}<span aria-hidden="true">＋</span></summary><p>${e(item.answer)}</p></details>`).join('')}</div></section>`;
}

function tipsPage(tips, support, supporters) {
  const publicCount = supporters?.names.length
    ? `<p>${supporters.names.length} 位公开支持者</p>`
    : '';
  const header = '<a class="back-link" href="../">← 支持我们</a>'
    + intro('TRANSPARENCY / EVERY KINDNESS', '打赏公示', '感谢每一位支持鲸鲸的朋友。')
    + '<section class="supporters" id="public-supporters" aria-labelledby="public-supporters-title">'
    + '<div class="supporters-heading"><div><h2 id="public-supporters-title">爱发电公开支持者</h2>'
    + publicCount + '</div>'
    + link('https://ifdian.net/a/Banan1ce?tab=sponsor', '爱发电公开榜单', 'text-link')
    + '</div>' + supporterList(supporters) + '</section>';

  if (!tips.entries.length) {
    return header + '<p class="empty-state">逐笔打赏明细待核对后公布。</p>';
  }

  const rows = [...tips.entries].sort((a, b) => b.date.localeCompare(a.date) || a.id.localeCompare(b.id));
  const years = [...new Set(rows.map(item => item.date.slice(0, 4)))];
  const months = Array.from({ length: 12 }, (_, i) => [String(i + 1).padStart(2, '0'), `${i + 1} 月`]);
  const total = rows.reduce((sum, item) => sum + item.amountMinor, 0);
  const money = value => new Intl.NumberFormat('zh-CN', { style: 'currency', currency: 'CNY' }).format(value / 100);
  const publishedRows = rows.map(item => `<tr data-filter-item data-year="${item.date.slice(0, 4)}" data-month="${item.date.slice(5, 7)}" data-channel="${e(item.channel)}" data-search="${e((item.name || '匿名支持者') + ' ' + (item.message || ''))}" data-amount="${item.amountMinor}"><td><time datetime="${item.date}">${item.date}</time></td><td>${e(item.name || '匿名支持者')}</td><td>${e(support.channels.find(channel => channel.id === item.channel).name)}</td><td class="number-cell">${money(item.amountMinor)}</td><td>${e(item.message || '—')}</td></tr>`).join('');
  return header
    + '<h2 class="section-title">已核对的打赏明细</h2>'
    + `<div class="stats-grid"><div><span>已公示金额</span><strong>${money(total)}</strong></div><div><span>已公示记录</span><strong>${rows.length} 笔</strong></div><div><span>明细更新日期</span><strong>${e(tips.updatedAt)}</strong></div></div>`
    + searchFilters('查找支持者', '公开昵称或留言', selectFilter('年份', 'year', years.map(year => [year, year])) + selectFilter('月份', 'month', months) + selectFilter('渠道', 'channel', support.channels.map(channel => [channel.id, channel.name])))
    + `<p>当前筛选合计 <strong id="filtered-amount">${money(total)}</strong></p>`
    + `<div class="table-scroll" role="region" aria-label="打赏记录表，可横向滚动" tabindex="0"><table class="tips-table"><caption>团队创作打赏记录（人民币）</caption><thead><tr><th scope="col">日期</th><th scope="col">支持者</th><th scope="col">渠道</th><th scope="col" class="number-cell">打赏金额</th><th scope="col">留言</th></tr></thead><tbody>${publishedRows}</tbody></table></div><p id="filter-empty" class="empty-state" hidden>没有找到符合条件的打赏记录。</p><section class="ledger-footer"><div><h2>公示与隐私</h2><p>逐笔记录中的昵称和留言仅经同意后公开。需要更正或匿名时，请联系团队。</p></div><div><p>公示金额按各渠道的打赏记录统计，未扣除手续费。</p>${link(support.contactUrl, '联系团队')}</div></section>`;
}

function teamPage(team) {
  return intro('TEAM / BUILT WITH CARE', '一起，让鲸鲸慢慢长大。', '不同的分工，同一个心愿：让陪伴更自然，让使用更自在。')
    + `<section aria-labelledby="team-heading"><h2 class="section-title" id="team-heading">团队成员</h2>${teamCards(team, '../')}</section>`
    + `<section class="page-section" aria-labelledby="thanks-heading"><p class="eyebrow">WITH THANKS</p><h2 id="thanks-heading">致谢与贡献者</h2><div class="credits-grid">${team.contributors.map(member => `<article class="credit-card"><img class="person-avatar" src="../images/team/${e(member.login)}.png" alt="" width="64" height="64" loading="lazy"><h3>${e(member.login)}</h3><p>${e(member.contribution)}</p>${link(`https://github.com/${member.login}`, 'GitHub')}</article>`).join('')}<article class="credit-card"><h3>上善无形</h3><p>图标原创角色作者，本项目图标为二创作品。</p>${link(`${APP}/blob/main/docs/NOTICE.md`, '素材署名与使用说明')}</article><article class="credit-card"><h3>上游开源项目</h3><p>感谢 wechatauto-replica、wxauto 及项目使用的开源工具。</p>${link(`${APP}#acknowledgements`, '查看完整致谢')}</article></div><p class="thanks-line">${e(team.thanks)}</p></section>`;
}

function supporterList(snapshot) {
  if (!snapshot) return '<p class="supporters-note">名单暂未同步，可前往爱发电查看公开榜单。</p>';
  const { syncedAt, names } = snapshot;
  const time = new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai', dateStyle: 'medium', timeStyle: 'short', hourCycle: 'h23',
  }).format(new Date(syncedAt));
  const list = names.length
    ? `<ol aria-label="爱发电支持者，按最近一次发电从早到晚排列">${names.map(name => `<li>${e(name)}</li>`).join('')}</ol>`
    : '<p class="supporters-note">当前没有公开的支持者名单。</p>';
  return list + `<p class="supporters-note">最近同步于 <time datetime="${e(syncedAt)}">${e(time)}</time>（北京时间）</p>`;
}

function buildSite({ root = path.resolve(__dirname, '..'), output, data, tips: suppliedTips, support: suppliedSupport }) {
  const site = path.join(root, 'website');
  const target = path.resolve(output);
  if (target === root || target === site || root.startsWith(target + path.sep) || target.startsWith(site + path.sep)) throw new Error('官网输出目录不能覆盖源码');
  if (!isRelease(data.latest) || data.latest.prerelease || !Array.isArray(data.releases) || !Number.isFinite(Date.parse(data.fetchedAt))) throw new Error('官网发行数据无效');
  const tags = new Set();
  const releases = [data.latest, ...data.releases].filter(isRelease).filter(item => {
    releaseSlug(item.tag_name);
    if (tags.has(item.tag_name)) return false;
    tags.add(item.tag_name); return true;
  }).sort((a, b) => Date.parse(b.published_at) - Date.parse(a.published_at));
  const feeds = require('./platform-releases').platformFeeds(releases);
  const windows = releases.find(item => item.tag_name === feeds.windows.tag);
  if (windows) data = { ...data, latest: windows };
  const plugins = validatePlugins(data.plugins, data.sourceCommit);
  const supporters = data.supporters ? validateSnapshot(data.supporters) : null;
  const support = validateSupport(suppliedSupport || JSON.parse(fs.readFileSync(path.join(site, 'content/support.json'), 'utf8')), site);
  const rawTips = validateTips(suppliedTips || JSON.parse(fs.readFileSync(path.join(site, 'content/tips.json'), 'utf8')));
  const tips = { ...rawTips, entries: rawTips.entries.map(item => ({ ...item, channel: item.channel || support.defaultChannel })) };
  if (tips.entries.some(item => !support.channels.some(channel => channel.id === item.channel))) throw new Error('公示记录使用了未登记的支持渠道');
  const team = JSON.parse(fs.readFileSync(path.join(site, 'content/team.json'), 'utf8'));
  for (const member of team.members) {
    if (!/^[a-z0-9-]+$/i.test(member.login)) throw new Error('官网成员账号无效');
    const file = path.join(site, 'images/team', member.login + '.webp');
    if (fs.existsSync(file)) member.avatarWebp = fs.readFileSync(file, 'base64');
  }
  let home = render(fs.readFileSync(path.join(site, 'index.html'), 'utf8'), data.latest, releases, { localLinks: true });
  const preview = fs.readFileSync(path.join(site, 'images/whale-summer-preview.jpg'), 'base64');
  home = home.replace('class="hero-art seaside"', `class="hero-art seaside" style="--seaside-preview:url(data:image/jpeg;base64,${preview})"`);
  const fill = (name, content) => {
    const slot = new RegExp(`<!-- hub:${name} -->[\\s\\S]*?<!-- /hub:${name} -->`);
    if (!slot.test(home)) throw new Error(`官网模板缺少内容槽：${name}`);
    home = home.replace(slot, () => content);
  };
  fill('stars', Number.isSafeInteger(data.stars) && data.stars >= 0 ? `<span class="star-count">${data.stars}</span>` : '');
  fill('team', teamCards(team, './', true));
  fill('supporters', supporterList(supporters));
  fill('plugins', plugins.length ? pluginCards(plugins.slice(0, 3), './plugins/') : '<p>社区创作正在生长，欢迎提交你的插件。</p>');
  fill('thanks', `<p class="thanks-line wrap">${e(team.thanks)}</p>`);
  fill('overview', `<div class="overview-grid"><a href="./downloads/"><span>最新正式版</span><strong>${e(data.latest.tag_name)}</strong><span>下载与完整更新 ↗</span></a><a href="./plugins/"><span>社区插件</span><strong>${plugins.length}<em> 个</em></strong><span>发现新的可能 ↗</span></a><a href="./team/"><span>一起创造</span><strong>${team.members.length}<em> 位成员</em></strong><span>认识开发团队 ↗</span></a><a href="./support/"><span>持续的创作</span><strong>与你一起</strong><span>支持团队 ↗</span></a></div>`);
  fs.mkdirSync(target, { recursive: true });
  fs.cpSync(site, target, { recursive: true });
  function write(route, title, description, content, current) {
    const folder = path.join(target, route);
    fs.mkdirSync(folder, { recursive: true });
    fs.writeFileSync(path.join(folder, 'index.html'), layout(route, title, description, content, current));
  }
  fs.mkdirSync(path.join(target, 'updates'), { recursive: true });
  feeds['linux-desktop'] = require('./platform-releases').platformFeeds(releases, { desktop: true }).linux;
  for (const [key, feed] of Object.entries(feeds)) {
    fs.writeFileSync(path.join(target, 'updates', key + '.json'), JSON.stringify(feed));
  }
  fs.writeFileSync(path.join(target, 'index.html'), home);
  if (supporters) fs.writeFileSync(path.join(target, SNAPSHOT_FILE), JSON.stringify(supporters) + '\n');
  else fs.rmSync(path.join(target, SNAPSHOT_FILE), { force: true });
  write('downloads/', '下载中心与历史版本', '鲸鲸 Windows 正式版、安卓测试版与历史安装文件。', downloads(releases, data.latest), 'downloads/');
  for (const item of releases) write(`downloads/${releaseSlug(item.tag_name)}/`, releaseTitle(item), '查看这个版本的更新说明与官方发行文件。', releasePage(item, Object.values(feeds).some(feed => feed.tag === item.tag_name) ? item : data.latest), 'downloads/');
  write('guide/', '使用教程', '安装鲸鲸、配置模型、接入微信、测试第一条回复并设置手机远程控制。', guidePage(), 'guide/');
  write('plugins/', '插件市场', '浏览鲸鲸社区插件，了解来源、权限与兼容范围。', pluginsPage(plugins, data), 'plugins/');
  for (const item of plugins) write(`plugins/${item.Id}/`, item.Name, item.Description, pluginDetail(item, data), 'plugins/');
  write('support/', '支持团队创作', support.lead, supportPage(support), 'support/');
  write('support/transparency/', '打赏公示', '查看鲸鲸的爱发电公开支持者与已核对的打赏记录。', tipsPage(tips, support, supporters), 'support/');
  write('team/', '团队成员与致谢', '认识鲸鲸背后的三位开发者与贡献者。', teamPage(team), 'team/');
  const routes = ['', 'downloads/', 'guide/', 'plugins/', 'support/', 'support/transparency/', 'team/', ...releases.map(item => `downloads/${releaseSlug(item.tag_name)}/`), ...plugins.map(item => `plugins/${item.Id}/`)];
  fs.writeFileSync(path.join(target, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${routes.map(route => `<url><loc>${e(ORIGIN + route)}</loc></url>`).join('')}</urlset>\n`);
  fs.writeFileSync(path.join(target, 'robots.txt'), `User-agent: *\nAllow: /\nSitemap: ${ORIGIN}sitemap.xml\n`);
  return { releases: releases.length, plugins: plugins.length, pages: routes.length };
}

if (require.main === module) {
  const [input, output] = process.argv.slice(2);
  if (!input || !output) throw new Error('用法：node scripts/build-website.js <数据 JSON> <输出目录>');
  try { console.log(buildSite({ output, data: JSON.parse(fs.readFileSync(input, 'utf8')) })); }
  catch (error) { console.error(describeError(error)); process.exitCode = 1; }
}

module.exports = { buildSite, validateTips };
