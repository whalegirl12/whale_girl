# 鲸鲸 Whale Girl

> **鲸鲸主仓库已解封，后续更新统一回到 [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl)。**
>
> [下载最新稳定版](https://github.com/Banan1cee/whale_girl/releases/latest) · [反馈问题](https://github.com/Banan1cee/whale_girl/issues) · [提交代码](https://github.com/Banan1cee/whale_girl/pulls)
>
> 本仓库保留[历史安装包](https://github.com/whalegirl12/whale_girl/releases)、代码和讨论，今后请在主仓库提交新问题和 PR。4.6.3 用户无需重复安装。若应用内查不到后续更新，请先备份数据，再退出鲸鲸，用主仓库的完整安装包覆盖原目录。

### 想跟大家说几句心里话

仓库打不开的那段时间，我心里其实挺没底的。换了地址，我不知道还有多少人能找到鲸鲸，也不知道大家还愿不愿意陪我继续折腾这条鱼。

这段时间，我最想谢谢的，是那些遇到问题之后还愿意回来告诉我一声的朋友。有时候我以为修好了，你们装上补丁，试了几轮，又带着截图和日志回来，告诉我第一条能发了，过一会儿还是会卡。还有人在群里帮新人找安装包、一步步教他们配置，也有人跟到临时仓库，继续写代码、提 PR。

大家明明只是想养条鱼，最后却陪我一起修了这么久的鱼。谢谢你们这段时间的不离不弃。

今天终于把鲸鲸接回来了。能重新打开这个仓库，我很开心。更开心的是，回来还能见到你们。

—— Banan1cee

[![GitHub release](https://img.shields.io/github/v/release/Banan1cee/whale_girl)](https://github.com/Banan1cee/whale_girl/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](LICENSE)
[![Node.js](https://img.shields.io/badge/node-%3E%3D22-339933)](https://nodejs.org/)
[![Python](https://img.shields.io/badge/python-3.12-3776AB)](https://www.python.org/)
[![Wechatauto](https://img.shields.io/badge/wechatauto-1.3.0.10-4B8BBE)](https://pypi.org/project/wechatauto-replica/)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D4)

![GitHub Stars](https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&label=Stars)<br>
![GitHub Commits](https://img.shields.io/github/commit-activity/total/Banan1cee/whale_girl?style=flat-square&label=Commits)

[English](docs/README.en.md)

鲸鲸是一个运行在本机的 AI 微信伙伴。她能在群聊里接话，记住聊过的事情，也能发送表情包、语音和每日日记。启动、设置、插件管理和诊断都集中在 Flutter 启动器中。

Linux 代码基线提供统一 Runtime Supervisor、CLI、Flutter/Web 控制入口、Xvfb、
systemd 和 headless/browser Docker。正式 Linux 支持仍以 Ubuntu 24.04 实机认证
记录为准，详见 [Linux 部署与验收](docs/linux-deployment.md)。

> 想直接使用，请到 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases/latest) 下载 `whale-girl-<版本>-setup.exe`。安装包已包含运行所需的 Node.js、Python 3.12 和 Flutter 运行库。

## Docker 快速启动（试用）

准备好支持 Linux 容器的 Docker 和 Compose 插件，下载并解压包含 `compose.yaml` 的源码。**首次建议使用可视化版**，可在同一网页里扫码、管理和操作微信。已使用旧版 Compose 的用户请先看[保留原数据的步骤](docs/linux-deployment.md#docker-upgrade)。

- Windows 打开 Docker Desktop，双击根目录的 `docker-start.cmd`。
- Linux 在源码根目录运行 `sh docker-start.sh`。

等控制台就绪后，按 `Y` 生成配对密钥，打开终端显示的地址（默认 `http://127.0.0.1:8788/`），粘贴 `pairingKey` 的值。首次构建会联网下载依赖和微信，无需手填安装包地址或校验值。仅支持 `linux/amd64`，远程连接、切换轻量版和常见报错见 [Docker 安装说明](docs/linux-deployment.md#5-docker)。

## 主要能力

- **微信群聊**：响应 @ 和名字，能顺着话题继续交流，也能在话题结束后停止接话。
- **长期记忆**：记录私聊中主人提到的事实，压缩较早的群聊内容，并在图片或表情包无法识别时保持安静。
- **自然表达**：把回复拆成多条短消息，减少重复和模板化表达。
- **多媒体互动**：支持表情包、朋友圈读取与手动互动、Markdown 日记、语音识别与语音回复。
- **联网能力**：支持模型原生搜索、DeepSeek/知乎搜索接口、本地 Bing/360 回退、热榜和链接正文读取。
- **插件与主题**：插件市场支持安装和管理 `whale-plugin/1` 插件；独立主题可以调整启动器页面、组件样式和壁纸。
- **统一控制台**：内核、微信桥接、人设、模型、提醒、主动搭话、插件和诊断都在启动器中管理。

## 运行环境

- Windows 10 或 Windows 11
- 已登录的微信 4.x 账号，建议使用小号
- 一个可用的大模型服务：DeepSeek、智谱 GLM、硅基流动、通义千问、豆包、OpenCode，或兼容 OpenAI 的接口
- 可选：Ollama 或其他本地 OpenAI 兼容服务
- 微信与鲸鲸应使用相同权限级别运行
- 建议安装到纯 ASCII 路径，例如 `D:\whale-girl`。路径中的中文字符可能导致微信自动化失败

## 快速开始

1. 从 [Releases](https://github.com/Banan1cee/whale_girl/releases/latest) 下载并运行 Windows 安装包。
2. 打开桌面上的「鲸鲸」快捷方式。
3. 在「设置」中选择模型服务商并填写所需的 API Key。Ollama 等本地接口不要求鉴权时可留空。
4. 打开「微信桥接」，选择账号后点击「启动」。
5. 在「状态」页确认内核和桥接均已运行，再发一条私聊消息验证回复。

安装包自带 Node.js 运行时、Python 3.12、`wechatauto` 和 Flutter 运行库。语音发送使用包内的 Python/WinRT 链路，不依赖 .NET 桌面运行时，也不需要额外执行 `npm install`。

升级时可以直接再次运行安装包。向导会沿用原安装目录，也允许更换位置。升级或迁移前请备份 `data/` 和 `config.json`；更换安装目录后，需要自行迁移配置与数据。`WhaleLauncher.exe`、同级 DLL 和 `launcher_runtime/` 必须一起保留。

手机远程控制台使用独立端口，安装与配对步骤见 [远程控制说明](tools/remote-console/README.md)。手机和电脑需加入同一个 Tailscale 网络；使用手机控制时，以普通 Windows 权限打开微信和鲸鲸。Windows 桌面自管内核默认使用[命名管道](docs/架构总览.md#本地连接)。

## 功能说明

| 功能 | 行为 |
| --- | --- |
| 微信群回复 | 响应 @ 和名字；别人互相争论时不会主动插话 |
| 记忆 | 保存主人相关事实，压缩旧群聊，并在识别失败时避免猜测 |
| 表情包 | 自动发送默认关闭。新装和升级后均默认按含义选图。内置图片自带标注，自己添加的图可在启动器中手写含义或确认后调用看图服务。也可以导入带图意和向量的 ZIP，或从插件市场安装表情资源包 |
| 朋友圈 | 读取当前账号的本地缓存；支持手动点赞、评论和复制文案 |
| 日记 | 每天最多生成一篇，保存到 `data/diary/YYYY/MM-DD.md` |
| 语音 | 把收到的语音转成文字；可选 BreezeBlue、MiniMax 或硅基流动发送语音 |
| 联网搜索 | 支持多个模型与搜索后端，遇到失败时按配置回退 |
| 群管理 | 绑定微信 ID 的主人在私聊验证口令后，可禁言、解禁或切换模型 |
| 人设、提醒与主动搭话 | 自定义人设和提示词，按需设置提醒和主动搭话 |
| 诊断 | 提供日志、账号检查、UIA 自检和更新检查 |

### 分享和安装表情资源包

[表情包制作与分享](docs/表情包制作与分享.md)介绍单图标注、本地匹配测试、分享格式和更新方式。

1. 启动内核并开启表情包。在启动器的表情包页选择图片，补齐每张图的画面或含义。手动放进分类文件夹和从启动器添加的图片都可以使用。
2. 制作资源包时填写编号、版本、作者和来源授权。导出的 ZIP 包含图片原文件、当前标注和本地检索向量。分享前请核对图片和文字是否适合公开。导出不会自动投稿。
3. 收到 ZIP 后可在表情包页预览并确认安装，也可以在「插件市场 → 表情包」浏览和安装。每包可放 1 到 200 张图，每张最多 4 MiB，ZIP 最多 16 MiB。
4. 按含义选图时，启用的资源包会与原图库一起检索。更新使用相同编号和作者、更高的三段版本号。停用或卸载不会删除个人图库里的原图和手写标注。

## 更新、停止与恢复

- **旧版迁移**：仓库迁移前安装的版本仍会检查旧仓库。备份 `data/` 和 `config.json` 后，从官方 Releases 下载安装包并手动覆盖一次。
- **检查更新**：在启动器中点击「检查更新」。程序会读取 `release-manifest.json`，下载官方安装包，校验 SHA-256 后覆盖安装；`data/` 和 `config.json` 默认保留。
- **正常停止**：点击「停止」，然后关闭启动器。内核与桥接会一起退出。
- **清理残留进程**：关闭启动器后如仍有进程，可运行 `powershell -File scripts\stop-all.ps1`。脚本会写入 `data\PAUSED`，阻止服务自动重启。
- **恢复运行**：重新打开 `WhaleLauncher.exe` 并点击「启动」，暂停标记会被清除。

## 配置

启动器写入 `data/settings.json` 的值优先于 `config.json`。微信管理命令需要先在「设置 → 管理员魔咒」保存口令，再由绑定微信 ID 的主人在私聊验证；不需要 Windows 管理员权限。

大部分配置可在启动器「设置」页完成。高级用户也可以直接编辑 `config.json`；配置模板见 [config/config.example.json](config/config.example.json)，本地 `config.json` 已被 `.gitignore` 忽略。

| 字段 | 用途 |
| --- | --- |
| `provider` / `deepseek.apiKey` | 模型服务商与 API Key |
| `persona.master.names` / `persona.master.wxids` | 主人名称与微信号 |
| `gateway.wechat.inboundToken` | 微信桥接令牌，建议修改默认值 |
| `group.requireAt` | 群聊中是否必须先 @ 才会触发 |
| `chat.privateMaxChars` | 私聊回复长度上限 |
| `diary.enabled` / `diary.time` | 自动日记开关与生成时间 |

完整字段、默认值和主人/管理员规则见 [设置说明](docs/设置说明.md)。

## 插件与主题

插件市场从 [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins) 获取目录和安装包。已经下载的兼容 ZIP 可以在「插件市场 → 从本地安装」导入。

普通插件使用 1 至 4 级权限模型。独立主题不参与插件分级，可以覆盖启动器页面样式、导航、控件和壁纸。安装或启用前请确认来源、权限和插件说明。

使用编码 AI 制作插件、主题或表情资源包时，可以安装官方 [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author)。具体安装命令和提示词见 [插件作者入门](docs/插件作者入门.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [设置说明](docs/设置说明.md) | 全部配置项和管理员命令 |
| [人设打包与分享](docs/人设打包与分享.md) | 人设、提示词设置与纯数据打包分享 |
| [接入微信](docs/接入微信.md) | 微信桥接、UIA 提权与多账号说明 |
| [日记功能](docs/日记功能.md) | 日记行为和故障排查 |
| [朋友圈实现](docs/朋友圈实现.md) | 朋友圈缓存、读取与手动互动 |
| [搜索模块](docs/搜索模块.md) | 搜索来源与相关性规则 |
| [维护手册](docs/维护手册.md) | 日志、备份、自救和恢复出厂 |
| [架构总览](docs/架构总览.md) | 内核、桥接、启动器与数据流 |
| [Linux 部署与验收](docs/linux-deployment.md) | Profile、CLI、systemd、Docker、备份、迁移和认证门禁 |
| [打包与签名](docs/打包与签名.md) | 构建、打包、签名和发版步骤 |
| [插件作者入门](docs/插件作者入门.md) | 下载官方插件作者 skill |
| [插件市场规范](docs/插件市场规范.md) | 安装、授权、来源校验与风险 |
| [插件安全检测](docs/插件安全检测.md) | 市场检查与溯源能够证明什么 |
| [插件下载指南](docs/插件下载指南.md) | 安装、更新、启用与卸载插件 |
| [更新记录](docs/CHANGELOG.md) | Windows 主线完整版本变更（含 4.4 Flutter 与 4.5 表情包） |
| [Linux 更新记录](docs/linux/CHANGELOG.md) | Linux 独立版本线 |
| [Docker 更新记录](docs/docker/CHANGELOG.md) | Docker 独立版本线 |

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
├─ docs/                     # 项目文档；Linux 与 Docker 更新记录独立存放
├─ website/                  # 静态官网
├─ vendor/                   # 固定版 wechatauto
└─ tests/                    # 自动化测试
```

运行期生成且不进入仓库的内容包括：`data/`（密钥、记忆与日志）、`runtime/`（随包运行时）、`artifacts/`（构建产物）和 `config.json`（本地配置）。

## 开发

开发、测试、打包和发版步骤见 [CONTRIBUTING.md](CONTRIBUTING.md)。

```powershell
npm test
npm run ci
```

内核使用 CommonJS，运行时没有 npm 依赖。逐项覆盖说明见 [回归测试覆盖对照](docs/回归测试覆盖对照.md)。

## 安全与隐私

使用云模型时，生成回复所需的对话上下文会发送给你配置的模型服务商。

- 独立 HTTP 内核默认只监听 `127.0.0.1:8787`，没有公网登录层，不要暴露到互联网。
- 不要提交 API Key、微信号、群号、聊天记录或其他个人数据。
- 微信桥接依赖 UI 自动化和本地微信数据库读取。它不会修改微信客户端或注入代码，但仍可能违反微信使用条款，账号风险由使用者承担。
- 回复由大模型生成。公开群应谨慎启用自动回复。
- 第三方插件可能造成隐私泄露、数据损坏、异常发言、账号风险或第三方费用。市场收录与检测不构成安全担保，详见[插件免责声明](docs/插件免责声明.md)。
- 隐私政策见 [PRIVACY.md](docs/PRIVACY.md)。

## 下载与签名

只从 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases) 下载安装包。请核对 Release 中的版本、附件和 `SHA256SUMS.txt`，校验命令见 [DOWNLOAD.md](docs/DOWNLOAD.md)。

当前公开发行包尚未完成生产签名，Windows 可能显示「未知发布者」。签名规则见 [CODE_SIGNING_POLICY.md](docs/CODE_SIGNING_POLICY.md)。

## 致谢

- **上善无形**：鲸鲸图标的原创角色作者。本项目图标是在其原创角色基础上的二创作品，详见 [NOTICE.md](docs/NOTICE.md)。
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)**（Apache-2.0）：Windows 微信 4.x 自动化库。固定副本位于 `vendor/wechatauto/`。
- **[wxauto](https://github.com/cluic/wxauto)**（Apache-2.0）：Windows 微信自动化项目，为 `wechatauto-replica` 提供了思路与接口基础。
- **[VB-CABLE](https://vb-audio.com/Cable/)**：可选语音发送使用的虚拟声卡。安装包只附带官方安装程序。

## 许可证

本项目使用 **AGPL-3.0-only**，见 [LICENSE](LICENSE)。允许商业使用；分发修改版或通过网络提供服务时，必须按 AGPL-3.0 提供完整对应源代码，并保留 [NOTICE.md](docs/NOTICE.md) 中的署名。
