# 审计发现修复记录（工作树，未提交）

> 基线：`main` @ `f2fa0a3c`。审计阶段只读；随后按「查到就修」把确认的问题直接改在工作树，**未 commit、未 push、未建 PR**。
> 级别沿用审计报告口径；「已修」= 有代码改动且对应回归/测试已跑；「已收口」= 代码/文档/默认开关已按证据降级或明确预留；「未改」= 待契约/实机或本轮不做的系统性项。

## 1. 第一批发现（01/02/03 报告）的最终状态

| 原 ID | 级别 | 状态 | 处理与证据 |
|---|---|---|---|
| M-01 | P1 | **已修** | `server.js` teardown 先同步发出 `runtime.pluginLifecycle.stop()`（投递 `app.stop@1`），再关闭 `capabilities/scheduler` 准入并排空；在途 stop 被 `providerActive` 排空等待完成。新增用例 `tests/plugin-lifecycle.test.js:182-194`（停机仍投递 stop、同时 `invokeHost` 被拒 `capability_shutdown`）。`node tests/plugin-lifecycle.test.js` → **7 pass / 0 fail**；`refactor-t18-service-lifecycle` 3/3、`unified-capability-dispatcher` 13/13、`d-package-teardown` 4/4、`d-package-startup-rollback` 2/2、`durable-replay` 6/6 全通过。 |
| M-04 | P2 | **已修** | `src/pipeline/bot.js`：`searchForChat(input, {route, signal, force})` 透传 `force: force === true`；`mustSearch` 路径及插件失败回退传 `force: mustSearch`、`signal: turn.signal`（回退时 signal 也传）。`tests/search-bot.test.js` 改为真实 `searchService.search` + fake websearch，断言 Agent 时效统计不调用路由 LLM。14/14 通过。 |
| M-04b | P2 | **已修** | 同上两处透传本轮 `turn.signal`；新增用例断言取消后立即返回 `{action:'ignore',reason:'cancelled'}`、不调用生成。`tests/search-bot.test.js` 14/14、`gateway-turn-signal` 11/11 通过。 |
| M-05 | P2 | **已修** | `src/pipeline/bot.js`：每轮 decision 经 `requestContextFor()` 绑定一个 `llm.createRequestContext()`（WeakMap，不污染返回结构），贯穿 `complete`/`stream`/Agent 循环/复读重写/降窗重试；`generate()`、`_handleReply()` 与 Agent 结算改为 `usageSince(mark,'chat',requestId)`。`src/pipeline/usage.js:112-129` 仅在传入非空 `requestId` 时按 `usage.requestId` 过滤，未传保持旧口径。新增 `tests/bot-usage-isolation.test.js` 4/4（并发两会话真实 DeepSeekClient + 本地假 HTTP、Agent 多步共用身份、重试、流式）；`tests/refactor-t02-request-usage.test.js` 7/7、`usage-display` 8/8 通过。 |
| M-06 | P2 | **已修** | `src/services/budget.js`：新增 `BILLING_TIME_ZONE='Asia/Shanghai'`，`estimate()` 不再接收调用方 `timeZone`（旧调用方传了也忽略），始终按账单时区 `pricingFor(provider, model, now)`；响应新增顶层 `band`（peak/idle/null），原 `pricing/cost` 两档结构保留。`src/http/routes/budget.js` 不再传 `env.timezone`。`tests/budget-estimate.test.js` 11/11（含固定 `now` 北京高峰/纽约谷时、真实 HTTP 路由与 usage 金额同档断言）。 |
| M-02 | P2 | **已收口（明确为预留）** | `docs/统一调度规范.md` 持久任务节新增「预留 API，尚无生产生产者」说明，指出内置流程不会写 `host-tasks.jsonl`；`src/app.js` 删除无读取者的 `runtime.durableStore` 死字段，保留 dispatcher 与测试能力。未新增生产者（需先定哪些能力可跨重启重放与授权冻结策略）。 |
| M-03 | P2 | **已彻底删除（后续按用户要求升级处理，见 §4）** | 先默认关闭注入，后用户明确要求删除共享池：`src/memory/sharedStore.js`、`src/memory/scope.js`、`tests/memory-v2-shared.test.js` 删除；`Store` 的 `sharedFor/promoteFact/revokeShared/audienceOf/_resolveMentionUids`、`memory/index.js` 的 `renderShared`/共享注入/转发函数、`record.js` 的 `shared:` scope/`audience`/`visibleTo`、`bot.js` 的 `sharedPool`、`features.js`/文档中的共享池说明一并移除。自动记忆只读当前聊天当前说话人的内容。所有 memory-v2 测试与 `check-layers` 通过（224 文件无环）。 |
| M-07 | P3 | **已收口（文档/注释）** | `src/memory/index.js` 文件头与 `consolidate/forget` 注释改为如实说明：这两个是固定返回 `not_implemented` 的占位，pipeline 实际仍直接调用记忆子模块；不再写「pipeline 只 import 这一个文件」。无功能改动。 |
| M-08 | P3 | **已修** | `src/pipeline/agentLoop.js` 新增错误类别净化：仅接受 `/^[A-Za-z][A-Za-z0-9_]{0,39}$/` 的 `err.code`（否则 `err.name`，再否则 `unknown`），debug 日志追加 `code=<category>`，绝不记录 message/stack/参数/正文；模型仍收到 `{"error":"tool_failed"}`。`tests/agent-loop.test.js` 24/24（新增脱敏类别用例）。 |
| M-09 | P3 | 未改（待外部确认） | `pluginSdk.js` / `stickerLibraryLocal.js` 仓库内仍只被测试引用；是否外部工具/旧包依赖不可由本仓证明，不删除，报告已列待确认。 |
| M-10 | P3 | 未改（记录） | `configPatch.js ↔ persona/store.js` 的按需 require 循环仍在；当前有测试覆盖、无运行故障，重构留排期。 |
| M-11 | P3 | **部分修复** | 运行期 `read()` 已改用 `pluginProtocol.validateAppVersion` 同一判定（见 C-04）；两套校验的其余字段规则差异矩阵仍在 `04-capabilities.md` §3（C-06），未做全量统一。 |
| M-12 | P3 | 未改（有意例外） | 路由直调 store/service 多为注释声明的本机管理豁免，属分层取舍，未改。 |
| M-13 | P3 | 未改（待产品契约） | 插件归属语义同 `04-capabilities.md` C-07：`reminders.list/cancel@1`、`moments.result@1` 是「全量管理能力」还是「仅本人任务」需先定契约，避免单方面收紧/放开。 |
| KCOMM-P2-01 | P2 | 未改（边界说明） | HTTP 2 MiB 请求体上限为设计边界；需要客户端正确接收 413，报告已列验证建议，未在验证前调整数值。 |
| KCOMM-P2-02 | P2 | 未改（设计边界） | 幂等/关闭闸门只保证进程内，文档已写明；需业务回执语义兜底，报告列为验证缺口。 |
| KCOMM-P3-01 | P3 | 不改 | `dryRun`/本地桥接语义属正常路径，未发现误报送达的消费方。 |
| KCOMM-P3-02 | P3 | **已修** | `src/services/pluginProtocolRegistry.json` 删除四级白名单重复的 `message.sendImage@1`（：121）；`levels.4.calls` 50 项全部唯一；`plugin-sdk-catalog` 6/6、`plugin-protocol-matrix` 2/2 通过。 |
| KCOMM-P3-03 | P3 | 未改（设计） | trace 写失败静默是避免阻断回复的有意设计；可观测性建议留待后续。 |
| KCOMM-P3-04 | P3 | 未改（记录） | `/healthz` 语义保持，监控建议读 `/api/status` + 心跳；未改变探针方法兼容性。 |
| X-01 | P2 | **已修（含后续 L-01/L-02 补漏）** | `src/adapters/gateway.js:471-475` `status()` 保留平铺字段并新增嵌套 `stats:{...this.stats}` 快照；`tests/gateway-status-stats.test.js` 2/2。**真实 UI 路径的二次修复**见下文 L-01/L-02。 |
| X-02 | P3 | 未改（待 Linux 实机） | Linux 桥 `bridge_linux/daemon.py:1461-1473` 的入站载荷缺结构化寻址字段；正文 `@别名` 仍可经内核 `clean.atMe` 唤醒，引用回复/`mentioned_names` 守卫退化。无 Ubuntu + 微信实机环境，不盲改字段推导，报告保留待确认。 |
| X-03 | P3 | **已修** | `bridge/receiver_mixin.py` webhook 读超时从 `(10, None)` 改为 `(10, 620)`（内核单轮最大 600 秒 + 20 秒余量，超时后不重发正文）；`tests/test_moments_foreground_guard.py` 断言同步并更名，`python tests/test_moments_foreground_guard.py` → 3 tests OK。 |
| X-04 | P3 | **部分修复** | `src/http/routes/care.js`：消耗模型/写会话的 `GET /api/care`、`POST /api/care/sent` 统一要求「回环 + 桥接 token」；只读 `GET /api/care/due` 明确保留为回环即可读（启动器状态页 `launcher_flutter/lib/ui/pages/status_page.dart:76` 无 token 调用，若也强制会打坏界面，已核对）。`bridge/loop_mixin.py` 三条 care 调用统一带 `x-whale-bridge` 与 `x-bot-token`。`tests/care.test.js` 19/19、`group-l1l3` 11/11、`python tests/test_care_bridge_auth.py` 2 tests OK。其余：启动器/远程控制台直连仅支持本机回环，未增加远程 token 路径（按现有产品定位，记录在 02 报告）。 |

## 2. 第二批只读审计（04 能力契约 / 05 启动器字段）新发现及修复

### 2.1 能力契约（04-capabilities.md）

| ID | 级别 | 状态 | 处理与验证 |
|---|---|---|---|
| **C-01** | **P1 安全** | **已修** | `src/services/features/personaSettings.js`：新增 `PLUGIN_CONNECTION_FIELDS = ['provider','baseUrl','model','mock','visionModel','visionProvider','visionBaseUrl','visionCopyFromChat']`；`settings.write@1` 插件分支只要请求含任一字段就抛 `plugin_connection_settings_forbidden` 整条拒绝（不再静默放过/部分生效）。宿主路径（本机设置页）不变。密钥字段仍被剥离。新增 `tests/plugin-settings-endpoint.test.js` 2/2（8 个字段逐个拒绝、混合普通设置不部分生效、llm.baseUrl/keyMasked/settings.json 未变；插件仍可写称呼/温度）。 |
| C-02 | P2 | **已修** | `src/services/stickerService.js` `enqueueImage(file, chat, attribution, chatUsername)` 新增 canonical 参数；`enqueueFile(source, chat, chatName, attribution)` 按「第二参 canonical 会话 ID、第三参显示名」写入 `add()`（`job.chatUsername=canonical`、`job.chat=display`），去重按 canonical 身份；`src/services/features/message.js` 的 `message.sendImage@1` 两分支统一：`chat=显示名(name||chatId)`、`chatUsername=chatId`。不传 canonical 的旧调用方（如 `stickers.enqueue@1`、表情包回复）行为不变。bridge 无需改动（`sticker_mixin.py:214` 已按 chat/chatUsername 分别传递）。`tests/feature-capabilities-message.test.js` 14/14（含真实 StickerService 文件/URL 两分支目标断言），`sticker-capability` 31/31、`stickers-plugin-attribution` 5/5 通过。 |
| C-03 | P2 | **已修** | `src/services/features/contacts.js`：`contacts.search@1` 的 type 接受 `all/friend/user/group`，`friend` 折为 `all`，`user/group` 原样传 `ContactsCache.payload/search` 过滤。`tests/feature-capabilities-contacts.test.js` 6/6（type=user 只返回用户、不含群；保留 friend/all/group）。 |
| C-04 | P2 | **已修** | `src/services/pluginProtocol.js` 导出已有 `validateAppVersion`；`src/services/unifiedPluginRuntime.js` 构造函数接收 `appVersion`（默认 `package.json` 版本）/`appEpoch`（默认 1），`read()` 在 `acceptedProviders()` 后调用同一 `validateAppVersion(manifest,{appVersion,appEpoch})`，不兼容由 catch 返回 null（installed/providers 随之一致）。`tests/unified-plugin-runtime.test.js` 新增矩阵用例（min 99、max 4.2.0、仅 epoch2、区间未命中均拒并与 validateManifest 一致；合法区间与对应 epoch 接受）通过；该文件共 18 项中 7 过、11 项为沙箱 `spawn EPERM`（环境限制，修改前同样失败）。`plugin-data-boundary`、`plugin-gate-multi` 夹具补 `appEpoch: 2` 以匹配其自身 epoch2 清单；`plugin-lifecycle` 7/7、`plugin-host` 5/5、`plugin-protocol-matrix` 2/2 通过。 |
| C-05 | P2 | 未改（系统性，留批次） | 46/63 enabled 能力仍为通用 `json` schema；属接口契约加固大项，需按「写/外部动作/隐私读」逐项补严格 schema 并配兼容回归，本轮不做，报告 §1 C-05 与 §4 给出清单和顺序。 |
| C-06 | P3 | 部分修复（同 M-11） | 版本/代次判定已共用；其余两套 manifest 校验规则矩阵仍在报告 §3，未统一。 |
| C-07 | P3 | 未改（待契约，同 M-13） | 插件任务管理能力归属语义待产品决定。 |
| C-08 | P3 | **已修** | `src/services/stickerService.js` 在 ack、取消、超时、授权撤回、换包作废、claim 失败等进入终态时写 `finishedAt=this.now()`（创建时间 `at` 仍用于超时）；`src/services/features/message.js` `message.status@1` 仅终态返回真实 `finishedAt`，不再用 `job.at` 冒充，非终态省略（schema 允许）。`tests/feature-capabilities-message.test.js` 14/14。 |
| C-09 | P3 | 未改（记录） | `stickers.status@1` 声明只读 `sideEffect:none` 但 `ensureDiscovered` 会写分类缓存文件；把写盘移出只读路径属行为调整，留待下一批。 |
| C-10 | P3 | **已修** | `src/services/features/message.js` `message.sendImage@1` 接收 `{signal, deadline}`：下载透传 `signal` 与剩余 deadline 作 `timeoutMs`，取消抛 `capability_aborted`、deadline 到期抛 `capability_timeout`，下载/落盘前后都复查，取消后不再入队；`remoteImage.js` 原本已支持 `signal/timeoutMs` 无需改。`tests/feature-capabilities-message.test.js` 14/14（下载中途 abort、deadline 到期、落盘后入队前取消）。 |

### 2.2 启动器契约（05-launcher-contracts.md）

| ID | 级别 | 状态 | 处理与验证 |
|---|---|---|---|
| L-01 | P2 | **已修** | `launcher_flutter/lib/app/launcher_controller.dart` `_refreshStatusNow()` 改为 `next.copyWith(externalNode:…, ownedNode:…, bridgeOwned:…)`，不再手抄字段；`gatewayStats` 等全部从 `LauncherApi.status()` 结果继承。`launcher_flutter/lib/data/api/launcher_api.dart` 新增全字段 `copyWith`。新增 `launcher_flutter/test/launcher_status_refresh_test.dart`：控制器 refresh 后 `gatewayStats`、主题 `diagnosticsSummary().counters` 为真实值。 |
| L-02 | P3 | **已修** | 同上 `copyWith` 保留 `wechatWindow`、`wechatAccountGuard`；同新增测试断言两字段及状态卡文案。 |
| L-03 | P2 | **已修** | `LauncherRuntimeSnapshot`：`verifiedWechatAccount` 改为桥接上报的账号目录 ID（`bridge['account']`），新增 `verifiedWechatAccountNick`（`bridge['accountNick'] ?? bridge['account']`）与只读 `verifiedWechatAccountDisplay`（昵称优先，空回退 ID，兼容旧 fixture）；`status_page.dart:276` 用 display 显示；`bridge_page.dart` 三处比较（`:127`、`:325`、`:573`）保持拿目录 ID 与 `verifiedWechatAccount` 比较。`launcher_api_test.dart` / `launcher_regressions_test.dart` 新增/更新 ID+昵称用例。 |
| L-04 | P2 | **已修** | `launcher_api.dart` 新增 `formatMomentsTime()`：`time` 字符串优先，否则 `create_time`（Unix 秒）→ 本机 `yyyy-MM-dd HH:mm`（非法/越界返回空串）；`moments_page.dart:1466` 与 `theme_moments_service.dart:79` 改用。`moments_page_test.dart` / `theme_voice_moments_service_test.dart` 新增真实 `create_time` 用例并保留旧 `time` fixture。 |
| L-05 | P3 | **已修** | `settings_page.dart` 新增 `formatServiceTestStatus()`：顶层 `message/sample` 优先；`probe` 为 Map 时只按键读 `probe['message']/['sample']`，不再把 Map 字符串化；无 sample 不留尾随空格。新增 `settings_service_status_test.dart` 覆盖嵌套 probe、顶层文案、顶层优先、无 Map 泄漏。 |
| L-06 | P3 | **已修** | `src/persona/store.js` `summary()` 增加 `emojiChance: Number(config.chat.emojiChance) || 0`（与原生页回退及默认 0 一致）。新增 `tests/persona-summary.test.js` 2/2（正常值/缺省非法值），`persona` 22/22、`persona-modules` 3/3、`persona-portable` 6/6 通过。 |
| L-07 | P3 | **已修** | `launcher_api.dart` 新增 `formatReminderDueTime()`：`time` 字符串优先，否则 `dueAt` 毫秒 → 本机 `yyyy-MM-dd HH:mm`；`reminders_page.dart:518` 使用。`reminders_page_test.dart` 改为真实 `dueAt` fixture 并断言不显示 13 位裸串。 |
| L-08 | P3 | **已修** | `launcher_moments_operations.dart` `waitResult()` 把 `status == 'unconfirmed'` 作为终态立即抛 `LauncherApiException`，优先用 `result.data['error']`，空则回退「操作结果待确认，请在微信中核实，不要重复操作」。`launcher_moments_operations_test.dart` 新增首轮即抛、只请求一次 result 的断言。 |

## 3. 验证总账与未验证边界

### 已由 lead 在最终工作树复跑（Node，逐文件）

| 套件 | 结果 |
|---|---|
| `tests/plugin-lifecycle.test.js` | 7 / 7 pass |
| `tests/budget-estimate.test.js`、`tests/gateway-status-stats.test.js` | 11 / 11、2 / 2 pass |
| `tests/search-bot.test.js`、`tests/refactor-t02-request-usage.test.js`、`tests/bot-usage-isolation.test.js` | 14 / 14、7 / 7、4 / 4 pass |
| `tests/care.test.js`、`tests/group-l1l3.test.js`、`tests/group-idle.test.js` | 19 / 19、11 / 11、12 / 12 pass |
| `tests/agent-loop.test.js` | 24 / 24 pass |
| `tests/plugin-settings-endpoint.test.js`、`tests/persona-summary.test.js` | 2 / 2、2 / 2 pass |
| `tests/feature-capabilities-message.test.js`、`tests/feature-capabilities-contacts.test.js` | 14 / 14、6 / 6 pass |
| `tests/unified-plugin-runtime.test.js` | 7 pass / 11 fail，**11 项全部为沙箱 `spawn EPERM`**（子进程无法启动；新增的版本矩阵用例通过） |
| `tests/sticker-capability.test.js`、`tests/stickers-plugin-attribution.test.js`、`tests/plugin-sdk-catalog.test.js`、`tests/plugin-protocol-matrix.test.js`、`tests/plugin-host.test.js` | 31/31、5/5、6/6、2/2、5/5 pass |

其它已由修复工程师逐文件复跑并通过的套件：`unified-capability-dispatcher` 13/13、`refactor-t18-service-lifecycle` 3/3、`durable-replay` 6/6、`d-package-teardown` 4/4、`d-package-startup-rollback` 2/2、`usage-display` 8/8、`gateway-turn-signal` 11/11、`bot` 34/34、`streaming-chat` 13/13、`agent-llm` 21/21、`chat-agent-client` 20/20、`memory-v2-shared` 11/11、`memory-v2-recall` 4/4、`feature-capabilities-memory` 7/7、`status-host-stats` 7/7、`server.test.js` 33/33、`scheduler` 10/10 等。沙箱里 `feature-capabilities-persona-settings.test.js` 的插件用例仍因写盘 `EPERM` 1/2 fail（与审计记录一致，非本次改动）。

### 静态/发布自检（lead 运行）

- `node scripts/check-layers.js`：通过（226 个文件，无反向依赖）。
- `node scripts/check-legacy.js`：通过。
- `node scripts/privacy-scan.js .`：**通过**（已把 `docs/audit/04-capabilities.md` 中本机用户名路径脱敏）。
- `node scripts/release-check.js`：**全部通过（21 项）**；`package.json` 版本仍为 `4.9.0`，改动记在当前未发布的 4.9.0 条目（新增 18 行，未新增版本号，未改发布清单）。

### 明确的未验证/不做范围（不要读成“全部验证通过”）

1. **Flutter 未运行 `flutter analyze` / `flutter test` / 构建 / 真机**：FVM shim 挂起；沙箱内直接调用真实 Dart SDK 时 `dart.exe analyze` 无法启动 `analysis_server`（`dartaotruntime` Access denied），`flutter_tools.snapshot test` 启动阶段即因无法 spawn `git` 失败。修复工程师改用 Dart SDK 的 in-process analyzer 与纯 Dart 脚本验证：17 个改动 lib/test 文件 **0 error/0 warning/0 info**；真实模块的 29/29 纯 Dart 运行时断言通过；全量 lib+test 仅剩一条既有环境问题（过期的 `.dart_tool/package_config.json` 缺 `package:html`，需先 `flutter pub get`）。**Windows 启动器待重新构建与人工自测**，命令与建议测试文件见 `05-launcher-contracts.md` 与 `launcher_flutter/test/` 新增用例。
2. **Linux 实机**（`bridge_linux/`）未运行；X-02 等依赖真实微信/Ubuntu 的项目保留待确认。
3. **Node 沙箱限制**：多 worker/子进程用例出现 `spawn EPERM`；Python 测试部分在 `TemporaryDirectory` 清理阶段出现 `WinError 5`（临时目录权限），只统计为环境限制，无法在真实环境确认前不计为代码通过或缺陷。`tests/sticker-http.test.js` 存在既有的「维护完成启动索引」用例卡住（HEAD 版本同样可复现），不在本次回归结论内。
4. **未改的系统性/待契约项**：C-05（46/63 能力仍为通用 json schema）、C-06/M-11（两套 manifest 校验其余规则）、C-07/M-13（插件任务归属语义）、C-09（只读状态能力落盘）、M-09（疑似孤立模块外部消费者）、M-10（lazy 循环依赖）、M-12（路由跨层直调）、KCOMM-P2-01/02 等，均在对应报告与上表保留为后续批次，不声称已解决。
5. **没有 git 提交/pr/推送**：所有改动都在工作树（含新增测试与 `docs/audit/` 未跟踪文件）；`git status` 可查看完整范围。

## 4. 后续追加要求与「剩余项」团队收口（最终状态，优先于前文）

> 用户在首轮修复后追加：① 彻底删除共享池；② 把「可通过 TXT/Markdown 导入的数据库」——即知识库——加到人设页，归入记忆部分；③ 对前文列出的「未运行/环境限制/后续批次」剩余项，交给 DeepSeek 智能体团队自行拆分、判断并修复。本节记录这些工作的最终结果；与前文 §3 冲突处（尤其“Flutter 未运行”“spawn EPERM 属环境限制”“未改项”）以本节为准。全部改动仍在工作树，未 commit / push。

### 4.1 删除共享记忆池（M-03 最终处理：不是默认关闭，而是整体删除）

- 删除文件：`src/memory/sharedStore.js`、`src/memory/scope.js`、`tests/memory-v2-shared.test.js`。
- `src/memory/store.js`：移除 `sharedStore`/`scope` 依赖与 `audienceOf`、`_resolveMentionUids`、`sharedFor`、`promoteFact`、`revokeShared` 整段方法。
- `src/memory/index.js`：移除 `renderShared`、`SHARED_BUDGET/SHARED_TOP_K`、`recall()` 的 shared 注入块、`promoteFact/revokeShared` 转发与全部相关导出；`partsOf()` 不再含 `shared`。
- `src/memory/format.js`：默认可见性声明直接内联（文案与旧 `scopeNotice({})` 一字不差），不再引用已删除的 `scope.js`。
- `src/memory/record.js`：移除 `shared:` scope 解析/归一化、`normalizeAudience`/`audience` 字段、`visibleTo` 及其导出；保留 `chat:`/`subject:` 正常记录模型；旧记录带 `audience` 字段仍可读取（忽略不报错，有回归）。
- `src/pipeline/bot.js`：`recall` 参数中删除 `sharedPool: false`；`src/infra/features.js` 的 `memoryV2` 描述、`src/memory/leakGuard.js` 注释同步去掉共享池说法。
- 文档：`docs/记忆系统.md` 删除共享池状态注记、硬约束条、目录树 `shared/` 行，并注明「不存在跨会话自动共享；每轮只读取当前聊天中当前说话人的内容；明确教授的知识库保存在 `data/knowledge/store.json`，独立于自动记忆」；`docs/架构总览.md` 同步；`docs/CHANGELOG.md` 当前 4.9.0 的对应 bullet 改为「删除共享记忆池」。
- 测试：`tests/memory-v2-records.test.js` 去掉 visibleTo/shared 断言并保留旧字段兼容回归；`memory-v2-store.test.js`/`memory-v2-guard.test.js` 做最小同步（`leakGuard` 纯函数测试迁入 guard 测试保留覆盖）。`src`/`tests` grep `sharedPool|sharedStore|sharedFor|promoteFact|revokeShared|renderShared|SHARED_BUDGET|hasShared|scopeNotice|audienceOf|visibleTo|SCOPE_SHARED_RE|shared:` 全部无匹配；仅 `docs/audit/**` 历史快照与 CHANGELOG 历史版本/当前删除说明仍出现该词（预期）。
- 用户磁盘上若已有旧 `data/memory/shared/` 文件：代码不再读取，**不自动删除**（避免破坏性删数据）；本仓工作区 `data/memory/` 无该目录。
- 回归（memory-remover 逐文件实跑，均 pass）：`memory-v2-records` 11、`memory-v2-recall` 4、`memory-v2-guard` 7、`memory-v2-search` 10、`memory-v2-store` 10、`bot` 34、`memory-episode` 19、`memory-format` 7、`memory-isolation` 4、`memory` 7、`memory-budget` 8、`memory-budget-plan` 20、`memory-forget` 12、`memory-digest` 10、`memory-fallback` 6、`memory-eviction` 12、`memory-crash` 8、`memory-legacy-guard` 4、`memory-migration` 13、`memory-migrate-cli` 25、`memory-backup` 13、`memory-import-api` 4、`memory-eval` 3、`memory-oversize` 4、`memory-format-version` 7、`feature-capabilities-memory` 7、`feature-capabilities-control` 9、`refactor-t01-reply-result` 19；`check-layers`、`privacy-scan`、`release-check` 通过。

### 4.2 知识库移到人设页「上下文与记忆」

- 用户所说「可以通过 md 文档导入的数据库」= 项目现有的**知识库**（`src/memory/knowledge.js` → `data/knowledge/store.json`，`/api/knowledge*` 本机管理接口，支持聊天教学、全局/个人/群聊作用域、UTF-8 TXT/Markdown 导入；由 `launcher_flutter/lib/ui/widgets/knowledge_panel.dart` 的 `KnowledgePanel` 提供界面）。
- `launcher_flutter/lib/ui/pages/persona_page.dart:14,986-989`：在「上下文与记忆」分区的历史条数之后、清空指定对话记忆之前渲染 `KnowledgePanel(api: c.api, drafts: c.themeSettingsDrafts)`；人设页现有自动保存草稿、清空记忆逻辑不变。
- `launcher_flutter/lib/ui/pages/settings_page.dart`：移除 `KnowledgePanel` 渲染与不再使用的 import（另一个 `_legacyMemoryBlock` 保留）；设置页不再出现知识库，避免两个入口重复。
- 面板 API/草稿 scope（`launcher/settings/knowledge/editor`）/功能未改；后端 `/api/knowledge*` 未改，仍只允许 loopback 本机管理。
- 文档同步：`docs/knowledge-base.md` 改为「Flutter 人设页的『上下文与记忆』分区提供知识管理」；`launcher_flutter/docs/theme-business-interfaces.md` 中 `KnowledgePanel` 标注改为人设页内。
- 测试：新增 `launcher_flutter/test/knowledge_location_widget_test.dart`（人设页「上下文与记忆」含 `KnowledgePanel`/「知识库」/「刷新知识库」/「导入 TXT / Markdown」且清空记忆入口仍在；设置页 `advanced.runtime` 不再渲染它但保留旧版记忆转换入口）；`persona_page_test.dart` 仅把测试夹具群名从「群聊」改为不冲突的「测试群聊（不应出现在主人选择）」（因真实知识库面板自带同名作用域按钮）。knowledge-mover 实跑相关 7 个测试文件 13 项通过、定向 analyze 无问题。

### 4.3 团队剩余项工作包（DeepSeek 子代理，自行拆分/判断/修复）

| 工作包 | 负责代理 | 最终处理 |
|---|---|---|
| 14. 能力契约加固（C-05/C-07/M-13/C-09） | caps-owner | **C-05**：enabled 63 条中 input 非裸 schema 17→**61/63**（60 条 `additionalProperties:false` + `reminders.list@1` 兼容宽对象 1 条），output 非裸 16→**50/63**；input+output 均结构化 50/63；新增 59 个 schema。剩余裸 json 由 `tests/feature-capabilities-schema.test.js` 冻结登记（2 个 input 豁免、13 个 output 豁免），覆盖下降即失败。**C-07/M-13**：按最小权限确定为 owner-only——`reminders.list/cancel@1`、`moments.result@1` 的插件调用仅限本插件、本授权代次的当前任务（宿主 `plugin=null` 全量视图不变）；`reminders.enqueue@1` 改为从 plugin 快照冻结归属，不再接受入参自报归属；`tests/feature-capabilities-ownership.test.js` 4 条。**C-09**：`stickers.status@1` 改为原型委托的只读视图，屏蔽 `ensureDiscovered/startMaintenance` 写盘钩子，能力调用状态不再写 `data/sticker-categories.json`；发现仍由启动维护与启动器 HTTP 管理路径负责；`tests/feature-capabilities-stickers-readonly.test.js` 4 条。`capabilitySchema.js` 原先把「未知字段的值是 undefined」也放行，lead 复核时收回为仅已声明可选字段可 undefined（同步修复 `plugin-agent-tools-fakehost` 回归）。 |
| 15. manifest 两套校验统一（C-06/M-11） | manifest-owner | 运行期 `UnifiedPluginRuntime.read()` 改为直接复用 `pluginProtocol.validateManifest`（严格 UTF-8/重复键、字段/等级、版本格式与下限、`appCompatibility`/当前 `appVersion/appEpoch`、`maxAppVersion`、`dataAccess:[]`、`settingsSchema` 深校验、agentTools 等全部同一判定），删除 runtime 自带的重复校验函数；仅保留 read 额外的 grant/摘要/权限/设置值/目录名校验。`scripts/verify-market-plugins.js` 增加按清单代次推导（`candidateEpochs`）与显式 `appEpoch` 支持，修复合法 epoch2 插件被误报。测试 `plugin-protocol-matrix` 4/4（新增双路径 31+8 组 bad/good 矩阵）、新增 `plugin-market-epochs.test.js` 3/3、`unified-plugin-runtime` 18/18、全部 29 个 `plugin-*.test.js` 通过（在当前全权限环境）；`docs/插件市场规范.md:30` 同步改为「已超出支持范围的已装插件在运行期也不会加载」，不再写“已装好的按原样运行”。 |
| 16. 结构/边界（M-09/M-10/M-12/KCOMM-P2-01/02） | structure-owner | **M-09**：查明 `stickerLibraryLocal.js` 被历史 WPF 启动器 `launcher/StickerLibrary.cs` 子进程调用、`pluginSdk.js` 是仓库外作者工具公共入口，故保留并把两者文件头明确标为兼容/工具入口（新增 CLI 子进程与导出面测试）。**M-10**：抽出无 persona 依赖的 `src/infra/configWriter.js`，`configPatch` 与 `persona/store` 改为同层引用底层 writer，惰性循环移除；新增 `tests/config-dependency-graph.test.js`（Tarjan 检查全 `src/**/*.js` 零环、加载隔离与热重载回归）。**M-12**：判定本机管理直调为设计契约，在 `docs/统一调度规范.md` 建立「本机管理路由的直调豁免清单」+ 路由注释指针 + `tests/local-admin-route-exemptions.test.js` 5 条，不做全仓改道。**KCOMM-P2-01**：集中 `BODY_LIMITS`（默认 2 MiB，settingsProbe 4 MiB、visionImage 12 MiB、stickerPackSmall 256 KiB、stickerPackLarge 22 MiB 等），修复 `routes/knowledge.js` 与 `/api/vision/test` 把 413 吞成 400/继续执行的问题，文档列上限契约，新增 `tests/http-body-limits.test.js` 6 条。**KCOMM-P2-02**：维持进程内幂等/关闭闸门，文档新增「跨进程边界：重启、崩溃与未知结果」段；新增 `tests/process-local-idempotency.test.js` 4 条，验证新 dispatcher 重放会再次执行已产生副作用的持久任务（必须以领域回执兜底）。 |
| 17. 跨进程遗留 X-02/X-04 | bridge-owner | **X-02**：`bridge_linux/mentions.py` 新增纯函数 `resolve_self_names/derive_mention_fields`，`bridge_linux/daemon.py` 的 DB 入站改为 `database_inbound_payload`，补齐 `at_me`、`mentioned_names`（排除自己/广播词/群名）、`self_names`（仅取配置人设名与别名）、`content_source`；按轮读取 config 人设名。引用回复/拍一拍/结构化 `msgsource` 元数据因目标 Linux 微信版本字段未验证而不编造，README 标注待实机确认。Python 测试：`test_bridge_linux*.py` 330 项 OK（63 条因 Windows 跳过 Linux-only）；新增 `test_bridge_linux_inbound.py` 13 条、`test_bridge_linux_mentions.py` 15 条；Node 契约 `linux-inbound-contract.test.js` 1/1。**X-04 剩余**：判定产品定位为「启动器/远程控制台只经本机回环访问内核」——`LauncherApi` 构造拒绝非回环 HTTP baseUrl（127.0.0.1/localhost/::1 允许，入口即报中文错误）；远程控制台直连主机固化为 `127.0.0.1`，遇到内核 401/403 透出原因并提示仅支持本机回环；文档写入 `docs/GATEWAY.md`、`tools/remote-console/README.md`、`bridge_linux/README.md`；新增 `launcher_api_loopback_test.dart`、`remote-console-loopback.test.js`。未添加不受支持的远程 token 注入。 |
| 18. Flutter 真实工具链验证 | flutter-verifier | 改用真实 Dart SDK + `flutter_tools.snapshot` 后：全项目 `analyze` **No issues found**（修复新增测试的 1 条 `use_super_parameters` info）；全量 `flutter test` 最终 **541 passed / 0 failed / 5 skipped**（lead 在最终 Dart 状态下复跑；skipped 为既有平台/尺寸跳过）；修复 `launcher_regressions_test.dart` 两处含中文 JSON 的 `http.Response(String)` 默认 Latin1 编码夹具为 UTF-8 字节响应（断言未改）；`sticker_pack_management_test.dart` 曾因 Windows 临时目录清理偶发占用失败，单跑通过、全量复跑通过，判定环境级偶发。Windows release 构建成功（详见 4.4）。 |

### 4.4 最终验证与剩余边界（lead 在最终树复跑）

- 真实 Flutter 工具链（直接调用 `D:\yg\knowcamp\tools\FVM\default\bin\cache\dart-sdk\bin\dart.exe` + `flutter_tools.snapshot`，不使用会挂起的 FVM shim）：`flutter analyze` → **No issues found**；`flutter test`（全量，119 个测试文件）→ **+541 ~5 All tests passed!**（0 fail；5 项 skip 为既有平台/窗口尺寸跳过）。本次分析/测试包含知识库移动、bridge-owner 的 `LauncherApi` 回环校验与 `flutter-verifier` 的夹具 UTF-8 修复。
- Windows release 构建：由 flutter-verifier 首次验证成功（增量构建约 125s，`launcher_flutter/build/windows/x64/runner/Release/WhaleLauncher.exe`，Dart AOT `launcher_runtime/app.so` 重新生成；构建日志仅既有 C++/CMake 警告）；bridge-owner 随后新增 `LauncherApi` 回环校验后，lead 在最终 Dart 状态再次执行 `build windows --release --no-tree-shake-icons --no-pub`：**exit 0，107.1s 构建成功**（`√ Built build\windows\x64\runner\Release\WhaleLauncher.exe`；`launcher_runtime/app.so` 于 Dec 22 18:43 重新生成，26,428,376 字节；仅既有 CMake dev warning）。**未做**桌面端启动/安装包测试/人工 UI 冒烟；`WhaleLauncher.exe` 根目录历史 WPF 可执行文件未改动（当前 Flutter 启动器入口以 release 目录为准，未发布安装包）。
- Node 测试：全权限环境下此前“沙箱限制”的失败已消除——`unified-plugin-runtime` **18/18**、`plugin-agent-tools-fakehost` **14/14**（lead 收回 capabilitySchema 对未知 undefined 字段的放行后恢复）、`persona-live-name` 6/6、`persona-portable` 6/6、`user-experience` 18/18（把该既有测试对新 store 关闭入口的 spy 从旧 `store.close` 更新为 teardown 实际调用的 `store.shutdown`，未改业务行为）；`feature-capabilities-*` 13 个文件 99/99、全部 29 个 `plugin-*.test.js` 通过。其余新增回归：`feature-capabilities-schema` 5/5、`feature-capabilities-ownership` 4/4、`feature-capabilities-stickers-readonly` 4/4、`config-dependency-graph` 3/3、`http-body-limits` 6/6、`local-admin-route-exemptions` 5/5、`process-local-idempotency` 4/4、`plugin-sdk-catalog` 7/7、`sticker-library-local` 2/2、`plugin-market-epochs` 3/3、`linux-inbound-contract` 1/1、`remote-console-loopback` 1/1。**全仓 Node 逐文件总检**（lead，`tests/*.test.js` 共 **362** 个文件，逐文件独立进程、单文件 120s 超时，总耗时约 744s）：**360 个通过**；1 个失败为 `refactor-t03-moments-caller.test.js`（5 条全因 `moments.settings@1` 新输出 schema 与过期测试夹具不符：stub `status()` 返回 `{revision}` 而真实 `MomentsPublisher.status()` 返回 8 个字段；lead 已把夹具对齐真实形状并把 `response.revision` 断言改为 `response.status==='idle'`，复跑 **5/5 通过**）；1 个超时为 `sticker-http.test.js`（已知既有维护用例死锁，见第 5 条）。即修复后 **361/362 文件通过、仅 1 个已知既有超时文件**。另：全检之后仅调整了 `capabilitySchema.js` 未知 undefined 字段拒绝（`plugin-agent-tools-fakehost` 14/14、`feature-capabilities-schema` 5/5 复跑通过）与上述两处测试夹具，其余相关测试已针对性复跑；未重新全量跑第二遍。
- Python：`python -B -m unittest discover -s tests -p 'test_bridge_linux*.py'` → 330 tests OK（63 skip Linux-only）；`test_care_bridge_auth.py` 2 OK；`test_moments_foreground_guard.py` 3 OK。其余 Python 测试未全量执行（其中部分历史测试在 Windows 依赖特权的临时目录清理或平台限定）。
- 静态自检（最终树）：`node scripts/check-layers.js` 通过（**225 个 JS 文件，无反向依赖、无环**）；`check-legacy.js` 通过；`privacy-scan.js .` 通过（已脱敏本机用户名路径）；`release-check.js` **21 项全部通过**（版本仍为 4.9.0，未新增版本号/未改发布清单；CHANGELOG 4.9.0 追加当前轮条目 28 行，保持原有混合行尾）。
- 仍未完全收口/明确的边界：
  1. **C-05 未全量结构化**：input 剩 2 条裸 json（`reminders.create@1`、`digest.generate@1`）、output 剩 13 条裸 json（`contacts.search`、`moments.publish`、`stickers.status/enqueue/gate/pending/claim/ack/cancel`、`wechat.status`、`bridge.status`、`digest.generate/reminders.create`），已用守卫测试冻结豁免；已结构化输出的自由子对象只做顶层约束。继续收紧需改公共 dispatcher 测试夹具或在 service/gateway 层定义公开投影，留待下一批。
  2. **C-09 边界**：仅能力 `stickers.status@1` 纯读；启动器 HTTP 的 `statusAsync` 管理路径仍会 `ensureDiscovered()` 写盘（属显式管理路径）。
  3. **C-06/M-11**：manifest 规则已统一；市场脚本对带闭合上界的 epoch2 区间仍以调用方传入的 `appVersion` 数值比较（CLI 默认 4.9.0；按需传入 1.x 版本才能命中 epoch2 上界）；市场目录对象来自已解析 JSON，非法重复键只能在原始字节校验路径被拒（既有限制）。
  4. **KCOMM-P2-02**：维持进程内幂等/闸门的设计契约并文档化；不引入跨进程持久幂等；`unifiedCapabilityDispatcher.invokeHost` 命中幂等缓存时不重跑 schema 校验（文档已改正为如实描述）。
  5. **`tests/sticker-http.test.js` 第 10 条「维护完成启动索引…」** 在基线/当前树会挂起（`StickerService._runMaintenance` 等待 `index.refresh()`，测试把 refresh 替换为 `service.stop()` 造成等待自身维护的 `_maintenancePromise` 死锁）；与本次改动无关，未修，其余 16 条通过/超时跳过。另 `tests/plugin-agent-tools-fakehost` 曾出现的失败已由 lead 修复（见上）。
  6. **X-02 需 Linux 实机**：正文 `@` 推导已实现并有纯函数/载荷测试；真实微信 4.1.13.29 的 `message_content` 是否保留 `@显示名`、是否需读取 `msgsource/atuserlist`、引用回复/拍一拍/账号昵称来源均待实机确认；Linux-only Python 用例需在 Ubuntu 复跑。
  7. **未做**：真实桌面启动/人工点击冒烟、完整安装包（GitHub Actions）与签名、真机微信 UIA/端到端、React 主题页面外的人工验证；Linux 全链路实机。
  8. 未 commit / push / 建 PR；工作树包含本轮及前两轮所有未提交修改与新增测试/文档。
