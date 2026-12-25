# Whale Girl

[![GitHub release](https://img.shields.io/github/v/release/whalegirl12/whale_girl)](https://github.com/whalegirl12/whale_girl/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](../LICENSE)
[![Node.js](https://img.shields.io/badge/node-%3E%3D22-339933)](https://nodejs.org/)
[![Python](https://img.shields.io/badge/python-3.12-3776AB)](https://www.python.org/)
[![Wechatauto](https://img.shields.io/badge/wechatauto-1.3.0.13-4B8BBE)](https://pypi.org/project/wechatauto-replica/)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D4)

![GitHub Stars](https://img.shields.io/github/stars/whalegirl12/whale_girl?style=flat-square&label=Stars)<br>
![GitHub Commits](https://img.shields.io/github/commit-activity/total/whalegirl12/whale_girl?style=flat-square&label=Commits)

[中文主文档](../README.md)

A local-first AI companion for WeChat. She replies in group chats, remembers what people tell her, sends stickers, voice messages and daily diary entries, learns facts you teach her, and can wear a theme you like. Launching, settings, personas, the knowledge base, plugins and diagnostics all live in one Flutter launcher.

Linux ships a code baseline with a unified Runtime Supervisor, the `whale-linux` CLI, desktop / Xvfb sessions, systemd, and headless / browser Docker; part of the Docker path has been verified. Official Linux support still depends on on-device certification on Ubuntu 24.04: real-account login and messaging, native systemd startup and long-term stability have not been certified yet. See [Linux deployment and acceptance](./linux-deployment.md).

> **Just want to run it?** Download `whale-girl-<version>-setup.exe` from [Releases](https://github.com/whalegirl12/whale_girl/releases/latest).
> The installer includes Node.js, Python 3.12 and the Flutter runtime, so no extra downloads are needed.

## Docker quick start (trial)

Prepare Docker with Linux containers and the Compose plugin, then download and unpack the source that contains `compose.yaml`. **The visual edition is recommended for the first run**: scan the QR code, manage and operate WeChat from one web page. Users upgrading from an older Compose setup should read [keeping your data](./linux-deployment.md#docker-upgrade) first.

- On Windows start Docker Desktop and double-click `docker-start.cmd` in the repository root.
- On Linux run `sh docker-start.sh` in the repository root.

When the console is ready, press `Y` to generate a pairing key, open the address shown in the terminal (default `http://127.0.0.1:8788/`) and paste the `pairingKey` value. The first build downloads dependencies and WeChat online; no installer URL or checksum has to be entered. Only `linux/amd64` is supported. See [Docker installation](./linux-deployment.md#5-docker) for remote connection, the lightweight edition and common errors.

## What it does

- **Group chats and proactive messages** — answers @-mentions and her name, keeps a conversation going while it is alive, may join in occasionally by probability, and can start a new topic after the group goes quiet with configured time windows, silence periods and daily limits. Proactive private-chat care, quiet-group topic starters and reminders are configured on the **Proactive & reminders** page.
- **Three-layer memory** — short-term raw messages, mid-term summaries and events, and long-term facts. Memory is isolated per chat: every turn reads only the current chat and the current speaker, with no automatic cross-chat sharing; she stays quiet when an image or sticker can't be read. The UI only shows counts, never memory text. Set the private / group history limits or clear one conversation's memory under **Persona → Context & memory** (WeChat history, the persona and other chats are untouched).
- **Knowledge base** — a user database separate from automatic memory. Manage entries under **Persona → Context & memory → Knowledge**: add, edit, delete, or import UTF-8 TXT / Markdown documents. You can also teach her in chat with `记住：`, `全局记住：` or `本群记住：`. It supports global, personal and group scopes, and the management API is local-only.
- **Natural delivery** — splits a reply into short bubbles and reduces repetition and templated phrasing.
- **Rich media** — stickers, Moments reading and manual interaction, Markdown diary, voice recognition and voice replies. Stickers use **Smart pick** by default, choosing images by meaning from the built-in library, your own images and enabled sticker packs (ZIP or Marketplace).
- **Web search** — model-native search, DeepSeek / Zhihu search APIs, local Bing / 360 fallback, hot lists and link content extraction.
- **Appearance and themes** — under **Appearance & themes** you pick either the built-in Whale Girl appearance (custom background, colours, blur, opacity and more) or one standalone theme package. Theme packages use Schema 1 and can be colour-only, partial HTML pages or a full HTML interface, with a theme SDK and the npm-free `scripts/theme-dev.js` tool for creating, previewing, validating and packing. A failed theme falls back to native pages, and after updating the same theme ID you can restore the previous version from the installed details.
- **Plugins and extensions** — install feature plugins, persona packs, sticker packs and launcher themes from the Marketplace or a local ZIP. Feature plugins use levels 1–4: for levels 1–3 the capabilities declared in the manifest are confirmed when enabled; level 4 runs with the current Windows user's permissions and is not a sandbox. Manifests declare a minimum client with `minAppVersion` (omitting `maxAppVersion` means "follow the latest version") and can narrow compatibility with `maxAppVersion` or `appCompatibility`; plugins outside the supported range are not loaded or run. Some sensitive capabilities are scoped to the plugin's own tasks within the current grant generation.
- **One control panel and remote control** — Status, Persona, Stickers, Voice, Moments, Proactive & reminders, WeChat bridge, Diagnostics, Plugin Marketplace, Appearance & themes and Settings all live in the launcher. Account cards on **WeChat bridge** switch between multiple logged-in WeChat accounts. The optional phone console, on the same Tailscale network, can start or stop the kernel, restart the bridge and WeChat, view diagnostics and change common settings from a phone browser.

## Requirements

- Windows 10 or 11; Linux is an Ubuntu 24.04 x86_64 code baseline (official support awaits on-device certification)
- A logged-in WeChat 4.x account (a secondary account is recommended)
- One model service, such as DeepSeek, Zhipu GLM, SiliconFlow, Qwen, Doubao, OpenCode, or any OpenAI-compatible endpoint
- Ollama and other local endpoints do not need an API key if they do not require authentication
- Run WeChat and Whale Girl at the same privilege level. Use ordinary Windows permissions for mobile control.
- Install into an **ASCII-only path** such as `D:\whale-girl`; Chinese characters in the path can break WeChat automation

## Install and first run

1. Download `whale-girl-<version>-setup.exe` from [Releases](https://github.com/whalegirl12/whale_girl/releases/latest) and run it.
2. Open the **Whale Girl** desktop shortcut.
3. Open **Settings → API access**, choose a model provider, and enter an API key if required. Ollama and other local endpoints need no key when they don't require authentication. Vision, voice recognition and search can each be configured on their own tabs on the same page.
4. Open **Persona**, fill in her name, how she addresses you, personality and so on, and add one or more owners under **Owner accounts** (WeChat internal IDs are recommended). For long-term material, add or import TXT / Markdown entries under **Context & memory → Knowledge**; the private / group history limits and clearing one conversation's memory are in the same section.
5. Open **WeChat bridge**, select the account, then press **Start**.
6. Wait until the Status page shows both the kernel and the bridge as running, then send a direct message to test a reply.

The installer bundles the Node.js runtime, Python 3.12, `wechatauto`, and the Flutter launcher runtime. Voice sending uses the bundled Python/WinRT path, so the .NET desktop runtime is not required. No `npm install` is required.

For an upgrade, run the installer again. It offers the previous installation directory and lets you choose another location. Back up `data/` and `config.json` first; if you change directories, move your configuration and data yourself. Keep the launcher EXE, its DLLs, and `launcher_runtime/` together.

The phone remote console is an optional install component; keep **Install phone remote control** selected in the installer. In the launcher, tick **Allow phone to start the kernel** on the **Host & remote control** card of the Status page, then pair it following the [phone console guide](../tools/remote-console/README.md). The phone and PC must join the same Tailscale network; when controlling from a phone, run WeChat and Whale Girl with ordinary Windows permissions. The Windows desktop launcher talks to its own kernel over a local named pipe by default ([architecture overview](./架构总览.md)); the phone console also only proxies the kernel on the same computer.

## Main features

| Feature | What it does |
| --- | --- |
| WeChat group replies | Replies to @-mentions and her name; stays out of arguments between others; optional occasional joining and quiet-group topic starters (see [group proactive chat](./群聊主动搭话.md)) |
| Memory | Three layers isolated per chat; only the current chat and current speaker are read; history limits and clearing one chat's memory live under Persona → Context & memory |
| Knowledge base | Global / personal / group scopes, chat teaching and UTF-8 TXT / Markdown import; separate from automatic memory and managed locally only (see [knowledge base](./knowledge-base.md)) |
| Stickers | **Smart pick** by default, choosing from presets, personal images and enabled packs; built-in images carry annotations, your own can be labelled by hand or with the vision model; packs can be imported as ZIP or installed from the Marketplace |
| Moments | Reads the selected account's local cache; manual likes, comments and copying text; auto-like is on by default, and proactive comments, the comment assistant and publishing (OCR experiment, publish now or on a schedule) can be enabled as needed; check the result in WeChat after submitting |
| Diary | At most one Markdown entry per day in `data/diary/YYYY/MM-DD.md`; stored locally only by default |
| Voice | Transcribes incoming voice (DeepSeek ASR or Alibaba Cloud); optional voice replies through BreezeBlue, MiniMax, or SiliconFlow |
| Search | Multiple model and search backends (model-native, DeepSeek / Zhihu, local Bing / 360), falling back as configured when a backend fails |
| Group admin | The owner bound to a WeChat ID verifies the admin spell in a private chat, then can mute, unmute or switch models |
| Reminders and proactive chat | Set reminders, private-chat proactive care, quiet-group topic starters and the group join-in list on the **Proactive & reminders** page; the chance to join in occasionally is under **Settings → Group reply mode** |
| Appearance and themes | Built-in appearance or one theme package; packages can be colour-only, partial HTML or full HTML and are installed from **Plugin Marketplace → Launcher themes** |
| Plugin Marketplace | Manages feature plugins, persona packs, sticker packs and launcher themes; feature plugins have levels 1–4, load within the manifest's compatibility range, and local ZIPs are supported |
| Remote control | Optional phone console over Tailscale to start/stop the kernel, restart bridge and WeChat, view diagnostics and change common settings; switch multiple accounts on the WeChat bridge account cards |
| Diagnostics | Logs, account checks, UIA self-test and update checks |

### Sticker picking, making and sharing

See [Sticker making and sharing](./表情包制作与分享.md) (Chinese) for annotation, local matching tests, the sharing format and updates.

1. Start the kernel and turn on the **Stickers** master switch. On the launcher's **Stickers** page pick images and fill in what each one shows or means; presets already carry meanings, and your own images can be labelled by hand or with the vision model. Images dropped into category folders manually and images added from the launcher both work.
2. Picking uses **Smart pick** by default: it searches presets, personal images and enabled packs locally, gives the chat model at most 3 candidates with short meanings, and replies with text only when nothing fits. **Strict smart** uses a higher threshold and never falls back; **Category pick** chooses randomly within a category. **Local matching test** only shows candidates and sends nothing.
3. When making a pack, fill in ID, version, author and source licence. The exported ZIP contains the original images, current annotations and local retrieval vectors; check that images and text are suitable for sharing before publishing, and exporting never submits anything automatically. A pack holds 1–200 PNG / JPG / GIF / WebP images, up to 4 MiB each, a ZIP up to 16 MiB and up to 32 MiB unpacked.
4. After receiving a ZIP, preview and confirm it under **Stickers → Sticker resources → Import local ZIP**, or browse and install from **Plugin Marketplace → Stickers**. Enabled packs are searched together with your own library; updates need the same ID and author and a higher three-part version. Disabling or uninstalling never deletes your own images or hand-written annotations.

## Updates and stopping

- **Migrating from the old repository:** Older installations still check the old repository. Back up `data/` and `config.json`, then run the installer from Releases over the existing installation once.
- **Update**: open **Check for updates** in the launcher. It reads `release-manifest.json`, downloads the official installer, verifies SHA256, and installs over the old version. `data/` and `config.json` are preserved.
- **Stop**: press **Stop** in the launcher, then close it. The kernel and bridge stop together.
- **Optional cleanup**: after closing the launcher, run `powershell -File scripts\stop-all.ps1` if a process is left behind. It writes `data\PAUSED` so nothing restarts automatically.
- **Resume**: open `WhaleLauncher.exe` and press **Start**; the pause marker is cleared.

## Configuration

Launcher settings in `data/settings.json` take precedence over `config.json`. Save the admin spell under **Settings → Admin spell**; the owner bound to a WeChat ID must then verify it in a private chat. It does not require Windows administrator privileges.

Most settings live in the launcher's **Settings** page. Advanced users can edit `config.json` directly. The template is [`config/config.example.json`](../config/config.example.json); `config.json` is git-ignored.

| Field | Meaning |
| --- | --- |
| `provider` / `deepseek.apiKey` | Model provider and key |
| `persona.master.names` / `persona.master.wxids` | Owner names and WeChat internal IDs (multiple owners can also be added on the Persona page) |
| `gateway.wechat.inboundToken` | Bridge token; change it from the default |
| `group.requireAt` | Whether group messages must @ the bot first |
| `chat.privateMaxChars` | Reply length limit |
| `diary.enabled` / `diary.time` | Daily diary switch and generation time |

The full field list is in [`docs/设置说明.md`](./设置说明.md). Owner and admin rules are explained there as well.

## Plugins and themes

The Plugin Marketplace gets its catalogue and packages from [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins); compatible ZIPs you already have can be imported with **Plugin Marketplace → Install from local**. The Marketplace contains feature plugins, persona packs, sticker packs and launcher themes.

Feature plugins use a 1–4 level permission model: for levels 1–3 the capabilities declared in the manifest are confirmed when the plugin is enabled; level 4 (LV.4) runs with the current Windows user's permissions and is not a sandbox. A manifest can declare a minimum client version with `minAppVersion` (omitting `maxAppVersion` means "follow the latest version"), or narrow the range with `maxAppVersion` / `appCompatibility`; plugins outside the supported range are not loaded or run after a client upgrade. Some sensitive capabilities are isolated by ownership: for example, plugin reminder list / cancel and Moments results can only reach tasks created by the same plugin within the current grant generation. Installing only stores files; it does not grant permission or enable the plugin.

Themes do not use the feature-plugin levels 1–4. Install them from **Plugin Marketplace → Launcher themes**, then choose one or the built-in appearance under **Appearance & themes** in the sidebar. Themes use Schema 1 and can be colour-only, partial HTML pages or a full HTML interface; a full theme reads host status through the theme SDK, calls restricted business operations only after separate confirmation, and keeps its own isolated settings storage. The `scripts/theme-dev.js` tool creates, previews, validates and packs theme projects; see [theme system](./主题.md) and the [theme development guide](../launcher_flutter/docs/theme-development.md).

Check the source, permissions and plugin description before installing or enabling anything; see the [plugin disclaimer](./插件免责声明.md) for third-party risk and liability boundaries.

Use the official [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author) with a coding AI to make plugins, themes or sticker packs. The [plugin author guide](./插件作者入门.md) contains a copyable prompt.

## Documentation

Most linked guides are in Chinese.

### Usage and features

| Document | Contents |
| --- | --- |
| [Settings](./设置说明.md) | All configuration fields, defaults and admin commands |
| [Persona settings, packing and sharing](./人设打包与分享.md) | Personas and presets, owner accounts, prompts and what a data-only pack contains |
| [Knowledge base](./knowledge-base.md) | Persona-page knowledge: chat teaching, scopes, TXT / Markdown import and limits |
| [Memory system](./记忆系统.md) | Three-layer memory, per-chat isolation, history limits and clearing memory |
| [Theme system](./主题.md) | Built-in appearance vs theme packages, Schema 1, installing/updating and development entry points |
| [Theme development guide](../launcher_flutter/docs/theme-development.md) | HTML theme development, five templates, preview, validation and packing |
| [Proactive group chat](./群聊主动搭话.md) | Occasional joining, quiet-group topic starters, time windows, limits and receipts |
| [Connecting WeChat](./接入微信.md) | WeChat bridge, UIA, switching accounts / multi-instance, image reading and troubleshooting |
| [Background WeChat sending](./微信消息后台发送.md) | Background send channels, limits and fallbacks |
| [Sticker making and sharing](./表情包制作与分享.md) | Image annotations, smart picking, pack making, installing and updates |
| [Moments](./朋友圈实现.md) | Moments cache reading, manual interaction and automation policy |
| [Diary](./日记功能.md) | Diary generation, file location and troubleshooting |
| [Search module](./搜索模块.md) | Search sources, routing and relevance rules |
| [Announcements and notifications](./公告与通知.md) | Read-only remote announcements: sources, arbitration and display |
| [Phone remote console](../tools/remote-console/README.md) | Tailscale pairing, remote features and network boundary |

### Plugins and agents

| Document | Contents |
| --- | --- |
| [Plugin download guide](./插件下载指南.md) | Marketplace / local install, update, enable and remove |
| [Plugin Marketplace spec](./插件市场规范.md) | Marketplace contents, permission levels, compatibility range, source checks and risks |
| [Plugin security checks](./插件安全检测.md) | What marketplace checks and traceability can prove |
| [Plugin disclaimer](./插件免责声明.md) | Third-party plugin risks and liability boundaries |
| [Plugin author guide](./插件作者入门.md) | Install the official whale-plugin-author skill |
| [Agent tool chain](./Agent工具链.md) | Personal agent tools available in chat and their gates |
| [Read-only agent plugin tools](./只读Agent插件工具.md) | Conditions for exposing plugin read-only tools to the chat agent |

### Updates, security and troubleshooting

| Document | Contents |
| --- | --- |
| [Download and verification](./DOWNLOAD.md) | Installers, slim packages, SHA-256 verification and over-install |
| [Forced updates and circuit breaker](./强制更新与熔断.md) | Forced-update lists, circuit breaker and legacy protocol compatibility |
| [Code signing policy](./CODE_SIGNING_POLICY.md) | Signing flow, authority and verification |
| [Privacy policy](./PRIVACY.md) | Local data, what leaves the machine and how to delete it |
| [Third-party notices](./NOTICE.md) | Character asset sources and third-party licences |
| [Feature log troubleshooting](./功能日志.md) | Log tags on the Diagnostics page and troubleshooting steps |
| [Changelog](./CHANGELOG.md) | Complete Windows main-line history |
| [Linux changelog](./linux/CHANGELOG.md) / [Docker changelog](./docker/CHANGELOG.md) | Independent release lines |
| [Fixed issues and regressions](./BUGS.md) | Fixed issues and regression test records |

### Architecture and development

| Document | Contents |
| --- | --- |
| [Architecture overview](./架构总览.md) | Kernel, bridge, launcher, local connections and data flow |
| [Capability contract spec](./能力契约规范.md) | Host capabilities, permissions, authorization and task ownership |
| [Unified scheduling spec](./统一调度规范.md) | Message scheduling, idempotency boundaries and local admin routes |
| [GATEWAY protocol](./GATEWAY.md) | External gateway callbacks, authentication and remote-access boundary |
| [Linux deployment and acceptance](./linux-deployment.md) | Profiles, CLI, systemd, Docker, backup, migration and certification gates |
| [Packaging and signing](./打包与签名.md) | Build, packaging, signing and release steps |
| [Contributing guide](../CONTRIBUTING.md) | Local development, test commands, commit format and PR flow |
| [Flutter launcher README](../launcher_flutter/README.md) | Launcher structure, build and tests |
| [Theme package protocol](../launcher_flutter/docs/theme-packages.md) · [Theme SDK](../launcher_flutter/docs/theme-sdk.md) · [Theme SDK runtime control and storage](../launcher_flutter/docs/theme-sdk-operations.md) · [Theme business interface map](../launcher_flutter/docs/theme-business-interfaces.md) | Advanced references for theme authors |
| [WeChat bridge module map](../bridge/README.md) · [Linux runtime and WeChat bridge](../bridge_linux/README.md) | Development notes for the bridge and Linux runtime |

## Project structure

```
whale-girl/                        # repository layout; runtime data is never committed
├─ server.js                       # HTTP server and webhooks
├─ WhaleLauncher.exe               # graphical entry point
├─ package.json
├─ release-manifest.json
├─ README.md                       # main documentation (Chinese)
├─ CONTRIBUTING.md
├─ AGENTS.md
├─ LICENSE
├─ .gitignore
├─ .gitattributes
├─ config/                         # configuration template
├─ src/                            # Node.js kernel
├─ assets/                         # persona presets and lexicons
├─ bridge/                         # Windows WeChat bridge
├─ bridge_linux/                   # Linux bridge source
├─ linux/                          # Linux supervisor, CLI, systemd and release gates
├─ installer/linux/                # native server, Docker and Selkies deployment
├─ installer/                      # Windows installer
├─ launcher_flutter/               # Flutter launcher source (includes examples/)
├─ launcher/                       # historical WPF reference
├─ tools/remote-console/           # optional phone remote console
├─ scripts/                        # build and maintenance scripts
├─ docs/                           # project documentation and this English README
├─ website/                        # static project site
├─ vendor/                         # pinned wechatauto
└─ tests/                          # automated tests
```

Not committed; generated at runtime: `data/` (keys, memory and logs), `runtime/` (bundled Node and Python), `artifacts/` (build output), and `config.json` (local configuration).

## Development

Development, tests, packaging and release steps are in [CONTRIBUTING.md](../CONTRIBUTING.md). The kernel uses CommonJS with zero npm runtime dependencies; Node.js 22 or newer is required (releases use 24.24.0), the WeChat bridge also needs Python 3.12, and the Flutter launcher needs the Flutter SDK.

```powershell
npm test                                # full Node tests (node --test)
node tests/<name>.test.js               # run one test file
python -m unittest discover -s tests -p "test_*.py"   # Python bridge tests
node scripts/check-layers.js            # layering and dependency-cycle check
node scripts/release-check.js           # release self-check
node scripts/privacy-scan.js .          # privacy and secret scan
npm run ci                              # local CI aggregate (Node / Python / Flutter)
```

Run `flutter analyze` and `flutter test` in `launcher_flutter/` for the launcher; build a Windows release from the repository root with `pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version <version>`. Theme development needs only Node 22+ and no npm installation:

```sh
node scripts/theme-dev.js init ../my-theme full   # templates: minimal / color / partial / full / light
node scripts/theme-dev.js validate ../my-theme
node scripts/theme-dev.js pack ../my-theme artifacts/my-theme.zip
node scripts/theme-dev.js serve ../my-theme 4173 # local preview
```

See [CONTRIBUTING.md](../CONTRIBUTING.md) for the commit message format and release flow, and [BUGS](./BUGS.md) for historical issues and regressions.

## Security and privacy

When you use a cloud model, the conversation context needed for replies is sent to the provider you configure.

### Third-party plugin disclaimer

Community plugins are developed and maintained by their respective authors. Marketplace listing, checksums, scans or reviews do not guarantee that a plugin is free of malware or vulnerabilities, and do not constitute a security endorsement. Local ZIP packages have not gone through marketplace submission checks.

Plugins may cause privacy leaks, data loss, crashes, unintended messages, account restrictions or third-party service charges. Check the source, version and permissions, back up important data and test carefully before enabling a plugin. Stop or uninstall suspicious plugins and report the plugin ID and version. Uninstalling cannot undo messages already sent or data already disclosed.

To the extent permitted by applicable law, third-party plugins are provided as-is without additional warranties from the Whale Girl project or marketplace maintainers; liability remains subject to applicable law and any express agreement. This notice does not waive users' statutory rights or exclude liabilities that cannot legally be excluded, and does not replace security controls or review. Read the [full plugin disclaimer](./插件免责声明.md), also available inside the marketplace.

- In HTTP mode, the API binds to `127.0.0.1:8787` by default. **Never expose it to the internet**; there is no login layer. The Windows desktop launcher uses a local-only named pipe by default; the phone remote console also only proxies the kernel on the same computer, through Tailscale and a pairing key. The knowledge-base management API accepts loopback requests only.
- `data/` and `config.json` are git-ignored. Never commit API keys, WeChat IDs, group IDs, or chat history.
- The bridge uses UI automation and reads the local WeChat database. It does not patch WeChat or inject code, but it may still violate WeChat's terms of service. Use it at your own risk.
- Replies are generated by a model. Be careful with automatic replies in public groups; all management commands require the admin spell.
- Level 4 plugins run with the current Windows user's permissions and are not a sandbox. Themes may contain author-supplied HTML / CSS / JavaScript; only apply themes from sources you trust. Plugin privacy risks and the limits of marketplace checks are covered in the [plugin disclaimer](./插件免责声明.md).
- Privacy policy: [`docs/PRIVACY.md`](./PRIVACY.md).

## Download

Only download installers from **GitHub Releases**: <https://github.com/whalegirl12/whale_girl/releases>. Checksums and verification commands are in [`docs/DOWNLOAD.md`](./DOWNLOAD.md).

## Code signing policy

Current release builds are **not signed yet**, so Windows may show "Unknown publisher". Verify `SHA256SUMS.txt` from the release before installing. The signing policy is in [`docs/CODE_SIGNING_POLICY.md`](./CODE_SIGNING_POLICY.md); the privacy policy is in [`docs/PRIVACY.md`](./PRIVACY.md).

## Acknowledgements

- **Character author 上善无形** — the Whale Girl icon is a derivative work based on their original character. See [`docs/NOTICE.md`](./NOTICE.md).
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)** (Apache-2.0) — Windows WeChat 4.x automation library. A pinned copy lives in `vendor/wechatauto/`; build-time and runtime patches are kept outside the upstream source.
- **[wxauto](https://github.com/cluic/wxauto)** (Apache-2.0) — the original Windows WeChat automation project whose approach inspired `wechatauto-replica`.
- **[VB-CABLE](https://vb-audio.com/Cable/)** — virtual audio cable used by optional voice sending; the installer only ships the official driver installer.

## License

**AGPL-3.0-only** — see [LICENSE](../LICENSE). Commercial use is allowed, but modified versions distributed or offered over a network must provide the complete corresponding source code and keep the attribution in [`docs/NOTICE.md`](./NOTICE.md).
