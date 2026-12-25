# Whale Girl 主题官网

独立静态官网。零第三方运行依赖，使用 Node 脚本在部署时生成多页面，不连接本机程序。版本与插件目录使用真实来源，不手写版本号或编造市场条目。发行记录与插件目录由部署生成，避免浏览器重复分页请求。

## AI 插件创作入口

插件市场列表前展示官方 `whale-plugin-author`、安装与制作提示词和作者入门链接。正式源为 `Muzi0336/WG-plugins` 仓库的 `scripts/skills/whale-plugin-author`，当前作者 Skill 1.4.0 覆盖功能插件、Schema 1 主题与表情资源包（具体以安装后的 `SKILL.md` 版本为准）；官网不复制维护 skill，不在浏览器执行下载安装。入口文案与安装命令以 `scripts/build-website.js` 的 `pluginAuthorEntry()` 为准，作者入门链接指向仓库 `docs/插件作者入门.md`。`author-skill.js` 只增强复制，拒绝剪贴板权限时选中原文并提示手动复制；没有 JavaScript 仍可阅读。入口不计入插件数量或筛选结果。

## 修改指南

- `index.html`：首页宣传、更新报告弹窗、最近版本、团队与市场预览。
- `pages.css`：所有信息页的桌面优先网格、平板／手机折叠与组件响应状态。
- `polish.css`：全站暗色对比度、信息页共享品牌标识与状态动效令牌；见下方主题和动效规范。
- `site.js`：所有页面共用的主题和导航；筛选、目录排序与列表重排渐进增强，无 JavaScript 时信息与链接仍可阅读。
- `site-motion.js`：所有页面共用的海流背景、入场／离场、可打断的状态过渡、指针／按压反馈、筛选重排、站内导航、主题切换、展开／收起、暂停与系统减少动态效果；首页叙事同步公共开关。
- `content/support.json`：支持页文案、链接／二维码渠道、排序、启停、常见问题与非资金贡献方式。新增渠道只改配置和上传图片，不改页面生成脚本。
- `content/team.json`：经团队确认的成员职责、寄语与致谢名单。
- `content/tips.json`：人工核对后的公开打赏记录，禁止放入支付原始导出或未经同意的昵称与留言。
- `style.css`：响应式布局、明暗主题 token、动效；支持系统减少动态效果设置。
- `theme.js`：首屏主题初始化；优先本地选择，否则跟随系统。
- `app.js`：仅首页使用的报告弹窗、进入视口与叙事动效。
- `motion.js`：连续滚动叙事的进度计算与可逆过渡。
- `whale.svg`：首页原创矢量鲸鱼视觉。
- `images/`：网页用图片副本，原图保留在仓库原位置，不要反向覆盖原图。
- `fonts/`：本地 Noto Sans SC（思源黑体体系）400 / 500 / 600 字重及 OFL 许可。字体按当前页面文案和 ASCII 字符子集化；新增中文文案时需重新生成子集，否则新增字会使用系统后备字体。

- `scripts/fetch-website-data.js` 完整分页读取 GitHub Releases，并固定插件市场仓库 `Muzi0336/WG-plugins` 的 `main` 一个 commit，读取 `index-v5.json`（功能插件，条目为 `manifest` + `package` 嵌套结构）与 `index-personas.json`（人设预设）。仅当 `index-v5.json` 返回 404（市场尚未发布该目录）时允许以空功能插件目录继续发布人设；`index-v5.json` 的其他请求失败、格式损坏或 `manifest`/`package` 不完整都会终止部署，不把失败当作空市场发布。
- `scripts/build-website.js` 生成 `downloads/`、每版详情、`plugins/`（功能插件与人设预设目录）、每插件详情、`support/`、`support/transparency/` 与 `team/`，同时生成 sitemap 和 robots。首页版本区沿用 `scripts/render-website-releases.js`。
- 下载历史只包含真实 Release，草稿不可见，预览版明确标注。旧版页面不能链接 `releases/latest`；只展示该版实际存在的资产、大小与 GitHub 提供的 SHA-256（如有）。目录条目中的 ZIP 下载地址固定到本次目录快照 commit。
- 插件市场以当前 Flutter 启动器的统一协议为准，规则见仓库 `docs/插件市场规范.md`、`docs/插件作者入门.md`、`docs/主题.md` 与 `docs/表情包制作与分享.md`。功能插件使用 `whale-plugin/1` 清单，分为 1–4 级：1–3 级在独立子进程中运行受限 Wasm，只能通过 `whale_plugin`（兼容别名 `whale`）的字节接口读写 JSON，没有文件、网络、进程或宿主调用权限；2 级可用于只读 Agent 工具；3 级声明聊天类扩展点或申请读取聊天内容时需单独确认聊天数据访问；4 级 Node 以当前系统用户权限运行，可读写文件、访问网络或启动进程，不是沙箱，清单中的 `calls` 与 `dataAccess` 只约束经宿主 SDK 发起的调用及宿主提供的数据。
- 授权与开关：功能插件、人设包和主题共用「插件、人设与主题」总开关（默认关闭）；表情资源包使用独立的「表情包」总开关。安装只保存文件，不等于授权或启用；启用前需开启对应总开关并按等级逐项确认权限，4 级必须确认「授予完整系统权限」。更新同一插件通常保留设置与数据目录，但需要重新启用并重新确认权限；停用即撤销授权，已产生的外部操作不会因此撤回。
- 主题与资源包：Flutter 启动器支持 Schema 1 主题（`whale-plugin/1` 清单加 `kind: "theme"`，入口为 `theme.json`，通过 `type` 区分纯配色 `light`、局部 HTML `partial` 和完整 HTML `full`；HTML 脚本按声明的权限在宿主原生确认后读写，完整界面仍保留原生窗口与异常恢复入口）和纯数据的表情资源包（`whale-sticker-pack/1`，没有插件等级和代码入口）。按 `docs/主题.md` 的当前限制，正式市场尚未部署本轮 Schema 1 扩展并上架主题，在线安装、在线更新与失败恢复尚未按正式市场流程验收，主题的本地安装、更新与恢复上一版可用。
- 兼容范围：清单 `minAppVersion` 声明最低客户端；未写 `maxAppVersion` 表示在同一契约代次内跟随最新客户端；需要限制时用 `maxAppVersion` 或 `appCompatibility` 按 `appEpoch` 分段（当前 4.x 宿主为契约代次 1），超出清单版本或代次范围后不会被加载或运行。目录条目带 `MaxAppVersion` 时官网卡片和详情页展示兼容区间；`AppCompatibility` 目前只做校验并随抓取数据保留，页面仅展示声明的最高版本。4 级插件详情页在所需客户端能力高于当前最新正式版时显示开发测试提示，不把开发中的能力冒充正式发行。
- 官网抓取范围与审核说明：当前静态插件市场只读取 `index-v5.json` 中的功能插件与 `index-personas.json` 中的人设预设，尚未展示主题或表情资源包目录；`scripts/build-website.js` 的功能插件只接受 `Api: 5`、`Level: 1–4`，人设只接受 `Api: 1`，并拒绝 `Hooks`、`Permissions` 等旧接口字段。页面说明数字签名、摘要校验与模拟测试不构成无毒或实名保证，签名是否对某版本启用及具体检测结果以启动器提示、插件详情与市场 Actions 为准。
- GitHub Pages 使用 `.github/workflows/pages.yml` 自动生成与部署。保留正式发行事件触发、每日刷新和手动触发；插件市场更新最迟在下一次官网刷新同步。首页和打赏公示页共用爱发电公开榜单的昵称和同步时间，请求失败时沿用上次成功发布的快照。打赏公示页有经人工核对的逐笔记录时才显示金额、统计和筛选表格。直接打开源码 `index.html` 不等于完整生成后的官网。
- Pages 上传与部署使用包含 run ID 和 attempt 的同一产物名；`scripts/wait-pages-artifact.js` 在上传后最多查询 12 次，确认元数据可见且没有重名后才部署，避免重跑污染。查询失败、过期、重名或等待超时均终止，不删除其他运行的产物。

### 本地预览

在仓库根目录执行，输出使用独立临时目录或被忽略的 `artifacts/`，不要覆盖 `website/`：

```powershell
node scripts/fetch-website-data.js artifacts/website-data.json
node scripts/build-website.js artifacts/website-data.json artifacts/website-preview
python -m http.server 8099 --directory artifacts/website-preview --bind 127.0.0.1
```

打开 `http://127.0.0.1:8099`。公开 GitHub API 有限流，需要时在环境中设置 `GH_TOKEN`，不要写进文件。只更新官网无需重发启动器 EXE。

本机若出现 `UNABLE_TO_VERIFY_LEAF_SIGNATURE` 且组织证书已安装到系统信任库，可在支持该选项的 Node 上使用 `node --use-system-ca scripts/fetch-website-data.js ...`；不要关闭 TLS 校验。

新文案的字体补集使用 `scripts/subset-website-fonts.py`：在已有 Python/fontTools 的开发环境中，以 Google Fonts 官方 `ofl/notosanssc/NotoSansSC[wght].ttf` 为源字体、生成后的站点为字集来源。保留旧字集，分别输出 400/500/600 字重；字体许可仍为 `fonts/OFL.txt`。该工具不参与客户端运行，也不在 CI 自动下载字体。

真实浏览器验收可使用已安装的 Chrome/Edge，无 npm 测试依赖：

```powershell
node scripts/verify-website.js artifacts/website-preview "C:\Program Files\Google\Chrome\Application\chrome.exe"
```

检查 375 / 768 / 1024 / 1440 / 1920 五种宽度的横向溢出、图片、筛选、分类、排序、菜单、主题、站内导航及返回。1440×900 还会断言首屏实际内容密度、持续动画时间轴推进、暂停后的停帧和偏好保存；逐页审核暗／亮主题所有可见正文和输入占位字的透明叠加对比度；真实模拟快速反向开合、键盘、二维码展开、列表入退场和弹窗暂停恢复。系统减少动态效果和无脚本可读性也单独检查。

截图默认写入被忽略的 `artifacts/website-screenshots/`。`experience-evidence.json` 保存首屏完整卡片数量、列结构和动效验证结果；`contrast-audit.json` 保存逐页面暗／亮主题的文字、输入占位文字数量与检测结果。支持页预览由真实浏览器连续截图生成，`dark-interaction-frames/` 记录暗色模式下的 FAQ 入／退场和快速反向操作，不是手绘效果图。生成预览与截图不等于已经推送或发布。

### 新增、关闭或调整支持渠道

编辑 `website/content/support.json` 的 `channels` 数组。每条渠道独立配置：

| 字段 | 用途 |
| --- | --- |
| `id` | 唯一、稳定的小写英文标识，用于关联打赏公示；有历史记录后不要随意修改或删除 |
| `name`、`description` | 渠道名称与介绍 |
| `type` | `link` 为外部平台，`qrcode` 为本地收款码 |
| `url` | HTTPS 平台链接；二维码类型可不填写 |
| `image` | 二维码类型必填，指向 `images/support/` 中真实存在的 PNG/JPG/WebP 文件 |
| `button`、`instructions` | 按钮与操作说明，操作说明可省略 |
| `enabled` | `true` 显示，`false` 隐藏；关闭渠道不会抹掉历史公示 |
| `order` | 非负整数，数字越小越靠前 |

链接渠道格式示意（请替换为真实公开链接，不要把示例作为新收款渠道上线）：

```json
{
  "id": "another-channel",
  "name": "另一种支持方式",
  "type": "link",
  "url": "https://example.com/support",
  "description": "这条渠道的介绍",
  "button": "前往支持",
  "instructions": "对应的操作说明",
  "enabled": false,
  "order": 20
}
```

二维码渠道把 `type` 改为 `qrcode`，填写 `image: "images/support/your-code.png"` 并上传该图片；按钮会自动变为可展开的二维码入口，不需要修改 HTML 或 JavaScript。二维码图片仅展示实际提供的内容，不自动收集付款信息、不自动确认到账。

页头、介绍、鼓励文案、`faq` 与 `contributions` 同样在该配置中。`contactUrl` 是公示更正的公开联系入口。`defaultChannel` 用于兼容尚未填写渠道标识的旧公示记录，补齐旧记录的 `channel` 前不要改变它。

所有 `website/` 文件都会公开，**关闭显示不等于保密**。配置和图片不放密钥、完整订单号或原始付款凭证。生成器校验类型、重复 ID、HTTPS 链接和二维码路径，非法配置会停止生成。修改配置后仍需正常提交、部署；这是配置驱动的静态官网，不是带账号的管理后台。

### 主题对比度与动态反馈

- `polish.css` 的暗色表面、正文字色、次要文字、强调色和主要按钮文字作为同一组 token 维护。改色时逐页检查真实组合，不能只检查裸色值；表面背景、半透明蒙层和卡片底色都会改变最终对比度。暗／亮主题的普通文字和占位文字验收均至少 4.5:1。
- 可点击元素用 `:hover` / `:focus-visible`、短暂 `:active` 和经过、按下、选中三种不同状态传达反馈。装饰或纯展示卡片不改手型，不做假按钮；表格行高亮但不逐格运动。
- `site-motion.js` 使用共享的动画状态控制器；同一元素同一效果的新状态从当前帧反向或继续，不叠加互相覆盖的 transform。共享流程覆盖状态入／离场、菜单、`details` 展开收起、列表 FLIP、主题揭示、导航退出、按压释放。
- 浏览器返回会取消残留的离场覆盖。系统减少动态效果或全站暂停时立即落在明确的开／关状态，不把内容留在半展开、透明或缩放状态。
- 新增品牌标识使用现有启动器图标副本，不另画 Logo、不生成新角色，也不以动画替代真实内容。
- 入／离场和组件状态节奏参考 Claude 官网，使用本项目原生状态控制实现，不复制其品牌素材、插画或打包代码。

### 打赏公示维护

初始收款入口为团队确认的爱发电主页；以后新增方式由 `content/support.json` 管理，页面不再绑定某一家平台。这是**团队创作打赏**，不是限定用途项目经费，不承诺全部用于服务器开销；不公开团队个人支出。官网没有支付后台，也不会自动同步各渠道订单。

`content/tips.json` 初始 `updatedAt: null`、`entries: []` 表示尚未公布记录，**不表示没有收到打赏**。首次公布时设置日期；每次更新均人工核对。每条仅允许以下字段（金额以人民币整数分保存，避免浮点计算误差）：

```json
{
  "updatedAt": "2026-11-13",
  "entries": [
    { "id": "tip-example", "date": "2026-11-12", "amountMinor": 500, "currency": "CNY", "consent": false, "channel": "afdian" }
  ]
}
```

上例仅为格式示意，不是真实打赏，不能作为初始数据上传。`channel` 填支持配置中已登记的 ID，表格会自动显示对应名称并支持筛选；未知渠道会拒绝生成，历史记录可引用已经关闭显示的渠道。匿名记录不写 `name` 和 `message`。仅在获得展示同意后填写 `consent: true`、`name`（公开昵称）、`message`（可选公开留言）。`id` 使用自行生成的公示编号，不用原始订单号。日期不得晚于更新日，ID 不重复。金额口径为渠道记录的人民币打赏金额、未扣手续费；已公示合计不是实时余额。

只提交公开的最小数据。真实姓名、手机号、支付账号、完整订单号、原始付款截图与原始导出表均不得进仓库。更正或匿名请求通过爱发电联系团队后人工处理。生成器拒绝未同意的姓名留言、未知字段、非法日期和非整数金额。

## 规范

### 域名

正式域名是 `wgirl.zyyc.cc`，不要使用 `www.` 前缀。换域名时同步更新以下配置：

1. `website/CNAME`：只写裸域名。
2. `index.html` 的 `<link rel="canonical">`：与 CNAME 完全一致，保留结尾 `/`。
3. `scripts/build-website.js` 的 `ORIGIN`：用于教程、下载页和 sitemap。
4. GitHub 仓库 **Settings → Pages → Custom domain** 与公网 DNS：`wgirl` 的 CNAME 指向 `whalegirl12.github.io`。

`website/CNAME` 会随 Actions 产物一起发布。GitHub Actions 部署的实际域名由 Pages 设置和公网 DNS 决定。

### 内容

- 只写已确认的事实与已发行版本，不虚构功能、数据或用户评价。
- 对话、角色场景均为示意文案，需明确标注。
- 页面全部使用相对路径，保证托管在子路径下也能正常加载。
- 维护 `index.html` 中的 SEO 描述、canonical 与下载链接，避免指向失效资产。

### 资源与许可

- `images/launcher-icon.png` 需与 Flutter 启动器 `launcher_flutter/assets/branding/app.png` 字节一致（`tests/website-brand.test.js` 校验），同时用于页头、页脚和 favicon。图标原创角色作者为上善无形，本项目图标为二创作品；署名与使用边界见 `docs/NOTICE.md`。
- 01 / 02 / 03 角色场景使用项目现有鲸鱼娘素材：`assets/stickers/开心/whale-02078503148a8b78.png`、`assets/stickers/傲娇/whale-05e27f4bea539577.png`、`assets/stickers/傲娇/whale-fc820657b91d8fa7.png`。在 `website/images/` 保存 WebP 网页副本（共约 197 KiB），原图未修改。
- 不引入未授权字体、图片、视频或第三方脚本；新增外部素材需先确认许可证并补充署名。
- 团队与致谢头像为对应 GitHub 个人资料头像的本地快照，保存在 `images/team/`，仅用于对应成员身份展示，不作为可再分发的通用素材。成员名称、职责和寄语来自团队确认；不公开提交邮箱。
- 插件市场结构参考 dshmarket.com；打赏、公示的信息组织参考 PRTS、企鹅物流、Thunderbird 与 VideoLAN，未复制其图片、收款码、样式或源代码。没有可靠截图、许可、检测报告时不伪造信息。

### 视觉与动效

白底配色参考 [Colorhero 的 Warm Neutral Light](https://colorhero.io/blog/modern-ui-color-schemes-users-love) 和 [Recolor 的 Sea glass 系列](https://recolor.page/palettes/teals/)，按鲸鱼主题调整为：白色 `#FFFFFF`、墨青 `#183332`、深青按钮 `#175C56`、海盐表面 `#F3F7F6`，辅以浅绿 `#EEF5F1` 与暖白 `#F6F4EF`。网页文字与按钮对比需按实际 token 检查，参考网站的结论不代替本项目验证。

首屏分层入场、鲸鱼浮游、流动光轨、卡片滚动入场和桌面指针倾斜使用 CSS 与原生 JS。系统开启减少动态效果时自动使用静态模式。手机使用单列内容与折叠菜单，桌面使用双列布局，指针动效仅启用于精细指针设备。

连续滚动叙事参考 [Apple AirPods Pro 官网](https://www.apple.com/airpods-pro/) 和 [Awwwards 对 Apple 团队的设计访谈](https://www.awwwards.com/airpods-pro-wins-site-of-the-month-january.html)：使用驻留视觉、按滚动进度推进的三段故事、可逆过渡与共享背景来连接章节。`motion.js` 按位置求值，前后滚动都可重放；各章节也保留持续的微动效。短屏与横屏自动切回自然排版。未使用苹果图片、视频或源代码。角色表情、对话气泡、记忆节点按阶段切换；网络线条、光轨和微浮动保持持续运动。首页与角色段落共用 `.journey` 背景，`entrance` 进度控制前景交接。

### 隐私

网站不收集访客数据；仅在浏览器 localStorage 保存主题和动态效果偏好。筛选和排序在浏览器本地进行，字体、图片与头像随官网托管。跳转 GitHub、各支持渠道等外站后适用对应网站的隐私规则；站内公开打赏数据经人工筛选和同意核对。
