# Whale Girl

> **[Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl) is back online.** Use the main repository for [new releases](https://github.com/Banan1cee/whale_girl/releases/latest), [issues](https://github.com/Banan1cee/whale_girl/issues) and [pull requests](https://github.com/Banan1cee/whale_girl/pulls). This repository retains [historical downloads](https://github.com/whalegirl12/whale_girl/releases), code and discussions. No reinstall is needed for 4.6.3.

[![GitHub release](https://img.shields.io/github/v/release/Banan1cee/whale_girl)](https://github.com/Banan1cee/whale_girl/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](../LICENSE)
[![Node.js](https://img.shields.io/badge/node-%3E%3D18-339933)](https://nodejs.org/)
[![Python](https://img.shields.io/badge/python-3.12-3776AB)](https://www.python.org/)
[![Wechatauto](https://img.shields.io/badge/wechatauto-1.3.0.10-4B8BBE)](https://pypi.org/project/wechatauto-replica/)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D4)

![GitHub Stars](https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&label=Stars)<br>
![GitHub Commits](https://img.shields.io/github/commit-activity/total/Banan1cee/whale_girl?style=flat-square&label=Commits)

[中文主文档](../README.md)

A local-first AI companion for WeChat. She replies in group chats, remembers what people tell her, and can also send stickers, voice messages, and daily diary entries.

Everything is controlled from the Flutter launcher. On Windows the launcher uses a local named pipe by default. Set `WHALE_DESKTOP_HTTP=1` before starting the launcher to enable HTTP integrations. The optional phone console runs separately; see [its setup guide](../tools/remote-console/README.md).

> **Just want to run it?** Download `whale-girl-*-setup.exe` from [Releases](https://github.com/Banan1cee/whale_girl/releases/latest).
> The installer includes Node.js, Python 3.12 and the Flutter runtime, so no extra downloads are needed.

## What it does

- **WeChat replies** — answers @-mentions and her name in groups, keeps a conversation going while it is alive, and stays quiet when the topic ends.
- **Memory** — records facts from private chats, compresses older group history, and stays silent when an image or sticker cannot be read.
- **Human-like delivery** — splits a reply into short bubbles, avoids trailing punctuation, and rewrites repeated or parroted replies once.
- **Extras** — stickers, Moments reading and manual interaction, Markdown diary, voice replies, web search, hot lists, and basic group admin.
- **One control panel** — start, stop, configure, and diagnose everything from `WhaleLauncher.exe`.

## Requirements

- Windows 10 or 11
- A logged-in WeChat 4.x account (a secondary account is recommended)
- One model service, such as DeepSeek, Zhipu GLM, SiliconFlow, Qwen, Doubao, OpenCode, or any OpenAI-compatible endpoint
- Ollama and other local endpoints do not need an API key if they do not require authentication
- Run WeChat and Whale Girl at the same privilege level. Use ordinary Windows permissions for mobile control.
- Install into an **ASCII-only path** such as `D:\whale-girl`; Chinese characters in the path can break WeChat automation

## Install and first run

1. Download `whale-girl-*-setup.exe` from [Releases](https://github.com/Banan1cee/whale_girl/releases/latest) and run it.
2. Open the **Whale Girl** desktop shortcut.
3. In the launcher, open **Settings**, choose a model provider, and enter an API key if required.
4. Open **WeChat bridge**, select the account, then press **Start**.
5. Wait until the Status page shows both the kernel and the bridge as running.

The installer bundles the Node.js runtime, Python 3.12, `wechatauto`, and the Flutter launcher runtime. Voice sending uses the bundled Python/WinRT path, so the .NET desktop runtime is no longer required. No `npm install` is required.

For an upgrade, run the installer again. It offers the previous installation directory and lets you choose another location. Back up `data/` and `config.json` first; if you change directories, move your configuration and data yourself. Keep the launcher EXE, DLLs, and `launcher_runtime/` together.

The optional mobile console is installed under `手机远程控制`. Follow its [setup guide](../tools/remote-console/README.md) to connect over Tailscale.

## Main features

| Feature | What it does |
| --- | --- |
| WeChat group replies | Replies to @-mentions and her name; ignores unrelated arguments |
| Memory | Remembers owner facts and compresses old group conversations |
| Stickers | Built-in stickers plus custom categories; sending is off by default |
| Moments | Reads the selected account's local cache; manual like, comment, and copy-draft |
| Diary | Writes at most one Markdown entry per day to `data/diary/YYYY/MM-DD.md` |
| Voice | Transcribes incoming voice (DeepSeek ASR or Alibaba Cloud); optional voice replies through BreezeBlue, MiniMax, or SiliconFlow |
| Search | Model-driven search agent: official `deepseek-flash` uses native search, DeepSeek Pro follows the DeepSeek search API, Qwen 3.7/3.8/4.0 use Qwen server-side search, and other models use saved DS/Qwen search backends or local Bing/360 |
| Group admin | Mute or unmute members or switch models after verifying the admin passphrase in a direct chat |
| Personas, reminders, and check-ins | Customize and share personas; configure reminders and proactive messages |
| Diagnostics | Built-in logs, account checks, UIA self-test, and update checks |

Detailed behavior and configuration are documented under [`docs/`](./).

## Updates and stopping

- **Migrating from the old repository:** Older installations still check the old repository. Back up `data/` and `config.json`, then run the installer from Releases over the existing installation once.
- **Update**: open **Check for updates** in the launcher. It reads `release-manifest.json`, downloads the official installer, verifies SHA256, and installs over the old version. `data/` and `config.json` are preserved.
- **Stop**: press **Stop** in the launcher, then close it. The kernel and bridge stop together.
- **Optional cleanup**: after closing the launcher, run `powershell -File scripts\stop-all.ps1` if a process is left behind. It writes `data\PAUSED` so nothing restarts automatically.
- **Resume**: open `WhaleLauncher.exe` and press **Start**; the pause marker is cleared.

## Configuration

Launcher settings in `data/settings.json` take precedence over `config.json`. Set the moderation passphrase in the launcher. The linked owner must verify it in a direct chat; it does not require Windows administrator privileges.

Most settings live in the launcher's **Settings** page. Advanced users can edit `config.json` directly. The template is [`config/config.example.json`](../config/config.example.json); `config.json` is git-ignored.

| Field | Meaning |
| --- | --- |
| `provider` / `deepseek.apiKey` | Model provider and key |
| `persona.master.names` / `persona.master.wxids` | Who counts as the owner |
| `gateway.wechat.inboundToken` | Bridge token; change it from the default |
| `group.requireAt` | Whether group messages must @ the bot first |
| `chat.privateMaxChars` | Reply length limit |
| `diary.enabled` / `diary.time` | Daily diary switch and generation time |

The full field list is in [`docs/设置说明.md`](./设置说明.md). Owner and admin rules are explained there as well.

## Plugins and themes

Use the Plugin Marketplace to install plugins and standalone themes, and the Installed tab to enable or configure them. Compatible ZIP files can be imported directly. Check the source and required permissions before enabling them. See the [installation guide](./插件下载指南.md) and [disclaimer](./插件免责声明.md).

### Make a plugin with AI

Use the official [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author) with a coding AI. The [download guide](./插件作者入门.md) contains a copyable prompt for installing the skill. The skill lives in the coding AI tool, not in Whale Girl.

## Documentation

Most linked guides are in Chinese.

| Document | Contents |
| --- | --- |
| [`docs/设置说明.md`](./设置说明.md) | All configuration fields and admin commands |
| [`docs/人设打包与分享.md`](./人设打包与分享.md) | Persona settings, prompts, and data-only sharing |
| [`docs/接入微信.md`](./接入微信.md) | WeChat bridge, UIA elevation, multi-account notes |
| [`docs/日记功能.md`](./日记功能.md) | Diary behavior and troubleshooting |
| [`docs/朋友圈实现.md`](./朋友圈实现.md) | Moments cache, reading, and manual interaction |
| [`docs/搜索模块.md`](./搜索模块.md) | Search sources and relevance rules |
| [`docs/维护手册.md`](./维护手册.md) | Recovery, logs, backup, and factory reset |
| [`docs/架构总览.md`](./架构总览.md) | Kernel, bridge, launcher, and data flow |
| [`docs/打包与签名.md`](./打包与签名.md) | Build, packaging, signing, and release steps |
| [`docs/插件作者入门.md`](./插件作者入门.md) | Download the official plugin-author skill for a coding AI |
| [`docs/插件市场规范.md`](./插件市场规范.md) | Marketplace install, permissions, source checks, and risk |
| [`docs/插件安全检测.md`](./插件安全检测.md) | What marketplace checks and traceability can prove |
| [`docs/插件下载指南.md`](./插件下载指南.md) | Install, update, enable, and remove plugins |
| [`docs/CHANGELOG.md`](./CHANGELOG.md) | Complete Windows main-line history, including 4.4 Flutter and 4.5 stickers |
| [`docs/linux/CHANGELOG.md`](./linux/CHANGELOG.md) | Independent Linux release line |
| [`docs/docker/CHANGELOG.md`](./docker/CHANGELOG.md) | Independent Docker release line |

## Project structure

```
whale-girl/                        # repository layout; runtime data is never committed
├─ server.js                       # HTTP server and webhooks
├─ WhaleLauncher.exe               # the only GUI entry point
├─ package.json
├─ release-manifest.json
├─ README.md                       # this file
├─ CONTRIBUTING.md
├─ AGENTS.md
├─ LICENSE
├─ .gitignore
├─ .gitattributes
├─ .github/                        # CI and releases
├─ config/
│  └─ config.example.json          # configuration template
├─ src/                            # Node.js kernel
│  ├─ adapters/                    # outbound integrations
│  ├─ core/                        # decisions and parsing
│  ├─ http/                        # routes and security gates
│  ├─ infra/                       # configuration and infrastructure
│  ├─ llm/                         # model client
│  ├─ memory/                      # memory and token budget
│  ├─ persona/                     # persona and prompts
│  ├─ pipeline/                    # message orchestration
│  └─ services/                    # stateful services
├─ bridge/                         # Python bridge
├─ bridge_linux/                   # Linux bridge source
├─ launcher/                       # historical WPF reference
├─ launcher_flutter/               # Flutter launcher source
├─ installer/                      # Inno Setup (bundled compiler)
├─ scripts/                        # build and maintenance scripts
├─ assets/                         # persona presets and lexicons
├─ docs/                           # documentation
├─ website/                        # static project site
├─ vendor/                         # pinned wechatauto source
└─ tests/                          # tests
```

Not committed; generated at runtime: `data/` (keys, memory, logs), `runtime/` (bundled Node and Python), `artifacts/` (build output), and `config.json` (local configuration).

## Development

Development, tests, packaging, and release steps are in [CONTRIBUTING.md](../CONTRIBUTING.md).
The kernel uses CommonJS and has zero npm runtime dependencies. Tests run with `node tests/<name>.test.js`; see [`docs/回归测试覆盖对照.md`](./回归测试覆盖对照.md) for coverage notes.

## Security and privacy

When you use a cloud model, the conversation context needed for replies is sent to the provider you configure.

### Third-party plugin disclaimer

Community plugins are developed and maintained by their respective authors. Marketplace listing, checksums, scans or reviews do not guarantee that a plugin is free of malware or vulnerabilities, and do not constitute a security endorsement. Local ZIP packages have not gone through marketplace submission checks.

Plugins may cause privacy leaks, data loss, crashes, unintended messages, account restrictions or third-party service charges. Check the source, version and permissions, back up important data and test carefully before enabling a plugin. Stop or uninstall suspicious plugins and report the plugin ID and version. Uninstalling cannot undo messages already sent or data already disclosed.

To the extent permitted by applicable law, third-party plugins are provided as-is without additional warranties from the Whale Girl project or marketplace maintainers; liability remains subject to applicable law and any express agreement. This notice does not waive users' statutory rights or exclude liabilities that cannot legally be excluded, and does not replace security controls or review. Read the [full plugin disclaimer](./插件免责声明.md), also available inside the marketplace.

- In HTTP mode, the API binds to `127.0.0.1:8787` by default. **Never expose it to the internet**; there is no login layer.
- `data/` and `config.json` are git-ignored. Never commit API keys, WeChat IDs, group IDs, or chat history.
- The bridge uses UI automation and reads the local WeChat database. It does not patch WeChat or inject code, but it may still violate WeChat's terms of service. Use it at your own risk.
- Replies are generated by a model. Be careful with automatic replies in public groups; all management commands require the admin spell.
- Privacy policy: [`docs/PRIVACY.md`](./PRIVACY.md).

## Download

Only download installers from **GitHub Releases**: <https://github.com/Banan1cee/whale_girl/releases>. Checksums and verification commands are in [`docs/DOWNLOAD.md`](./DOWNLOAD.md).

## Code signing policy

Current release builds are **not signed yet**, so Windows may show "Unknown publisher". Verify `SHA256SUMS.txt` from the release before installing. The signing policy is in [`docs/CODE_SIGNING_POLICY.md`](./CODE_SIGNING_POLICY.md); the privacy policy is in [`docs/PRIVACY.md`](./PRIVACY.md).


## Acknowledgements

- **Character author 上善无形** — the Whale Girl icon is a derivative work based on their original character. See [`docs/NOTICE.md`](./NOTICE.md).
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)** (Apache-2.0) — Windows WeChat 4.x automation library. A pinned copy lives in `vendor/wechatauto/`; build-time and runtime patches are kept outside the upstream source.
- **[wxauto](https://github.com/cluic/wxauto)** (Apache-2.0) — the original Windows WeChat automation project whose approach inspired `wechatauto-replica`.
- **[VB-CABLE](https://vb-audio.com/Cable/)** — virtual audio cable used by optional voice sending; the installer only ships the official driver installer.

## License

**AGPL-3.0-only** — see [LICENSE](../LICENSE). Commercial use is allowed, but modified versions distributed or offered over a network must provide the complete corresponding source. Keep the attribution in [`docs/NOTICE.md`](./NOTICE.md).
