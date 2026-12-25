# 鲸鲸 Whale Girl

[![GitHub release](https://img.shields.io/github/v/release/whalegirl12/whale_girl)](https://github.com/whalegirl12/whale_girl/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](LICENSE)
[![Node.js](https://img.shields.io/badge/node-%3E%3D22-339933)](https://nodejs.org/)
[![Python](https://img.shields.io/badge/python-3.12-3776AB)](https://www.python.org/)
[![Wechatauto](https://img.shields.io/badge/wechatauto-1.3.0.13-4B8BBE)](https://pypi.org/project/wechatauto-replica/)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D4)

![GitHub Stars](https://img.shields.io/github/stars/whalegirl12/whale_girl?style=flat-square&label=Stars)<br>
![GitHub Commits](https://img.shields.io/github/commit-activity/total/whalegirl12/whale_girl?style=flat-square&label=Commits)

[English](docs/README.en.md)

鲸鲸是一个运行在本机的 AI 微信伙伴。她能在群聊里接话，记住聊过的事情，也能发送表情包、语音和每日日记；还可以学习你教给她的知识，换上喜欢的主题。启动、设置、人设、知识库、插件和诊断都集中在 Flutter 启动器中。

Linux 提供统一 Runtime Supervisor、`whale-linux` 命令行、桌面 / Xvfb 会话、systemd 与 headless / browser Docker 的代码基线，其中 Docker 已做过部分链路验证。正式 Linux 支持仍以 Ubuntu 24.04 实机认证为准：真实账号登录与收发、原生 systemd 开机启动和长期稳定性尚待实测，详见 [Linux 部署与验收](docs/linux-deployment.md)。

> 想直接使用，请到 [GitHub Releases](https://github.com/whalegirl12/whale_girl/releases/latest) 下载 `whale-girl-<版本>-setup.exe`。安装包已包含运行所需的 Node.js、Python 3.12 和 Flutter 运行库。

## Docker 快速启动（试用）

准备好支持 Linux 容器的 Docker 和 Compose 插件，下载并解压包含 `compose.yaml` 的源码。**首次建议使用可视化版**，可在同一网页里扫码、管理和操作微信。已使用旧版 Compose 的用户请先看[保留原数据的步骤](docs/linux-deployment.md#docker-upgrade)。

- Windows 打开 Docker Desktop，双击根目录的 `docker-start.cmd`。
- Linux 在源码根目录运行 `sh docker-start.sh`。

等控制台就绪后，按 `Y` 生成配对密钥，打开终端显示的地址（默认 `http://127.0.0.1:8788/`），粘贴 `pairingKey` 的值。首次构建会联网下载依赖和微信，无需手填安装包地址或校验值。仅支持 `linux/amd64`，远程连接、切换轻量版和常见报错见 [Docker 安装说明](docs/linux-deployment.md#5-docker)。

## 主要能力

- **微信群聊与主动搭话**：在群里响应 @ 和名字，能顺着话题继续交流，也能按概率偶尔插话；开启后还可按时间窗、安静时长和每日上限，在冷场时主动开话题。私聊主动关心、群聊冷场开话题与定时提醒都在「主动与提醒」页配置。
- **三层记忆**：短期原文、中期摘要与事件、长期事实。记忆按聊天隔离，每轮只读取当前聊天中当前说话人的内容，不存在跨会话自动共享；图片或表情包无法识别时保持安静。界面只显示记忆数量、不展示正文，可在「人设」页的「上下文与记忆」中调整私聊 / 群聊历史条数，或清空指定对话的记忆（不影响微信聊天记录、人设和其他会话）。
- **知识库**：独立于自动记忆的用户数据库。在「人设」页的「上下文与记忆 → 知识库」中新增、编辑、删除条目，或导入 UTF-8 TXT / Markdown 文档；聊天中也可以用「记住：」「全局记住：」「本群记住：」教学。支持全局、个人、群聊三种作用域，管理接口仅限本机访问。
- **自然表达**：把回复拆成多条短消息，减少重复和模板化表达。
- **多媒体互动**：表情包、朋友圈读取与手动互动、Markdown 日记、语音识别与语音回复。表情包默认按聊天含义「智能选图」，支持内置图库、自己添加的图片，以及从 ZIP 或插件市场安装的表情资源包。
- **联网能力**：支持模型原生搜索、DeepSeek / 知乎搜索接口、本地 Bing / 360 回退、热榜和链接正文读取。
- **外观与主题**：在侧栏「外观与主题」中二选一：鲸鲸内置外观（可自定义背景、配色、模糊与透明度等），或一个独立主题包。主题包使用 Schema 1，支持纯配色、局部 HTML 页面和完整 HTML 界面，可用主题 SDK 与无需 npm 的 `scripts/theme-dev.js` 开发、预览、校验和打包；加载失败会自动回到原生页面，同一主题更新后可在已安装详情里「恢复上一版」。
- **插件与扩展**：从插件市场安装功能插件、人设包、表情资源包和启动器主题，也可以从本地导入 ZIP。功能插件分 1–4 级权限：1–3 级启用时按清单声明确认能力；4 级以当前 Windows 用户权限运行，不是沙箱。清单可用 `minAppVersion` 声明最低版本（不写 `maxAppVersion` 就表示跟随最新版），也可用 `maxAppVersion`、`appCompatibility` 明确兼容范围；超出支持范围的插件不会被加载或运行。部分敏感能力只能操作本插件自己创建、当前授权代次内的任务。
- **统一控制台与远程控制**：状态、人设、表情包、语音发送、朋友圈、主动与提醒、微信桥接、诊断、插件市场、外观与主题、设置都在启动器中；「微信桥接」的账号卡可在多开的微信账号间切换。可选安装的手机远程控制台通过 Tailscale 在同一网络内用手机浏览器启动或停止内核、重启桥接和微信、查看诊断并调整常用设置。

## 运行环境

- Windows 10 或 Windows 11；Linux 为 Ubuntu 24.04 x86_64 代码基线（正式支持待实机认证）
- 已登录的微信 4.x 账号，建议使用小号
- 一个可用的大模型服务：DeepSeek、智谱 GLM、硅基流动、通义千问、豆包、OpenCode，或兼容 OpenAI 的接口
- 可选：Ollama 或其他本地 OpenAI 兼容服务
- 微信与鲸鲸应使用相同权限级别运行
- 建议安装到纯 ASCII 路径，例如 `D:\whale-girl`。路径中的中文字符可能导致微信自动化失败

## 快速开始

1. 从 [Releases](https://github.com/whalegirl12/whale_girl/releases/latest) 下载并运行 Windows 安装包。
2. 打开桌面上的「鲸鲸」快捷方式。
3. 在「设置 → API 接入」中选择模型服务商并填写所需的 API Key；Ollama 等本地接口不要求鉴权时可留空。看图、语音识别与搜索可在同页对应页签单独配置。
4. 打开「人设」，填写名字、称呼和性格等，并在「主人账号」中添加一位或多位主人（建议填微信内部 ID）。需要长期资料时，可在「上下文与记忆 → 知识库」添加条目或导入 TXT / Markdown；私聊 / 群聊历史条数、清空指定对话记忆也在这个分区。
5. 打开「微信桥接」，选择账号后点击「启动」。
6. 在「状态」页确认内核和桥接均已运行，再发一条私聊消息验证回复。

安装包自带 Node.js 运行时、Python 3.12、`wechatauto` 和 Flutter 运行库。语音发送使用包内的 Python/WinRT 链路，不依赖 .NET 桌面运行时，也不需要额外执行 `npm install`。

升级时可以直接再次运行安装包。向导会沿用原安装目录，也允许更换位置。升级或迁移前请备份 `data/` 和 `config.json`；更换安装目录后，需要自行迁移配置与数据。`WhaleLauncher.exe`、同级 DLL 和 `launcher_runtime/` 必须一起保留。

手机远程控制台是可选安装组件，安装鲸鲸时保留「安装手机远程控制」即可。在「状态」页的「主机与远程控制」卡片勾选「允许手机启动内核」，再按 [手机远程控制说明](tools/remote-console/README.md) 配对。手机和电脑需加入同一个 Tailscale 网络；使用手机控制时，以普通 Windows 权限打开微信和鲸鲸。Windows 桌面自管内核默认使用[命名管道](docs/架构总览.md#本地连接)，手机控制台也只代理同一台电脑上的本机内核。

## 功能说明

| 功能 | 行为 |
| --- | --- |
| 微信群回复 | 响应 @ 和名字；别人互相争论时不会主动插话，可开启偶尔插话或冷场后主动开话题，详见[群聊主动搭话](docs/群聊主动搭话.md) |
| 记忆 | 三层记忆按聊天隔离，只读取当前聊天中当前说话人的内容；可在「人设 → 上下文与记忆」设置历史条数、清空指定对话记忆 |
| 知识库 | 全局 / 个人 / 群聊作用域，支持聊天教学与 UTF-8 TXT / Markdown 导入；独立于自动记忆，仅在本机管理，详见[知识库](docs/knowledge-base.md) |
| 表情包 | 默认「智能选图」，按含义从预设、个人图片和启用的资源包中选图；内置图片自带标注，自己的图片可手写含义或用看图模型识别；也可导入或从市场安装表情资源包 |
| 朋友圈 | 读取当前账号的本地缓存；支持手动点赞、评论和复制文案；自动点赞默认开启，也可按需开启主动评论、评论助手与发表（OCR 实验，可立即或定时发表，提交后请在微信核对） |
| 日记 | 每天最多生成一篇，保存到 `data/diary/YYYY/MM-DD.md`，默认只保存在本机 |
| 语音 | 把收到的语音转成文字；可选 BreezeBlue、MiniMax 或硅基流动发送语音 |
| 联网搜索 | 支持多个模型与搜索后端（模型原生、DeepSeek / 知乎、本地 Bing / 360），遇到失败时按配置回退 |
| 群管理 | 绑定微信 ID 的主人在私聊验证口令后，可禁言、解禁或切换模型 |
| 提醒与主动搭话 | 在「主动与提醒」页设置提醒、私聊主动关心、群聊冷场开话题与插话群名单；群聊偶尔插话的概率在「设置 → 群聊回复方式」 |
| 外观与主题 | 内置外观与主题包二选一；主题包支持纯配色、局部 HTML 和完整 HTML，可从「插件市场 → 启动器主题」安装 |
| 插件市场 | 管理功能插件、人设包、表情资源包和启动器主题；功能插件 1–4 级权限，按清单兼容范围加载，支持从本地安装 ZIP |
| 远程控制 | 可选手机控制台经 Tailscale 启停内核、重启桥接和微信、查看诊断和调整常用设置；多账号在「微信桥接」账号卡切换 |
| 诊断 | 提供日志、账号检查、UIA 自检和更新检查 |

### 表情包选图、制作与分享

[表情包制作与分享](docs/表情包制作与分享.md)介绍单图标注、本地匹配测试、分享格式和更新方式。

1. 启动内核并开启「表情包」总开关。在启动器的「表情包」页选择图片，补齐每张图的画面或含义；预设图片已带含义，手写标注或用看图模型识别都可以。手动放进分类文件夹和从启动器添加的图片都能使用。
2. 选图时默认使用「智能选图」：在本地统一检索预设、个人图片和启用的资源包，最多给聊天模型 3 张候选的简短图意，没有合适的图就只回文字。也可使用门槛更高、不回退的「严格智能」，或在指定分类中随机挑图的「分类选图」。「本地匹配测试」只查看候选，不会发送消息。
3. 制作资源包时填写编号、版本、作者和来源授权。导出的 ZIP 包含图片原文件、当前标注和本地检索向量；分享前请核对图片和文字是否适合公开，导出不会自动投稿。每包可放 1 到 200 张 PNG / JPG / GIF / WebP 图片，单图最多 4 MiB，ZIP 最多 16 MiB，解压总量最多 32 MiB。
4. 收到 ZIP 后可在「表情包 → 表情包资源 → 导入本地ZIP」预览并确认安装，也可以在「插件市场 → 表情包」浏览和安装。启用的资源包会与原图库一起检索；更新使用相同编号和作者、更高的三段版本号。停用或卸载不会删除个人图库里的原图和手写标注。

## 更新、停止与恢复

- **旧版迁移**：仓库迁移前安装的版本仍会检查旧仓库。备份 `data/` 和 `config.json` 后，从官方 Releases 下载安装包并手动覆盖一次。
- **检查更新**：在启动器中点击「检查更新」。程序会读取 `release-manifest.json`，下载官方安装包，校验 SHA-256 后覆盖安装；`data/` 和 `config.json` 默认保留。
- **正常停止**：点击「停止」，然后关闭启动器。内核与桥接会一起退出。
- **清理残留进程**：关闭启动器后如仍有进程，可运行 `powershell -File scripts\stop-all.ps1`。脚本会写入 `data\PAUSED`，阻止服务自动重启。
- **恢复运行**：重新打开 `WhaleLauncher.exe` 并点击「启动」，暂停标记会被清除。

## 配置

启动器写入 `data/settings.json` 的值优先于 `config.json`。微信管理命令需要先在「设置」页的「管理员魔咒」保存口令，再由绑定微信 ID 的主人在私聊验证；不需要 Windows 管理员权限。

大部分配置可在启动器「设置」页完成。高级用户也可以直接编辑 `config.json`；配置模板见 [config/config.example.json](config/config.example.json)，本地 `config.json` 已被 `.gitignore` 忽略。

| 字段 | 用途 |
| --- | --- |
| `provider` / `deepseek.apiKey` | 模型服务商与 API Key |
| `persona.master.names` / `persona.master.wxids` | 主人名称与微信内部 ID（也可在「人设」页添加多位主人） |
| `gateway.wechat.inboundToken` | 微信桥接令牌，建议修改默认值 |
| `group.requireAt` | 群聊中是否必须先 @ 才会触发 |
| `chat.privateMaxChars` | 私聊回复长度上限 |
| `diary.enabled` / `diary.time` | 自动日记开关与生成时间 |

完整字段、默认值和主人/管理员规则见 [设置说明](docs/设置说明.md)。

## 插件与主题

插件市场从 [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins) 获取目录和安装包，已经下载的兼容 ZIP 可以在「插件市场 → 从本地安装」导入。市场里包含功能插件、人设包、表情资源包和启动器主题。

功能插件使用 1 至 4 级权限模型：1–3 级启用时按清单声明确认能力；4 级（LV.4）以当前 Windows 用户权限运行，不是沙箱。清单可用 `minAppVersion` 声明最低客户端版本（不写 `maxAppVersion` 就表示跟随最新版），也可以用 `maxAppVersion` 或 `appCompatibility` 明确兼容范围；超出支持范围的插件在客户端升级后不会被加载或运行。部分敏感能力按归属隔离：例如提醒列表 / 取消、朋友圈结果，插件只能访问自己创建、当前授权代次内的任务。安装只保存文件，不等于授权或启用。

主题不参与功能插件的 1–4 级分级，在「插件市场 → 启动器主题」安装，并在侧栏「外观与主题」中与内置外观二选一启用。主题使用 Schema 1，可以是纯配色、局部 HTML 页面或完整 HTML 界面；完整主题通过主题 SDK 读取宿主状态，并在独立确认后调用受限的业务操作，自带隔离的设置存储。开发工具 `scripts/theme-dev.js` 可生成、预览、校验和打包主题工程，详见 [主题系统](docs/主题.md) 与 [主题开发指南](launcher_flutter/docs/theme-development.md)。

安装或启用前请确认来源、权限和插件说明；第三方插件的风险与责任边界见[插件免责声明](docs/插件免责声明.md)。

使用编码 AI 制作插件、主题或表情资源包时，可以安装官方 [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author)。具体安装命令和提示词见 [插件作者入门](docs/插件作者入门.md)。

## 文档

### 使用与功能

| 文档 | 内容 |
| --- | --- |
| [设置说明](docs/设置说明.md) | 全部配置项、默认值与管理员命令 |
| [人设设置、打包与分享](docs/人设打包与分享.md) | 人设与预设、主人账号、提示词；纯数据打包分享的范围 |
| [知识库](docs/knowledge-base.md) | 人设页知识库：聊天教学、作用域、TXT / Markdown 导入与限制 |
| [记忆系统](docs/记忆系统.md) | 三层记忆、按聊天隔离、历史条数与清空记忆 |
| [主题系统](docs/主题.md) | 内置外观与主题包、Schema 1、安装更新与开发入口 |
| [主题开发指南](launcher_flutter/docs/theme-development.md) | HTML 主题开发、五种模板、预览、校验与打包 |
| [群聊主动搭话](docs/群聊主动搭话.md) | 偶尔插话、冷场开话题、时段、频率与回执 |
| [接入微信](docs/接入微信.md) | 微信桥接、UIA、账号切换 / 多开、图片读取与常见问题 |
| [微信消息后台发送](docs/微信消息后台发送.md) | 后台发送通道、限制与回退 |
| [表情包制作与分享](docs/表情包制作与分享.md) | 单图标注、智能选图、资源包制作、安装与更新 |
| [朋友圈](docs/朋友圈实现.md) | 朋友圈缓存读取、手动互动与自动化策略 |
| [日记功能](docs/日记功能.md) | 日记生成、保存位置与排障 |
| [搜索模块](docs/搜索模块.md) | 搜索来源、路由与相关性规则 |
| [公告与通知](docs/公告与通知.md) | 远端公告的来源、仲裁、启动弹窗、未读角标、已读记录与周期检查 |
| [手机远程控制](tools/remote-console/README.md) | Tailscale 配对、远程功能与网络边界 |

### 插件与 Agent

| 文档 | 内容 |
| --- | --- |
| [插件下载指南](docs/插件下载指南.md) | 市场 / 本地安装、更新、启用与卸载 |
| [插件市场规范](docs/插件市场规范.md) | 市场内容、权限等级、兼容范围、来源校验与风险 |
| [插件安全检测](docs/插件安全检测.md) | 市场检查与溯源能够证明什么 |
| [插件免责声明](docs/插件免责声明.md) | 第三方插件风险与责任边界 |
| [插件作者入门](docs/插件作者入门.md) | 安装官方 whale-plugin-author skill |
| [Agent 工具链](docs/Agent工具链.md) | 聊天中可用的个人 Agent 工具与门槛 |
| [只读 Agent 插件工具](docs/只读Agent插件工具.md) | 插件向聊天 Agent 暴露只读工具的条件 |

### 更新、安全与排障

| 文档 | 内容 |
| --- | --- |
| [下载与校验](docs/DOWNLOAD.md) | 安装包、精简包、SHA-256 校验与覆盖安装 |
| [强制更新与熔断](docs/强制更新与熔断.md) | 强制更新名单、熔断与旧协议兼容 |
| [代码签名策略](docs/CODE_SIGNING_POLICY.md) | 签名流程、权限与验证 |
| [隐私政策](docs/PRIVACY.md) | 本机数据、外发范围与删除方式 |
| [第三方署名与许可](docs/NOTICE.md) | 角色素材来源与第三方许可 |
| [功能日志排查](docs/功能日志.md) | 启动器诊断页的日志标签与排查步骤 |
| [更新记录](docs/CHANGELOG.md) | Windows 主线完整版本变更 |
| [Linux 更新记录](docs/linux/CHANGELOG.md) / [Docker 更新记录](docs/docker/CHANGELOG.md) | 各自独立的版本线 |
| [历史问题与回归](docs/BUGS.md) | 已修复问题和回归测试记录 |

### 架构与开发

| 文档 | 内容 |
| --- | --- |
| [架构总览](docs/架构总览.md) | 内核、桥接、启动器、本地连接与数据流 |
| [能力契约规范](docs/能力契约规范.md) | 宿主能力、权限、授权与任务归属 |
| [统一调度规范](docs/统一调度规范.md) | 消息调度、幂等边界与本机管理路由 |
| [网关协议 GATEWAY](docs/GATEWAY.md) | 外部网关回调、鉴权与远程访问边界 |
| [Linux 部署与验收](docs/linux-deployment.md) | Profile、CLI、systemd、Docker、备份、迁移和认证门禁 |
| [打包与签名](docs/打包与签名.md) | 构建、打包、签名和发版步骤 |
| [贡献指南](CONTRIBUTING.md) | 本地开发、测试命令、提交规范与 PR 流程 |
| [Flutter 启动器说明](launcher_flutter/README.md) | 启动器结构、构建与测试 |
| [主题包协议](launcher_flutter/docs/theme-packages.md) · [主题 SDK](launcher_flutter/docs/theme-sdk.md) · [主题 SDK 运行控制与存储](launcher_flutter/docs/theme-sdk-operations.md) · [主题业务接口映射](launcher_flutter/docs/theme-business-interfaces.md) | 主题作者进阶参考 |
| [微信桥接模块图](bridge/README.md) · [Linux Runtime 与微信桥](bridge_linux/README.md) | 桥接与 Linux 运行时开发说明 |

## 项目结构

```text
whale-girl/
├─ server.js                 # HTTP 服务与 webhook
├─ WhaleLauncher.exe         # 图形入口
├─ src/                      # Node.js 内核
├─ bridge/                   # Windows 微信桥接
├─ bridge_linux/             # Linux 桥接源码
├─ linux/                    # Linux Supervisor、CLI、systemd 与发布门禁
├─ installer/linux/          # 原生服务器、Docker 和 Selkies 部署
├─ launcher_flutter/         # Flutter 启动器源码
├─ launcher/                 # WPF 历史参考实现
├─ installer/                # Windows 安装器
├─ config/                   # 配置模板
├─ assets/                   # 人设预设与词库
├─ scripts/                  # 构建与维护脚本
├─ tools/remote-console/     # 可选的手机远程控制台
├─ docs/                     # 项目文档；Linux 与 Docker 更新记录独立存放
├─ website/                  # 静态官网
├─ vendor/                   # 固定版 wechatauto
└─ tests/                    # 自动化测试
```

运行期生成且不进入仓库的内容包括：`data/`（密钥、记忆与日志）、`runtime/`（随包运行时）、`artifacts/`（构建产物）和 `config.json`（本地配置）。

## 开发

开发、测试、打包和发版步骤见 [CONTRIBUTING.md](CONTRIBUTING.md)。内核使用 CommonJS，运行时没有 npm 依赖；Node.js 需要 22 或更新版本（发布使用 24.24.0），接微信另需 Python 3.12，Flutter 启动器需要 Flutter SDK。

```powershell
npm test                                # Node 全量测试（node --test）
node tests/<名称>.test.js               # 逐文件回归
python -m unittest discover -s tests -p "test_*.py"   # Python 桥接测试
node scripts/check-layers.js            # 分层与循环依赖检查
node scripts/release-check.js           # 发布自检
node scripts/privacy-scan.js .          # 隐私与敏感信息扫描
npm run ci                              # 本地 CI 汇总（Node / Python / Flutter）
```

启动器的检查在 `launcher_flutter/` 中运行 `flutter analyze` 和 `flutter test`；Windows 发布构建从仓库根目录运行 `pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version <版本号>`。主题开发只需 Node 22+，无需安装 npm 依赖：

```sh
node scripts/theme-dev.js init ../my-theme full   # 五种模板：minimal / color / partial / full / light
node scripts/theme-dev.js validate ../my-theme
node scripts/theme-dev.js pack ../my-theme artifacts/my-theme.zip
node scripts/theme-dev.js serve ../my-theme 4173 # 本机预览
```

更多提交信息格式与发版流程见 [CONTRIBUTING.md](CONTRIBUTING.md)，历史问题与回归记录见 [BUGS](docs/BUGS.md)。

## 安全与隐私

使用云模型时，生成回复所需的对话上下文会发送给你配置的模型服务商。

- 独立 HTTP 内核默认只监听 `127.0.0.1:8787`，没有公网登录层，不要暴露到互联网。
- Windows 桌面启动器默认通过仅本机可用的命名管道连接内核；手机远程控制台也只代理同一台电脑上的本机内核，经 Tailscale 和配对 Key 访问。知识库管理接口仅允许本机回环访问。
- 不要提交 API Key、微信号、群号、聊天记录或其他个人数据。
- 微信桥接依赖 UI 自动化和本地微信数据库读取。它不会修改微信客户端或注入代码，但仍可能违反微信使用条款，账号风险由使用者承担。
- 回复由大模型生成。公开群应谨慎启用自动回复。
- 4 级插件以当前 Windows 用户权限运行，不是沙箱；主题可包含作者提供的 HTML / CSS / JavaScript，应用前请确认来源可信。第三方插件可能造成隐私泄露、数据损坏、异常发言、账号风险或第三方费用，市场收录与检测不构成安全担保，详见[插件免责声明](docs/插件免责声明.md)。
- 隐私政策见 [PRIVACY.md](docs/PRIVACY.md)。

## 下载与签名

只从 [GitHub Releases](https://github.com/whalegirl12/whale_girl/releases) 下载安装包。请核对 Release 中的版本、附件和 `SHA256SUMS.txt`，校验命令见 [DOWNLOAD.md](docs/DOWNLOAD.md)。

当前公开发行包尚未完成生产签名，Windows 可能显示「未知发布者」。签名规则见 [CODE_SIGNING_POLICY.md](docs/CODE_SIGNING_POLICY.md)。

## 致谢

- **上善无形**：鲸鲸图标的原创角色作者。本项目图标是在其原创角色基础上的二创作品，详见 [NOTICE.md](docs/NOTICE.md)。
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)**（Apache-2.0）：Windows 微信 4.x 自动化库。固定副本位于 `vendor/wechatauto/`。
- **[wxauto](https://github.com/cluic/wxauto)**（Apache-2.0）：Windows 微信自动化项目，为 `wechatauto-replica` 提供了思路与接口基础。
- **[VB-CABLE](https://vb-audio.com/Cable/)**：可选语音发送使用的虚拟声卡。安装包只附带官方安装程序。

## 许可证

本项目使用 **AGPL-3.0-only**，见 [LICENSE](LICENSE)。允许商业使用；分发修改版或通过网络提供服务时，必须按 AGPL-3.0 提供完整对应源代码，并保留 [NOTICE.md](docs/NOTICE.md) 中的署名。
