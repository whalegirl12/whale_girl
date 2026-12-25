# 03 业务模块接口与调用关系核查

- 审计对象：`whale_gril`（分支 `main`，HEAD `f2fa0a3c`，2026-12-22）
- 审计范围：`src/app.js` 装配；`src/pipeline/**`（不含已单列的 events/trace 深挖）；`src/services/**`（含 `features/**`）；`src/memory/**`；`src/persona/**`；`src/llm/**`；`src/core/**`
- 方法：只读静态阅读 + 依赖图脚本（临时文件均在系统临时目录，不落仓库）+ 检索 `tests/` + 选择性运行相关测试
- 约定：**静态**=只读代码确认；**测试**=对应测试存在并已运行；置信度 高/中/低；未确认项明确标「待确认」

## 0. 结论摘要

1. `createRuntime()` 是唯一的依赖注入/装配点（`src/app.js:59-548`）。核对了 **25 个 runtime 挂载项**与 **22 个模块级组件**（含 2 个疑似孤立、1 个离线入口）。
2. 新增/近期模块均能从生产代码找到接线：Agent 工具链在 `Bot.completeChat/_decide`；插件运行时/分发器在 `Bot` 构造器；朋友圈、表情包、日记、提醒、搜索、用量预算均接到 Bot / capability / 路由 / 桥接之一。**但它们并非都端到端可用**，见 P1/P2。
3. 本轮**未确认 P0**（未发现启动必崩、数据必丢、已证实的授权绕过或越权写入）。
4. 已运行测试发现的**真实回归**：`tests/plugin-lifecycle.test.js`「正常停机：await 一次 app.stop」失败（0≠1），日志报 `[app.stop@1] 插件观察失败…capability_shutdown`。根因是关闭顺序：`capabilities` 在 teardown 一开始就被 `close()`，晚些执行的 `plugins.stop()` 再发 `app.stop@1` 被分发器以 `capability_shutdown` 拒绝（M-01，P1，测试覆盖）。
5. 其余主要发现：插件持久任务 `submitDurable()` 在生产 `src/` **没有任何调用点**（M-02）；记忆共享池晋升 `promoteFact()` 无产品入口，默认开启的 `memoryV2` 下共享池永远为空（M-03）；Agent 模式时效问题强制预搜索未传 `force` 且内置搜索调用未传 `signal`（M-04/M-04b）；LLM 层新增的 `requestId` 用量身份未被 `usageSince()` 消费，并发会话会互相混入用量/费用（M-05）；`/api/budget/estimate` 把显示时区当计费时区传下去，与 `usage.js` 及预算模块注释矛盾（M-06）。

**关于测试环境的说明**：本沙箱不能 `spawn` 子进程（复现得到 `Error: spawn EPERM`）。因此依赖真实 worker 的用例失败属于环境限制、**不计为代码缺陷**：`chat-agent-tools.test.js` 2 条（插件工具）、`plugin-agent-tools-fakehost.test.js` 12 条、`feature-capabilities-persona-settings.test.js` 与 `feature-capabilities-control.test.js` 各 1 条（写临时文件 EPERM）。相关结论仅静态确认，需在不受限机器复跑。

---

## A. 业务模块清单

### A1. `runtime.*` 主要服务（生产注册点 / 消费点）

> 注：`startedAt/version/coreVersion/packageVersion/platform/child/loopProbe/configWatcher/stopConfigWatch/listenPort/pluginApiRoutes/pluginApiUrl/pluginIpcRequest` 为标量或由 `server.js`/路由另行写入的字段，不单列业务行；`pluginApiRoutes` 由 `src/http/routes/index.js:33-36` 写入，`pluginApiUrl/pluginIpcRequest` 由 `server.js:219-228` 写入供 `pluginRelayManager` 使用。

| # | 模块/挂载名 | 职责 | 生产注册/构造点 | 对外接口与主要消费点 | 依赖模块 | 生命周期/注册时机 | 风险/备注 |
|---|---|---|---|---|---|---|---|
| 1 | `runtime.config` | 合并后的运行配置（含 persona、features、paths） | `src/app.js:68`（`loadConfig`），persona 合并 `app.js:73` | 全仓读取；写入口 `configPatch.applyConfigPatch`、`saveConfigPatch`、`reloadRuntimeConfig`；`watchConfigFile` 注册 `app.js:544` | infra/config、persona/store、features | 启动加载；`fs.watch` 250ms 防抖热重载（`configPatch.js:472-504`）；`createRuntime` 同步合并到同一对象 | 热重载显式通知的模块有限（llm、store.replan、momentsPublisher、moments、stickerService、locationProbe）；新增带缓存的模块若未在此登记会拿到旧配置（结构风险） |
| 2 | `runtime.logger` | 统一日志（含模块 child） | `src/app.js:77-82`；资源释放 `app.js:83` | 几乎所有模块/路由；`Bot` 用 `logger: child('pipeline')` | infra/logger | 最早创建，最后关闭 | 正常 |
| 3 | `runtime.store` | 会话/记忆存储（v3 文件、episode、人物卡） | `src/app.js:102-109`；资源 `app.js:110`；`store.llm = runtime.llm` `app.js:188` | `Bot`（`appendMessage/profile/messages/state/...`，`bot.js:1071,1094`）；`memory.recall` `bot.js:935`；`features/memory`；路由 `memory/care/status/debug`；`app.js:272` 启动恢复 | memory/store、persona、llm（抽取/摘要时） | 配置加载后；启动时 `sweep` `app.js:113`、快照 `app.js:122`、`startupRecovery` `app.js:272`；关闭时 `store.shutdown()`（`server.js:140`） | 正常；启动期直接 `store.sweep()`/`startupRecovery` |
| 4 | `runtime.scheduler` | 进程内定时任务 | `src/app.js:155-156` | `memory.snapshot`（`app.js:160`）、`diary.tick`（`diary.js:57`）、`moments.comments`（`app.js:233`）、`moments.autoRead`（`moments.js:502`）、插件 `task.tick@1`（`unifiedCapabilityDispatcher.js:796-824`，由 `server.js:235` reconcile 登记） | infra/scheduler | 启动即建；关闭时作为 earlyDrain 先 `stopAllAndDrain`（`server.js:112-118`） | 正常；scheduler 先停避免新任务 |
| 5 | `runtime.llm` | 唯一 LLM 客户端（chat、后台摘要、搜索路由、计费等） | `src/app.js:167` | `Bot` `app.js:198`；`DiaryService` `app.js:170`；`DigestService` `app.js:184`；`MomentsService/Publisher` `app.js:220,242`；`features/core`（`model.complete@1/search.query@1`）；`persona/tokenCheck`；`careChat`；`routes/settings,persona,budget`；`configPatch.js:273` reload | llm/client、infra | 启动创建；`reloadRuntimeConfig` 里 `llm.reload()` | 用量身份 `requestId` 未被消费（M-05） |
| 6 | `runtime.diary` | 日记生成（定时 tick + 手动）与读取/投递 | `src/app.js:168-180`（构造、注册 `stop`、`start`） | `bot.diary = runtime.diary` `app.js:200`；`finalize.js:168` 调 `bot.expandDiaryMark`；`decisionPrompt.js:74-78` 注入提示；`features/diary`（`diary.status/generate/read@1`）；`hostTools.js:130-143`（`diary_read`） | store、llm、scheduler、reminders（经闭包 `enqueue`） | `createRuntime` 中创建并立即 `start()`；tick 15s（`diary.js:57`）；`diary.tick` 由 scheduler 管理 | `enqueue` 闭包引用 `runtime.reminders`（`app.js:177`），reminders 在 `app.js:245` 才构造；当前异步 tick 不会在同步装配完成前调用，但顺序脆弱。`diary.test.js` 31 pass |
| 7 | `runtime.digest` | 消息汇总（用户点「生成」才跑） | `src/app.js:182-186` | `features/digest`（`digest.status/generate@1`）→ `routes/digest.js` | store、llm | 启动构造；无独立停止资源 | 正常 |
| 8 | `runtime.trace` | 判定链追踪（原因/状态/短期原文） | `src/app.js:191-196` | 传入 `Bot` `app.js:198`；`bot.js:854-862` 记录 | core/trace | 启动创建；events/trace 深挖由任务 1 负责 | 本任务未深挖 |
| 9 | `runtime.locationProbe` / `stopLocationProbe` | 本机所在地探测 | `src/app.js:197`；启动 `app.js:203-205` | `bot.js:198` 传入 `Bot`；`decisionPrompt.js:41` `envInfo.systemBlock`；`debug.js` | services/location | `envContext` 开启时自动探测；`configPatch.js:261-268` 热重载会重启；资源 `locationProbe` 停止 | 正常 |
| 10 | `runtime.bot` | 聊天主管线（Bot 实例） | `src/app.js:198` | `runtime.chat`/`gateways`；路由 `memory`（`_handleChains`）、`features/pat`（`settlePat`）、`status`；`plugins/capabilities` 来自 `bot`（`app.js:282-283`） | pipeline/bot、store、llm、trace、locationProbe | 构造后由 `app.js` **逐项挂载** `diary`(200)、`stickerService`(214)、`moments`(225)、`contacts`(227)、`reminders`(261)；均不在 `Bot` 构造参数中 | 晚绑定属性是隐式契约；其它装配（脚本/测试）构造 Bot 时缺这些属性，host tools 会静默不公布（`hostTools.available`） |
| 11 | `runtime.stickerService` | 表情包图库/任务队列（内存态，不重放） | `src/app.js:212`；资源 `app.js:213`；`bot.stickerService` `app.js:214`；`pluginAllowed` `app.js:541` | `bot._handleReply`（`bot.js:2035-2041`）、`pipeline/stickers.js`（`stickerFor`→`plan`）；`routes/stickers.js`（状态/管理直调 service，排队/领取走 host）；`features/stickers`、`features/message`；`server.js:247-251` `startMaintenance` | adapters/stickers、store、scheduler?（无）、logger | 构造时零磁盘 I/O；listen 后 `startMaintenance`（`server.js:247`）；关闭 `stop()`；`features.stickers` 默认关（`features.js:22`） | 正常；插件归属在 `stickerService.add/claim/reconcile` 校验（见 B3）。`sticker-service`/`sticker-runtime` 等用例存在（本轮跑 `stickers-plugin-attribution` pass） |
| 12 | `runtime.contacts` | 桥接推送的联系人缓存 | `src/app.js:216`；`bot.contacts` `app.js:227` | `features/contacts`（`contacts.*`）；`features/core`（care）；`routes/wechat`；`routes/bridge`（refresh）；`careChat`、`groupIdle` | services/contacts | 启动构造；同步由 `/api/wechat/contacts` 触发 `contacts.sync@1` | 正常；`feature-capabilities-contacts.test.js` pass |
| 13 | `runtime.moments` | 朋友圈读取/互动/自动点赞任务状态机 | `src/app.js:217-224`；`bot.moments` `app.js:225`；`startAutoRead` `app.js:228`；`onReadComplete` `app.js:240`；`pluginAllowed` `app.js:542` | `features/moments`（`moments.latest/snapshot/request/action/result`）；`bot.moments`（`ensureFresh/contextBlock` `decisionPrompt.js:85-97`）；`routes/moments`；`MomentComments.transport`（`app.js:231`）；`MomentAutoComment` | fs、llm、scheduler、logger | 启动构造；`startAutoRead` 按 `moments.autoReadEveryHours` 登记 scheduler；`configPatch.js:271` 热重载重排；关闭 `moments.close()`（`server.js:141`） | 正常；`moments.test.js` 32 pass |
| 14 | `runtime.momentComments` | 朋友圈评论读取/审核/白名单回复 | `src/app.js:229-232`；scheduler `app.js:233`（30s tick） | `routes/moments.js:32-45` 直接调 `snapshot/command`；`app.js` 作为 `MomentsService.commentTask` 的 transport | moments、llm、fs | 启动构造；无单独 `registerResource('momentComments')`，依赖 scheduler 停止 + 随时请求结束 | 未注册独立关闭资源，但传输任务由 `moments.commentTask` 的 `_track` 跟踪，`moments.close()` 会等待；`moment-comments.test.js` 8 pass |
| 15 | `runtime.momentAutoComment` | 读取完成后主动评论好友动态 | `src/app.js:235-240`；资源 `app.js:239`；`moments.onReadComplete` `app.js:240` | 仅 `routes/moments.js:47-54` 读取 settings/status/preview；运行由 `moments.complete` 回调 `onReadComplete`（`moments.js:743`）触发 | moments、contacts、llm | 启动构造；`stop()` 关闭其任务（`app.js:239`） | 正常；`moment-auto-comment.test.js` 14 pass |
| 16 | `runtime.momentsPublisher` | 朋友圈草稿生成/定时发表候选 | `src/app.js:241-243`；`pluginAllowed` `app.js:543` | `features/moments`（`moments.settings@1`、`moments.publish@1` → `queueTest/allowed/complete`）；`routes/moments.js`（`prepareImages/images` 直读）；`configPatch.js:269` reconcile；`moments.claim@1` 中 `momentsPublisher.claim`（`features/moments.js:135-136`） | store、llm、fs、adapters/stickers | 构造无定时器；由桥接 `/api/moments/claim` 轮询驱动；无 `registerResource`，无 stop 钩子 | 无独立关闭资源，但无定时器；`features.momentsPublish` 默认关（`features.js:116-123`）。`moments.test.js` 覆盖部分发布器逻辑 |
| 17 | `runtime.reminders` | 提醒 + 主动发送队列（日记/插件消息/表情包同队列调度） | `src/app.js:245-260`；`bot.reminders` `app.js:261`；`pluginAllowed` `app.js:540`；启动 `sweepStale` `app.js:263-268` | `bot.tryReminder`（`bot.js:219-353`）；`features/reminders`（`reminders.*@1`）；`routes/reminders.js`（loops 走 host，`cancel` 直调 service `reminders.js:78`）；桥接 `bridge/reminder_watch.py:114-173` 取 `/api/reminders/due|ack|permission`；`features/message` 与 `services/features/reminders` 入队；日记闭包入队（`app.js:177`） | fs、infra/time、store（lastActiveAt 回调） | 启动构造并 `load()`；内核不跑发送定时器，由桥接轮询 `/api/reminders/due`；无 stop 资源（同步文件 store） | 正常；`reminder.test.js` 28、`bot-reminder-admission.test.js` 10、`feature-capabilities-reminders.test.js` 31 pass |
| 18 | `runtime.plugins`（= `runtime.bot.plugins`，`UnifiedPluginRuntime`） | 插件安装校验、授权快照、Worker/Wasm 执行、生命周期 | `Bot` 构造器 `src/pipeline/bot.js:164-168`；`app.js:282,284` 资源 stop；`app.js:316` 注入 `hostCall`；`app.js:525-536` 包装 `stop` | `server.js:231-238` `plugins.start(reconcile)`；`routes/plugins.js`；`features/core`（`plugins.status@1`）；`features/processes`/`relay`；`PluginHost`；`PluginRelayManager`；`agentPluginTools`；`pluginTaskAuthorization`；`unifiedCapabilityDispatcher` | child_process、fs、pluginProcessManager、pluginProtocol、registry | 随 Bot 构造（`data/plugins`）；`server.js` listen 后 `start()` 每 500ms reconcile；关闭：先 `stopPluginLifecycles()` 再 `stop()`（`app.js:525-536`） | **M-01**：关闭时 `capabilities` 已先关闭，`app.stop@1` 无法投递；worker 测试受沙箱 EPERM 限制 |
| 19 | `runtime.capabilities`（= `runtime.bot.capabilities`，`UnifiedCapabilityDispatcher`） | 统一能力分发：provider 链（gate/observe/route/replace/enhance）与 host 能力 | `Bot` 构造器 `src/pipeline/bot.js:168-188` 定义 13 个 provider contract 的 builtin；`app.js:283,285`；`app.js:288-290` 注册 `createFeatureCapabilities(runtime)` 的全部 host | `runtime.chat.handle`（`app.js:410,417`）、`takeoverChat`（`app.js:351`）、`pluginLifecycle`（`app.js:465,483`）、`observeDispatched`（`app.js:494,504`）；`bot.js` 自身 9 处 `capabilities.invoke`；`PluginHost`/`features/hostCall` → `invokeHost`；`server.js:235` `reconcileTasks`；`hostTools`/`chatAgentTools` 经 `bot.capabilities.invokeHost` | unifiedPluginRuntime、registry、capabilitySchema、isolatedRunner | Bot 构造时创建并注册 builtin；`app.js` 末尾 `registerResource('capabilities', closeAndDrain)`；teardown 时被列为 `earlyDrains`（`server.js:112-118`） | **M-01** 关闭顺序问题；`unified-capability-dispatcher.test.js` 13、`unified-host-dispatch.test.js` 53 pass |
| 20 | `runtime.pluginHost` | 插件 `host.call` 门面（先校验授权再转发到分发器） | `src/app.js:314` | 仅 `runtime.plugins.hostCall` 闭包（`app.js:316`）调用；`UnifiedPluginRuntime.request`（`unifiedPluginRuntime.js:543`）是唯一来源 | runtime.plugins、hostCapabilities、runtime.capabilities | 启动构造；无独立资源（随 plugins 停止） | 正常；`plugin-host.test.js` 5 pass |
| 21 | `runtime.relayManager` | 插件本地 HTTP 中继（受授权约束的 `/api/*` 转发） | `src/app.js:317`；资源 `app.js:318`；`plugins.stop` 中再次 `stopAll()`（`app.js:530`，幂等） | `features/relay`（`relay.start/status/stop@1`）；`routes/plugins`?（不直接）；自身 1s reconcile | http、pluginTaskAuthorization、runtime.plugins | 构造即启动 1s timer；关闭 `stopAll()` | 正常；`plugin-relay-manager.test.js` 8 pass |
| 22 | `runtime.durableStore` | 持久任务存储 `data/host-tasks.jsonl` 的挂载对象 | `src/app.js:295-300`（`createDurableStore` + `capabilities.attachDurableStore`）；重放调度 `app.js:301-309` | **除 `app.js` 写入外无任何读取者**；实际消费者是 `runtime.capabilities.durableStore`（`unifiedCapabilityDispatcher.js:416-477`） | services/durableStore | `createRuntime` 同步创建并 attach；`setImmediate` 异步 `replayDurable()` | **M-02**：`submitDurable()` 在 `src/` 无调用点；`runtime.durableStore` 为死字段 |
| 23 | `runtime.chat` | 统一聊天入口：非流式 `handle` + 流式 `stream` | `src/app.js:414-420`；`createStreamingChat(runtime.bot, child('chat'), { takeOver, handle: handleChat })` | `adapters/gateway.js:261-262` 走 `chat.handle`；`http/chatHandler.js:36` 走 `chat.stream`；`routes/chat.js:23-26`（仅桥接 token） | bot、capabilities、streamingChat | 在 `gateways` 创建之前定义；`takeOver` 动态检查 `chat.handle@1` 是否有 replace 提供者 | 正常；`streaming-chat.test.js` 13 pass |
| 24 | `runtime.gateways` | 微信/Douyin 等网关集合（入站 / 出站 / 桥接状态） | `src/app.js:421-422`（`createGateways({ config, bot, logger, chat })`） | `app.js:510-522` 包装每个 `gateway.handleInbound` 以派发 `chat.dispatched@1`；路由 `bridge/wechat/care/chat/status/pat/reminders/stickers/moments`；`features/core`（`wechat.status/bridge.status`）、`features/moments`（`accountReady`）、`pluginRelayManager`（取 token） | adapters/gateway、bot、chat | 启动创建；包装在 `app.js` 末尾（`syncPluginStarts` 前） | 正常；包装依赖网关 `handleInbound` 方法还在（`runtime.chat.handle` 被网关闭包引用） |
| 25 | `runtime.pluginLifecycle` | `app.start@1` / `app.stop@1` 插件生命周期通知 | `src/app.js:424-490`（`syncPluginStarts`、`stopPluginLifecycles`）；启动同步一次 `app.js:524`；`server.js:232` reconcile 回调补发 | `server.js:232`（start 同步）、`app.js:528`（stop 前 await）；状态表 `flowStarts` 有界 512 | runtime.capabilities、runtime.plugins | 启动时已授权插件收一次 start；reconcile 以 id+hash+epoch+authRevision 签名去重；停机由 `plugins.stop()` 包装器先发 stop | **M-01**：正常停机收不到 stop（测试失败）；`plugin-lifecycle.test.js` 仅 fake spawn 下 5/6 pass |

### A2. 非 `runtime.*` 的模块级业务组件

| # | 模块 | 职责 | 入口 | 对外接口/主要消费点 | 依赖 | 注册/生命周期 | 风险/结论 |
|---|---|---|---|---|---|---|---|
| M1 | `src/services/search.js` | 单轮搜索唯一入口（路由→本地/API/专用天气/热榜/时间/地点→格式化证据） | `bot.searchForChat`（`bot.js:1892`）；`features/core` `search.query@1`（`core.js:107-140`） | `search()` 导出；被 `bot.js` 与 `features/core` 调用；`features/core` 传 `force:true`，`bot` 不传 | adapters/websearch、searchRouter、apiSearch、weather/lists/transport、core/search、clock | 无状态，按调用执行 | 已接入。路由在 Agent 默认模式下有意让位给聊天模型选工具（`searchRouter.js:10`、`bot.js:1297-1303`）；但强制预搜索有参数缺口（M-04/M-04b）。`search-service.test.js` 33、`search-router.test.js` 13、`search-bot.test.js` 11 pass |
| M2 | `src/adapters/searchRouter.js` | LLM 判断 need/kind/query/site/city/fresh/timeRange | 仅 `services/search.js:5,54,136` 调用 `route()`（`deps.route` 可注入测试） | `{route, parseRoute, SYSTEM, systemFor}` | infra/time、search/transport | 无状态 | 已接入但 Agent 默认路径绕过；非 Agent/插件接管/强制 force 的 `search.js` 才走；`search-router.test.js` 13 pass |
| M3 | `src/services/budget.js` | 价格表、峰谷时段、预算估算与费用试算（只读） | `routes/budget.js:8` `/api/budget/estimate`；`pipeline/usage.js:42-49` 调 `pricingFor/costOf` | `{estimate, dialogueBudget, systemVariants, costOf, PRICING, pricingFor, isPeakHour}`；`bot.js:55,110` 注入 usage | memory/constants、memory/tokens、memory/budgetPlan、persona、infra/time | 无状态 | 已接入；**M-06** 路由传入 `env.timezone` 与注释/usage 口径冲突；`budget-estimate.test.js` 9、`usage-display.test.js` pass |
| M4 | `src/memory/budget.js` + `budgetPlan.js` | 单轮预算语义（buildBudget/compareUsage/BudgetExceededError；分片计划） | `decisionPrompt.js:104-143`；`pipeline/usage.js:30`；`bot.js:108,1568`；`services/budget.js:20,141` | `buildBudget/assertWithinHardLimit/compareUsage`；`planBudget/nearestTier/TIERS` | memory/constants、tokens | 无状态 | 正常；`memory-budget.test.js` 8、`memory-budget-plan.test.js` 20 pass |
| M5 | `src/pipeline/chatAgentTools.js` | 本轮工具目录/自述/资格判断/预算 | `bot.js:27,109,1299,1358,1581,1587-1595`；`decisionPrompt.js:49-50` | `{eligible, catalog, brief, budgetFor}` | persona/prompt（`lookupSlug`）、agentPluginTools、hostTools、agentLoop（MAX_CALLS）、memory/knowledge（动态 require 在 catalog 的 execute 内 `chatAgentTools.js:30`） | 无状态（每次调用读取 bot 配置/能力/消息） | 已真实接入；`chat-agent-tools` 非插件用例 10/12 pass、失败 2 条为 worker spawn EPERM 环境（见 0 节说明） |
| M6 | `src/pipeline/agentLoop.js` | 受限 schema 校验的 Agent 工具循环（最多 N 次调用、45s、参数/结果字节上限） | `bot.completeChat` `bot.js:1594` | `{runAgentLoop, MAX_CALLS}` | llm/client（LlmError/FRIENDLY/stripThinking）、dsmlToolRequest | 每轮调用创建 AbortController/计时器并在 finally 清理 | 已接入；错误吞没（M-08）；`agent-loop.test.js`、`agent-llm.test.js` pass |
| M7 | `src/pipeline/chatAgentClient.js` | 把不支持 function calling 的模型包装成文本工具协议；把原生联网与 function 工具分开 | `bot.completeChat` `bot.js:1592` | `createChatAgentClient(llm, options, onUse)` | llm/client | 每次 Agent 回合一个包装实例；`nativeHistory` 有界 Map（按 id 存，未见清理上限，见待确认） | 已接入；`chat-agent-client.test.js` pass |
| M8 | `src/pipeline/hostTools.js` | 个人 Agent 宿主工具声明表（memory_recall/contact_lookup/self_status/diary_read/moments_read/voice_status/moments_interact） | `chatAgentTools.js:5,59,66-101` | `SPECS` 被 `hostTools()` 转成工具；执行只走 `invokeHost` | 无直接 require（数据经 bot.capabilities/msg）；纯声明式 | 模块级常量 | 已接入；副作用工具 `moments_interact` 每次只执行一次（`chatAgentTools.js:75-96`）；`agent-host-tools.test.js` pass |
| M9 | `src/services/agentPluginTools.js` | 列出经同意/授权的插件 Agent 工具并包装 `runtime.invoke` | 仅 `chatAgentTools.js:4,55` | `{listAgentPluginTools}` | pluginProtocolRegistry.json、runtime.pluginRuntime | 无状态 | 已接入；授权双闸（list 时 consent + runtime.invoke 时 agentConsent 再查，`unifiedPluginRuntime.js:383-389,431`）；`plugin-agent-tools-fakehost` 12 条失败均为 worker EPERM，非授权用例通过（2 pass） |
| M10 | `src/services/pluginTaskAuthorization.js` | 外部副作用任务的授权冻结/复核（pluginId+hash+epoch+authRevision+calls） | `app.js:45,539-543` 注入 `pluginAllowed`；`features/core/moments/message/reminders/stickers.js` 冻结；`pluginProcessManager/pluginRelayManager` 复核 | `{capturePluginAuthorization, isPluginTaskAuthorized}` | 无（仅依赖传入的 plugins 端口） | 无状态 | 已接入 4 类队列（reminders/stickers/moments/publisher）+ processes/relay；`plugin-task-authorization.test.js`、`plugin-moments-authorization.test.js` pass |
| M11 | `src/services/pluginProtocol.js` + `pluginProtocolRegistry.json` | manifest/schema/agent tool 校验与协议注册表（唯一协议事实源） | `unifiedPluginRuntime.js:7,10`；`scripts/verify-market-plugins.js:17`；测试；`pluginSdk` | `validateManifest/validateThemeManifest/validateAgentToolManifest/validateProviderInterval/...` | 无（JSON 注册表） | 模块级 | 运行校验与脚本校验有重复实现（M-11） |
| M12 | `src/services/pluginProcessManager.js` | 4 级插件派生进程管理（并发/审批/日志/终止） | `runtime.plugins.processes`（`unifiedPluginRuntime.js:221`）；`features/processes.js:4-6`；`unifiedPluginRuntime.reconcile` `unifiedPluginRuntime.js:587` | `process.start/status/cancel@1`（host）；`stop()` 由 runtime.stop 调 `processes.stop()` | child_process、fs、pluginTaskAuthorization | 随 UnifiedPluginRuntime 构造；reconcile 随 plugins.start 500ms | 已接入；子进程相关测试本轮受沙箱限制（`plugin-process-manager.test.js` 未运行） |
| M13 | `src/services/streamingChat.js` | 流式聊天 SSE 事件生成（takeover / 非 takeover 两路） | `app.js:416-419` `createStreamingChat(runtime.bot, ..., {takeOver, handle: handleChat})` | `runtime.chat.stream` → `http/chatHandler.js:36` | bot、capabilities（经 takeOver 回调） | 每次 stream 调用闭包 | 已接入；`streaming-chat.test.js` 13 pass |
| M14 | `src/services/configCommands.js` | 功能开关/朋友圈设置的统一校验+落盘+热重载 | `src/http/routes/features.js:4,17` `applyFeatureToggle`；`routes/moments.js:8,76,88,104`；`services/launcherSnapshot.js` 离线 | `prepareFeatureCommand/applyFeatureToggle/prepareMomentsSettingsPatch/applyMomentsSettings/prepareMomentsPublishPatch/momentsSettings` | infra/features、configValues、configPatch | 无状态 | 已接入（在线 + 离线共用） |
| M15 | `src/services/remoteImage.js` | 插件远程图片下载与落盘校验 | `features/message.js:24,123,130`（`message.sendImage@1` 的 url 分支） | `{fetchImage, saveImage}` | global fetch（`runtime.fetchImpl` 可选注入，生产未赋值） | 无状态 | 已接入；`runtime.fetchImpl` 仅测试/自定义注入点（待确认是否需正式配置） |
| M16 | `src/services/apiProbe.js` | 设置页「测试连接」：搜索 API/语音识别探针 | `routes/settings.js:18` `probe(runtime.config, body)`；`services/settings.js:18` `voiceKey` | `{probe, voiceKey}` | infra/config、adapters/search/deepseek,zhihu、fetch | 无状态 | 已接入；无独立测试文件按名检索到（`apiProbe` 关键字仅源码命中）；静态确认 |
| M17 | `src/services/care.js`（+`careChat.js`） | 主动搭话规则/目标/时间窗 + 生成 | `features/core.js:43-84`（`care.decide@1`/`care.context@1`）；`routes/care.js:57`；`careChat` 供路由生成 | `careDecide/normalizeCare/carePermissions/careWhitelist/careTargets`；`careChat` 生成 | config、contacts、infra/time、llm、store | 无状态函数 + 调用方注入 | 已接入；`care.test.js/care-chat/care-targets` 存在；`care.js` 路由直写 `runtime.store`（M-12） |
| M18 | `src/services/features/index.js` + 14 个领域模块 | 63 个 host 能力的唯一装配点（`core, reminders, stickers, diary, digest, moments, contacts, personaSettings, memory, message, pat, processes, voice, relay`） | `app.js:42,288-290`；夹具经 `hostCall.js`/`hostCapabilities.js` 就地装配 | `createFeatureCapabilities(runtime)` 返回 `{能力名: handler}`；被 `UnifiedCapabilityDispatcher.defineHost` 注册 | 各域模块 | 启动注册；`createFeatureCapabilities` 对重复能力报错（`features/index.js:39`） | 已接入。脚本比对：registry 64 calls = 63 implemented + 1 disabled（`message.submit@1`）；无缺失 handler；`feature-capabilities-*` 除 EPERM 环境失败外 pass |
| M19 | `src/services/pluginSdk.js` | 插件 SDK 能力目录派生（将 registry 翻成扁平行） | 仅测试 `tests/plugin-sdk-catalog.test.js:15` require；**生产 src/scripts/tools/launcher 未发现引用** | `{CAPABILITIES, createSdkCatalog, assertCatalogueComplete, missingHosts}` | pluginProtocolRegistry.json | 模块级 | **疑似孤立/仅测试**（M-09，待确认外部作者 CLI 是否加载） |
| M20 | `src/services/stickerLibraryLocal.js` | 离线读取表情包库存的 CLI/模块（stdout 输出 JSON） | `if (require.main === module)` 可执行；仅测试 `tests/sticker-library-local.test.js:8` require | `{run}` | adapters/stickers、configPath、stickerMeanings | 模块级 CLI | **疑似孤立/仅测试**（M-09）。当前启动器本地脚本 `launcher_flutter/scripts/local-stickers.cjs` 已直接用 adapters，不引用它 |
| M21 | `src/services/stickerManagement.js` + `stickerPackManagement.js` | 表情包语义识别/匹配/重扫 与 资源包目录/预览/安装/导出/卸载/重建 | `routes/stickers.js:23-24` require；`:76,84` 直接调用 | `semanticRequest(service,generation,action,body)`；`packRequest(...)` | stickerService、adapters/sticker* | 每次请求执行 | 已接入；`sticker-*` 测试较多（本轮仅跑部分） |
| M22 | `src/services/launcherSnapshot.js` | 启动器离线读取/保存设置快照（不启动内核） | `launcher_flutter/lib/platform/launcher_platform.dart:197-199` 通过子进程调用 `src/services/launcherSnapshot.js`；`launcher_flutter/scripts/test-local-configuration.cjs:6` | `{readSnapshot, saveLocalConfiguration}` | config/configPatch/configCommands、fs | 离线脚本单次执行 | 已接入启动器离线路径（非 `src` require 图能发现，已核实） |

---

## B. 关键业务调用链（入口 → 关键跳转 file:line）

### B1. 微信聊天主管线（非接管 + 接管两分支）

1. 入站：`src/adapters/gateway.js:225` `Gateway.handleInbound(payload)`；若 `local` 记心跳 `:228-229`；附 `msg.bridgeStatus` `:233`。
2. 调聊天入口：`gateway.js:261-262` `this.chat.handle(msg,{localWechat,signal,deadline})`。
3. 接管分流：`src/app.js:409-413` `handleChat` → 若无 `chat.handle@1` provider：`runtime.bot.handle(message, options)`（`:410`）；否则 `runtime.bot.queueSession(key, () => takeoverChat(...))`（`:412`）。
4. 全接管：`app.js:342-407` `takeoverChat` → `capabilities.invoke('chat.handle@1', ...)`（`:351`）→ `preflight` 由 `chatPreflight` 做魔咒/禁言/去重占位（`:324-338`）；`builtin` 回调（`:356-368`）或结果阶段 `bot.finishTakeoverReply`（`:406`）。
5. Bot 入口：`src/pipeline/bot.js:1864-1868` `handle` → `queueSession` `:1877-1885`（同会话串行）→ `_handleOnce` `:1944-2014` → `decide` `:801-864` → `_decide` `:968-1360`。
6. `_decide` 主顺序：`prepareIncoming` `:969`；建会话 `:986`；去重 `:996-999`；写用户消息 `store.appendMessage` `:1071`；`tryReminder` `:1147`；退场/管理命令 `:1167-1184`；静音闸 `:1189`；触发判定 `:1195`；插件门禁 `preReplyAction` `:1197`（`bot.js:643-659`）；地址守卫 `:1205-1209`；回复配额 `:1216`；知识库 `:1222-1225`；固定话术 `:1237-1279`；搜索 `:1292-1341`；记忆 `loadMemoryContext` `:1356`（`bot.js:929-966`）；提示词决策 `buildPromptDecision` `:1357`（`decisionPrompt.js:4-177`）。
7. 生成：非流式 `_handleReply` `bot.js:2016-2171` → `completeChat` `:1579-1609`（Agent 分支 `:1581-1601`，普通 `:1604`）→ `recordUsage` `:2133` → `finishReply` `:2134`（`:1781-1802`：`transformPluginReply` `chat.reply@1` `:1428-1454` → `applyBeforeSend` `chat.before_send@1` `:725-741` → `finalize` `:1804-1817` → `finalizer.finalize` `finalize.js:24-238`，落库 `:135`、日记标记展开 `:167-174`、气泡 `:182-237`）。
8. 流式：`http/chatHandler.js:36` `runtime.chat.stream`（`services/streamingChat.js:11-163`）→ 非接管 `bot.decide` `:59` → `bot.generate` `:111`（Agent 分支 `bot.js:1658-1663` 调 `completeChat`）→ `finishReply` `streamingChat.js:140`。
9. 网关观察者：`app.js:510-522` 包装 `gateway.handleInbound`，结果后 `observeDispatched` `:492-509` → `capabilities.invoke('chat.dispatched@1', ...)` `:504`；Bot 自己 observe ignore 路径 `bot.js:764-780, 1984-1985`。
10. 应用生命周期：启动通知 `syncPluginStarts` `app.js:451-471,524`；停机 `stopPluginLifecycles` `app.js:476-488`（**M-01 在此失败**）。

**覆盖**：`streaming-chat.test.js`、`search-bot.test.js`、`bot-reminder-admission.test.js` 等 pass；`plugin-lifecycle.test.js` 正常停机用例 fail（见 M-01）。

### B2. Agent 工具循环（内置只读 → 插件工具 → 宿主工具）

1. 资格：`src/pipeline/chatAgentTools.js:9-13` `eligible(bot)` 要求 `config.agentTools.enabled===true`、`!llm.isMock`、`supportsAgentTools||supportsTextAgent`、且没有 `chat.search@1`/`chat.generate@1` provider（插件接管搜索/生成优先）。
2. 决策期：`bot.js:1299-1303` `const useAgent = chatAgentTools.eligible(this)`；`shouldSearch = !useAgent || mustSearch`；决策返回后 `bot.js:1358` `if (useAgent && decision.action==='reply') agentDecisions.add(decision)`。
3. 自述同源：`decisionPrompt.js:49-50` `chatAgentTools.brief(bot,msg)` → `chatAgentTools.js:122-148` → `catalog(bot, undefined, msg)` `:20-60`；`persona/prompt.js:583` `if (toolsBlock) statics.push(toolsBlock)`。
4. 执行入口：`bot.js:1581-1601` `completeChat`：`agentDecisions.delete(decision) && chatAgentTools.eligible(this)` → `catalog(this,onUse,decision.msg)` `:1587` → `createChatAgentClient` `:1592` → `runAgentLoop({llm,system,turns,tools,signal,maxCalls:budgetFor(tools),logger})` `:1594-1595`。
5. 工具表：`chatAgentTools.js:20-60`：内置 `slang_lookup` `:24-26`、`knowledge_search` `:27-31`（`memory/knowledge.recall`）；`web_search` `:32-39` 走 `bot.capabilities.invokeHost('search.query@1',...)`；`context_lookup` `:40-54` 走 `bot.searchForChat({message},{route,signal})`；插件工具 `listAgentPluginTools(bot)` `:4,55`；宿主工具 `hostTools(bot,msg,onUse)` `:66-101`。
6. 预算：`chatAgentTools.js:105-107` `budgetFor` 有宿主工具→4，否则→2；`agentLoop.js:131-211` `budget` 控制 `toolChoice` 与 `calls.length > remaining` 拦截；单次调用 45s 总 deadline `:138-140`，参数 8KiB `:10,83`，结果 4KiB `:11,107-128`。
7. 校验：`agentLoop.js:63-101` `registerTools/prepareCalls`（名称正则、重复、JSON 参数、schema、ID 去重）；`compileSchema` `:27-61` 只接受受限 schema 子集。
8. 模型传输：`createChatAgentClient` `chatAgentClient.js:32-92`：原生支持且无 webSearch 时直接返回 llm（`:34`）；否则文本协议：`llm.complete({..., purpose:'chat', webSearch, readUrl, isControlResponse, ...})` `:61-79`，工具定义 JSON 放 system `:58`，工具返回转 user `:42-47`；原生 `completeAgent` 路径 `llm/client.js:771-845`。
9. 插件工具：`agentPluginTools.js:5-40` 读 `bot.pluginRuntime.installed()`，校验 `policy.levels [2,4]`、`provides['agent.tool@1']`、`agentTools`、consent（`:7-21`）→ 工具 execute `:31-34` 调 `runtime.invoke(approval, 'agent.tool@1', {tool,args}, {signal, agentConsent: consent})` → `unifiedPluginRuntime.js:374-425` 再次 `current(flow)`、consent、schema 校验、deadline、队列 → worker spawn `:459-482`。
10. 宿主工具：`hostTools.js:48-244` 的 `run({bot,msg,args,invoke})` 全部经 `bot.capabilities.invokeHost(name,input,{...options,signal})`（`chatAgentTools.js:91-94`）；`moments_interact` 需主人原话同意（`hostTools.js:36-44,204-223`）、使用桥接当前确认账号（`:224-237`），只排队返回 `unconfirmed:true`（`:238-241`）。
11. 结果：`bot.js:1600` 若调用过工具或含插件工具则 `sanitizePluginReplyText(answer)`；`agentLoop.js` 工具执行错误统一 `{"error":"tool_failed"}`（`:103,224-229`，见 M-08）。

**覆盖**：`agent-loop.test.js`、`agent-llm.test.js`、`agent-host-tools.test.js`、`agent-tool-selfawareness.test.js`、`chat-agent-client.test.js` pass；`chat-agent-tools.test.js` 非插件用例 pass、2 条插件 worker 用例因 spawn EPERM 失败；`plugin-agent-tools-fakehost.test.js` 仅 2 条非 worker 用例 pass，其余 EPERM。

### B3. 插件持久任务与授权（队列冻结 → 领取/回执 → 复核；含 durable 缺口）

1. 授权来源：`UnifiedPluginRuntime.read(id)` `unifiedPluginRuntime.js:226-278` 读 `grant.json` + `plugin.json` + 入口哈希并返回 `{id, level, calls: approvedCalls.filter(enabled), packageHash, epoch, authRevision: sha256(grant), settings}`。
2. 冻结：`capturePluginAuthorization(plugin)` `pluginTaskAuthorization.js:18-32` 要求 id/hash/epoch/authRevision/calls 齐全，截断后返回 `pluginId/pluginHash/pluginEpoch/pluginAuthRevision/pluginCalls`；调用方再补 `pluginCall`。
3. 复核：`isPluginTaskAuthorized(plugins, item, callName)` `pluginTaskAuthorization.js:48-77`：需要 `plugins.enabled()`/未 closed、冻结字段齐全、`item.pluginCalls.includes(callName)`、`plugins.current(flow)` 读盘快照仍一致（`unifiedPluginRuntime.js:302-315`），再核对 fresh.calls 包含 callName（`:74-75`）。
4. 注入：`app.js:538-543` `pluginAllowed = (item,callName)=>isPluginTaskAuthorized(runtime.plugins,item,callName||item?.pluginCall)`，赋给 `reminders`、`stickerService`、`moments`、`momentsPublisher`。
5. 提醒队列：`features/reminders.js:17-30` `reminders.create@1`（`capturePluginAuthorization` + `reminders.add`）；`reminderService.js:171-219` `add` 里 `:206-212` 再校验 `pluginTaskAllowed`；`due()` `:380-434` 领取前再次 `pluginTaskAllowed`（`:396-401`）；`expire()` `:310-365` 撤权/重启作废（`:315-320`）；桥接侧 `bridge/reminder_watch.py:124-137` 发送前再问 `/api/reminders/permission`，`routes/reminders.js:36-40` → `features/reminders.js:91-98` `reminders.permission@1` 返回 `item.status==='sending' && service.pluginAllowed?.(item,item.pluginCall)`。
6. 消息/封面/图片：`features/message.js:53-72` `message.send@1` → `runtime.reminders.enqueueNow({kind:'plugin', ...authorization, pluginCall:'message.send@1', delivery})`（`reminderService.js:225-288`，`:265-269` 写归属、`:279-281` 入队校验）；`message.sendCover@1` `:74-107`（`delivery:'cover'` + idempotencyKey `:88-105`）；`message.sendImage@1` `:109-137` → `runtime.stickerService.enqueueFile/enqueueImage`（`stickerService.js:392-425`）。
7. 表情包：`features/stickers.js:26-32` `stickers.enqueue@1` → `stickerService.add` `:263-276` 冻结归属（`:267-274`）；`claim` `:430-455` 领取前校验 `pluginAllowed(job, job.pluginCall)`（`:435-441`）；`reconcile` `:202-261` 中 `:224-228` 撤权即取消/标 unconfirmed。
8. 朋友圈：`features/moments.js:38-45` `pluginTask(plugin,callName)`；`request@1` `:65-72`、`action@1` `:74-81`、`publish@1` `:110-126`；`moments.js:545-566` `start` 写归属，`:261-269` `pluginTaskAllowed`，`:633-643` `claim` 校验，`:653-671` `begin` 校验；`momentsPublisher.js:265-274` `queueDraft` 写归属，`:153-161` `pluginTaskAllowed`，`:297-306` claim/`:378-406` complete 校验。
9. 进程/中继：`features/processes.js:4-6` → `pluginProcessManager.start` `:46-48`（`isPluginTaskAuthorized(...,'process.start@1')`）；`features/relay.js:4-7` → `pluginRelayManager.start` `:75-77` `owned()` `:61-67`，请求前 `:149-153` 再查，`reconcile` `:257-263` 撤销关闭监听。
10. **持久任务**：`unifiedCapabilityDispatcher.js:415-446` `attachDurableStore` / `submitDurable`（先落盘再以 key 幂等执行，成功/不可重试失败移除）；`app.js:293-309` 只 `createDurableStore` + `attachDurableStore` + `setImmediate(replayDurable)`；**全 `src/` 无任何 `submitDurable(` 调用**（grep 仅定义与测试 `tests/durable-replay.test.js`），即生产 `data/host-tasks.jsonl` 永远没有写入者，启动 `replayDurable()` 恒为空。`tests/durable-replay.test.js`、`tests/durable-store.test.js` 直接调用并通过。

**覆盖**：`plugin-task-authorization.test.js`、`plugin-moments-authorization.test.js`、`stickers-plugin-attribution.test.js`、`durable-replay.test.js`、`durable-store.test.js` pass；`plugin-lifecycle.test.js` 正常停机 fail（M-01）。

### B4. 记忆读写、召回与晋升

1. 写：`bot.js:1067-1087` `store.appendMessage`（回复写库在 `finalize.js:133-163`）→ `memory/store.js:225-255`（`episode.ensureEpisode/rotateIfNeeded` `:231-232`、`touchEpisode` `:249`、抽取自述/事实 `:292,324-338`、`chatStore.appendMessage` `:242`）。
2. 读（每轮）：`bot.js:929-966` `loadMemoryContext`：`features.relations` 开关 `:930`，`memory.recall(this.store,{key,uid,query,...,recallArchive:features.isOn(memoryV2),sharedPool:features.isOn(memoryV2)})` `:935-953`。
3. `memory/index.js:110-161` `recall`：`store.buildContext` `:114`；`recallArchive` 时 `store.searchArchive` BM25 + `renderRecall` `:121-132`；`sharedPool` 时 `store.sharedFor` + `renderShared` `:140-154`。
4. 上下文拼装：`decisionPrompt.js:9-20,53-98` 取 `mem.recent` 裁当前消息、`mem.block/relationsBlock/momentsBlock` 放尾部（`memoryBlock` `:98`）→ `bot.buildTurns` `:99`；`persona/prompt.js` 组装 system。
5. 后台晋升/摘要：`app.js:188` `store.llm = runtime.llm`；`app.js:272-281` `store.startupRecovery({llm})` → `store.js:1112-1157` 关闭空闲 episode（`episode.closeIdleEpisodes` `:1125`）+ 压缩；`store.sweep` 在启动 `app.js:113` 和 `store.js:1160+`；`episode.closeEpisode` 写 subjects/timeline（`episode.js:228-304`）。
6. 共享池晋升：`store.promoteFact(key,uid,target,opts)` `store.js:540-553` → `sharedStore.promote` `sharedStore.js:60-99`（canPromote 策略 `scope.js`、redact、幂等合并）；**仅测试直接调用**（`tests/memory-v2-shared.test.js:107+`），`src/` 无调用者，`memory/index.js:205-218` 只是转发，`routes/`、`features/`、`launcher` 均无入口 → 共享池永远空（M-03）。`revokeShared` 同。
7. 未完成门面：`memory/index.js:181-199` 导出 `ingest`（无调用）、`consolidate()`/`forget()` 固定返回 `{skipped:true, reason:'not_implemented'}`；`tests/memory-v2-recall.test.js:67-68` 只断言 skipped。实际 pipeline 仍直接依赖 `store`/`memory/budget`/`memory/calibration`/`memory/knowledge`（`bot.js:52-55,108-110,1071`），与 `index.js:8` 注释“只 import 这一个文件”不符（M-07）。

**覆盖**：`memory-v2-recall.test.js`（4）、`memory-v2-shared.test.js`（11）、`memory-budget*.test.js` pass；未发现共享池生产端到端测试。

### B5. 人设打包 / 保存 / 热更新

1. 写入：`routes/persona.js:34` `hostCall(runtime,'persona.write@1',body)` → `features/personaSettings.js:61-67`（插件路径删 `model` 等敏感字段 `:16-18,64-66`）→ `services/persona.js:38-103` `applyPersonaPatch`。
2. 校验：`services/persona.js:63` `checkPersonaTokens(runtime, patch)`（`persona/tokenCheck.js` 调 llm 精确/估算计数）→ `:64-76` 超限返回 `{ok:false}`；`conflictInput/currentPersonaWarnings` 检查提示词冲突（`:17-36`）。
3. 落盘：`:77` `personaStore.save(config,patch)` → `persona/store.js:85-163`：归属 config 的键写 `saveConfigPatch` `:102-107`，`data/persona.json` 原子写 `:135-146`，`apply(config,forApply)` `:147` 立即生效；`MIRROR_PATHS` 把 `persona.name` 镜像到 config.json `:81-100`（桥接可读）。
4. 预设/打包：`services/persona.js:106-136` `savePersonaPreset`；`:180-196` `importPersonaPreset`（`presets.load`→`presets.toPatch`→`applyPersonaPatch`）；`:168-171` `shareDocument`（`presets.fromConfig` 导出）；`:139-159` 删除/重命名；`routes/persona.js` 其余预设路由。
5. 热更新：`app.js:544` `watchConfigFile(runtime)`（`configPatch.js:472-504`）→ `reloadRuntimeConfig` `configPatch.js:253-275`：`loadConfig` `:254` → `personaStore.apply(next, load(next))` `:256-257` → `mergeConfigInPlace(runtime.config,next)` `:258` → `store.replan` `:260` → 重启 locationProbe `:265-267` → `momentsPublisher.reconcile` `:269` → `moments.startAutoRead` `:271` → `stickerService.reconcile` `:272` → `llm.reload` `:273`。API 保存走 `applyConfigPatch` `:362-373`→`reloadRuntimeConfig` `:370`；`saveConfigPatch` `:511-522` 直接原地写回当前 config 对象。
6. 预设同步：`persona/store.js:157-161` 保存时 `presets.updateFromConfig` 回写当前预设；失败抛“已保存但预设同步失败”（部分成功语义，`:161`）。

**覆盖**：`persona-*.test.js`、`feature-capabilities-persona-settings.test.js`（1 pass/1 条 EPERM 环境失败）、`persona-token.test.js` 等；本轮未发现此链功能缺陷。循环依赖见 M-10。

### B6. 日记

1. 定时：`diary.js:48-63` `start()` → `scheduler.every('diary.tick',15000,...)` `:57`；`tick()` `:172-206` 检查开关/时间/已有文件/失败次数 → `generate(true)` `:205`。
2. 手动：`routes/diary.js:15-19` `/api/diary/generate` → `hostCall('diary.generate@1')` → `features/diary.js:19-22` 触发 `runtime.diary.generate()` 不 await，立即返回 status（202）。
3. 生成：`diary.js:208-226` `generate`（单飞 `pending`）→ `write(automatic)` `:386-485`：`skipExisting` `:390` → `ownerTarget` 找主人微信私聊会话 `:391,229-276` → 收集当日与主人的 user/assistant 行 `:404-413` → `llm.complete` `:434-441` → 原子写文件 `:447-473` → `saveIndex` `:474` → `deliver(target,content)` `:475,368-384` → 入队 `this.enqueue`（`app.js:177` → `runtime.reminders.enqueueNow({...kind:'diary'})`）。
4. 读取：`finalize.js:167-174` 展开 `[[diary:日期|latest]]` → `bot.expandDiaryMark` `bot.js:1701-1712`（仅主人私聊 `msg.isMaster && chatType==='private'` 允许读，否则删标记）→ `diary.readForChat` `diary.js:338-365`；提示在 `decisionPrompt.js:74-78`；宿主工具 `diary_read` `hostTools.js:130-143` → `diary.read@1` `features/diary.js:26-36`。
5. 启动状态：`app.js:180` `diary.start()` → `restoreExisting` `diary.js:52,144-157`。

**覆盖**：`diary.test.js` 31 pass。

### B7. 提醒

1. 自然语言设置：`bot.js:1146-1149` `tryReminder` → `looksLikeReminder` `reminderService`/`core/reminder` 解析 `bot.js:308-311` → 调 host `reminders.create@1` `bot.js:326-334`→`features/reminders.js:17-30`→`reminderService.add` `:171-219`；失败降级本地 `bot.js:315-338`/`335-337`。
2. 列表/取消：`bot.js:250-305` 用 `reminders.pendingFor@1` `features/reminders.js:41-44`；取消 `reminders.cancel@1` `bot.js:271,294` → `reminderService.cancel` `:495-505`；`cancelAll` 二次确认 `bot.js:244-277`。
3. 到期领取：内核无发送定时器；桥接 `bridge/reminder_watch.py:166-172` 轮询 `GET /api/reminders/due` `:167` → `routes/reminders.js:84-88` → `reminders.due@1` `features/reminders.js:76-80` → `reminderService.due` `:380-434`（领取置 `sending`、`claimedAt`、过期/额度/刚聊过/插件授权校验）；`:437-454` `nextDueAt` 给桥接睡眠。
4. 回执：桥接发送后 `POST /api/reminders/ack` `bridge/reminder_watch.py:160-164` → `routes/reminders.js:90-102` → `reminders.ack@1` `features/reminders.js:83-87` → `reminderService.ack` `:457-493`（成功 done、不确定 unconfirmed、普通失败 5 分钟重试一次）。
5. 启动清理：`app.js:262-268` `sweepStale()` → `reminderService.expire(strict=true)` `:367-370,310-365`。
6. UI/规则：`routes/reminders.js:42-51` 列表 + `reminders.rules@1` `features/reminders.js:47-57`；创建路由 `:55-72` 走 `reminders.create@1`；取消路由 `:74-82` 直调 `service.cancel`（注释说明响应体兼容）。

**覆盖**：`reminder.test.js` 28、`bot-reminder-admission.test.js` 10、`feature-capabilities-reminders.test.js` 31 pass。

### B8. 朋友圈（读取 / 互动 / 发表 / 评论 / 自动评论）

1. 读取/互动入口：`routes/moments.js:141-148` `/api/moments/read|action` → `hostCall('moments.request@1'|'moments.action@1')` → `features/moments.js:65-81` → `moments.request/action`（`moments.js:596-613,673-687`）→ `moments.start` `:545-566`（`this.job` 单任务、TTL 5 分钟）。
2. 桥接领取：`bridge/moments.py:324` `/api/moments/permission` → `routes/moments.js:153-163` → `moments.claim@1` `features/moments.js:128-138`（带 id 走 `runtime.moments.begin(id,account,confirmedAccount)`）→ `moments.begin` `:653-671`（校验授权/账号/状态，action 任务 reading→executing）；`:164-168` `/api/moments/claim` → `moments.claim` `:625-652`（queued→reading）；`bridge/moments.py:343` 调 `/claim`。
3. 完成：`bridge/moments.py:419` `/api/moments/complete` → `routes/moments.js:169-172` → `moments.complete@1` `features/moments.js:140-144`（`body.publishStatus` 走 publisher，否则 `runtime.moments.complete`）→ `moments.complete` `:688-747`：action 任务 → `unconfirmed/failed`（`:710-716`），读取任务 → 规范化 items、`saveLatest` `:740`、`scheduleAutoLike` `:741`、`onReadComplete` `:743`（app 注入 → `MomentAutoComment.onRead` `app.js:240`）。
4. 自动点赞：`moments.complete` → `scheduleAutoLike` `moments.js:345-369` → scheduler/定时 `_autoLike` `:428-480`（调用 `judgeLikes` 判断 + `action` 类界面操作；同一 job 锁）。配置关则不动。
5. 自动读取：`app.js:228` `moments.startAutoRead()` → `moments.js:481-509` 按 `moments.autoReadEveryHours` 登记 `moments.autoRead`（夜间 0-7 点跳过 `:494-496`）；默认 0（关）。
6. 定时发表：`features/moments.js:110-126` `moments.publish@1`（`test` → `publisher.queueTest` `momentsPublisher.js:281-290` → `startGeneration` `:341-363` → `generate` LLM `:190-242` → `queueDraft` `:253-275`）；`gate` 仅桥接（plugin 调用拒绝 `features/moments.js:115`）→ `publisher.allowed` `:365-376`；`moments.claim@1` 在 `features/moments.js:135-136` 回退 `momentsPublisher.claim` `momentsPublisher.js:292-339`（定时阈值、配额占位、`queued→sending`）；`moments.complete@1` 转 `publisher.complete` `:378-406`。
7. 评论：`app.js:229-233` `MomentComments` + scheduler 30s `tick`（`momentComments.js:127-134`）→ `check/generate/send` `:170-274`；transport = `moments.commentTask` `app.js:231` → `moments.js:568-595`（共用 `this.job` 单任务锁，读取评论/发送评论）；控制路由 `routes/moments.js:32-45`（仅本机）。
8. 主动评论：`moments.onReadComplete` → `MomentAutoComment.onRead` `momentAutoComment.js:207-221` → `run` `:323-387`（`eligible` `:240-258`、`compose` LLM `:298-322`、`moments.commentTask` 发送、`contacts` 解析发布者）；路由 `routes/moments.js:47-54`（仅本机）。
9. 能力/权限：`features/moments.js:9-11` 声明 `claim/complete` 只登记给宿主（不在 levels.4.calls）；`moments.*` 暴露清单见 registry（`moments.request/action/publish/result/settings/snapshot/latest`）。

**覆盖**：`moments.test.js` 32、`moment-auto-comment.test.js` 14、`moment-comments.test.js` 8、`feature-capabilities-moments.test.js` 7、`refactor-t03-moments-caller.test.js` 5、`plugin-moments-authorization.test.js` pass；桥接 Python 侧本轮未运行集成（待确认，仅静态 + 内核测试）。

### B9. 表情包

1. 生成：`features.stickers` 默认关（`infra/features.js:22`）；`bot._handleReply` `bot.js:2024-2041`：模型标记 `[[sticker:分类]]` 或私聊直接索要/复读请求 → `bot.stickerFor`（`bot.js:1692` → `pipeline/stickers.js:9-54` `stickerOps.stickerFor` → `this.stickerService.plan(msg,category,choice)`）。
2. plan：`stickerService.js:324-377` `reconcile` 开关、在飞互斥、分类/精确图解析（`meanings.resolve` / `stickers.pick`）、`add(hit,...,'reserved')` `:361`、写会话事件账 `_note(job,'queued')` `:375`（`_note` `:294-322` → `store.appendEvent/updateEvent`）。
3. 桥接队列：`routes/stickers.js:60-63` gate、`:275-288` pending/claim、`:290-307` cancel/ack → `hostCall('stickers.gate/pending/claim/cancel/ack@1')` → `features/stickers.js:22-46` → `stickerService.gate/pending/claim/cancelReserved/ack`（`stickerService.js:426-499`）。
4. 手动/插件：`routes/stickers.js:260-273` `/api/stickers/test` → `stickers.enqueue@1` → `features/stickers.js:26-32` → `stickerService.enqueue` `:378-391`（插件归属）；`features/message.js` 发图 → `stickerService.enqueueImage/enqueueFile` `:392-425`。`message.status@1`（`features/message.js:32-52`）查 `runtime.reminders.items`（kind=plugin）与 `stickerService.jobs`，按 pluginId/hash/epoch/authRevision 归属过滤。
5. 回执记账：`ack` `:471-494` → `_note(job,status)` 把结果写回会话事件，模型下轮可见；凭据/图片校验在 `claim` `:430-455`。
6. 维护：`server.js:247-251` `startMaintenance()` → `stickerService.js:79-100,143-199`（`importPresets` + `migrateLegacyAsync` + 语义索引）；`reconcile` `:202-261`。
7. 管理与含义：`routes/stickers.js:66-113,140+` 直读磁盘/缩略图/资源包/语义请求 → `stickerManagement.js`/`stickerPackManagement.js`/`stickers`/`stickerMeanings`/`stickerIndex`；`stickerPacks`、`stickerPackArchive`、`stickerCatalog`、`stickerDescriptions.json` 经它们使用。
8. 清空/超时：`reconcile` `:223-239`（插件撤销或 90s 超时改状态、`_note`）；`stop` `:59-72`。

**覆盖**：本轮运行 `stickers-plugin-attribution.test.js` pass；`sticker-service.test.js`、`sticker-runtime.test.js`、`sticker-capability.test.js`、`sticker-http.test.js` 等存在但本轮未逐条运行（静态确认 + 部分测试）。

### B10. 搜索路由

1. 普通聊天：`bot._decide` `bot.js:1291-1341`：`useAgent=eligible(this)` `:1299`；`mustSearch = useAgent && agentTools.webSearch===true && websearch.enabled!==false && !nativeSearch && temporal.requiredSearch(text)` `:1300-1302`；`shouldSearch = !useAgent || mustSearch` `:1303`。
2. 无 `chat.search@1` 提供者时：`searchForChat(searchInput)` `bot.js:1316`（**未传 force/signal**）；有插件提供者时 `capabilities.invoke('chat.search@1',...)` `:1315`（带 `{key,signal}`），失败后回退内置 `searchForChat` `:1329`。
3. `bot.searchForChat` `bot.js:1892-1907` → `searchService.search({text,selectedRoute:route,signal,history,llm,config:config.websearch,dataDir,now,timeZone,trace})`（注意未传 `force`）。
4. `services/search.js:48-262` `search`：`resolveSearchConfig` `:51`；日期/窗口计算 `:55-66`；`deadline` `:68`；`run()` `:128-242`：无 `selectedRoute`/`force` 时 `routeSearch(llm,text,{...})` `:133-142`；`temporal.requiredSearch` 兜底强制 `:144-146`；`route.failed`→skip `:147`；need=false→skip `:148`；`kind=time` 本地时钟 `:164-174`；`place` `:175-187`；native 模式 skip `:188,213`；`weather/hotlist` `:192-211`；域名改写/日期 `:214-215`；API 搜索 `:218-236`；本地 `providers.searchResult` `:237-238`；`lists.enrich` `:241`；P0 race `:245-256`（signal 监听/超时）。
5. 路由：`adapters/searchRouter.js:125-165` `route(llm,text,opts)` 用 `llm.complete({system:systemFor(now,timeZone,place), turns:[...history, said], maxTokens:240,...})` `:139-154`；`parseRoute` `:85-117`。
6. 宿主能力/工具：`features/core.js:107-140` `search.query@1`（自动 clamp timeout、合并 deadline）→ `search({..., force:true, ...})` `:116-121`；Agent `web_search` 工具 `chatAgentTools.js:32-39` → `invokeHost('search.query@1')`；`context_lookup` 工具 `:40-54` → `bot.searchForChat({message},{route,signal})` 强制专用 kind。
7. 结论：搜索/路由**已接入**且生产存在双入口（聊天内置 + 统一 host）；Agent 默认模式有意跳过独立路由（`searchRouter.js:10`、`bot.js:1297-1298`），只在退出 Agent/插件接管或 `mustSearch` 时用 `search.js` 内部路由；强制路径缺口见 M-04/M-04b。

**覆盖**：`search-service.test.js` 33、`search-router.test.js` 13、`search-bot.test.js` 11 pass；`search-network.test.js`、`search-apis.test.js`、`search-quality.test.js` 等存在（本轮未运行联网类测试）。

### B11. 用量预算与计费

1. 预算组装：`decisionPrompt.js:101-143`：`buildBudgetFor` `:104-109` → `memoryBudget.buildBudget(system,{dialogueBudget,relations,turns})`；`assertWithinHardLimit` `:111`（超 64k 先丢记忆重算 `:114-143`）；`calibrationEngine().apply` 估算 scale `:145`；写 `bot.lastBudget` `:149-156`。
2. 生成本轮水位：`bot._handleReply` `bot.js:2044-2046` `const usageMark = Number(this.llm?.usageSeq)||0`；Agent 流式 `bot.js:1656-1660` 同样；每次模型调用 `llm._recordUsage(json,purpose,requestId)` 追加全局 `usageEvents`（`llm/client.js:446-479`）。
3. 轮末结算：`bot.js:2133` `this.recordUsage(decision, this.usageSince(usageMark))`（流式 `bot.js:1660,1681`）→ `pipeline/usage.js:114-125` `usageSince(mark,purpose='chat')` 按 `seq>mark && purpose==='chat'` 累加 `calls/promptTokens/cacheHit/cacheMiss/completionTokens`；`recordUsage` `:5-74`：`compareUsage` `:30`、`calibration.observe`（仅 `calls===1` 时 `:29-35`）、`pricingFor(provider,model,new Date(at))` `:42`、`costOf` `:45`、写 `this.lastUsage` `:51-65`、日志 `describeUsage` `:72,77-87`。
4. 价格口径：`services/budget.js:24-33` `PRICING`/`PRICED_MODELS=['deepseek-flash','deepseek-v4.1-flash']`；`isPeakHour` `:44-53`（默认北京时间）；`pricingFor` `:65-70`（默认 `timeZone='Asia/Shanghai'`；注释 `:38-42` 说计费时区不跟 env.timezone）；`costOf` `:112-118`；`estimate` `:126-215`（`/api/budget/estimate` 路由 `routes/budget.js:8-18` 传 `env.timezone`，见 M-06）。
5. 预算页：`routes/budget.js:8-18` `estimate(runtime.config,{outputTokens,dialogueBudget,provider:runtime.llm.provider,model:runtime.llm.model,timeZone:config.env.timezone})`；`systemVariants` 用 `persona.buildPromptParts` 估 system tokens（`:79-103`）。
6. 结论：预算/用量/计费**已接入主流程**；但 T02 新增的 `requestId` 用量身份在 `usageSince` 未被使用（M-05），且 budget 路由时区口径漂移（M-06）。

**覆盖**：`budget-estimate.test.js` 9、`memory-budget.test.js` 8、`memory-budget-plan.test.js` 20、`usage-display.test.js`、`refactor-t02-request-usage.test.js` pass；无 Bot 级并发用量归属测试。

---

## C. 接口变更残留 / 契约漂移清单

| 编号 | 类别 | 证据（file:line + 短引用） | 说明/影响 | 置信度 |
|---|---|---|---|---|
| C1 | 新字段无消费点 / 未迁移调用方 | `src/llm/client.js:475` `if (requestId !== undefined) event.requestId = requestId`；`src/llm/client.js:282-284` `createRequestContext()`；全 `src/` 仅 client 内出现 `requestId`；`src/pipeline/usage.js:114-125` `usageSince(mark,purpose='chat')` 只按 `seq`/`purpose` 过滤 | T02（commit 4dd15f2e）给用量事件加了请求身份，但 Bot 用量结算未迁移；`bot.js` 普通 `complete/stream` 也未创建并传 `requestContext`。并发会话成本/校准会混用（M-05） | 高 |
| C2 | 生产者缺失（持久任务） | `src/services/unifiedCapabilityDispatcher.js:429` `async submitDurable(name,input,{key}={})`；`src/app.js:299-309` 只 `attachDurableStore` + `replayDurable`；全 `src/` grep `submitDurable(` 仅定义处；仅 `tests/durable-replay.test.js:67+` 直接调用 | 生产 `data/host-tasks.jsonl` 无人写入；启动重放空跑；`runtime.durableStore` 仅赋值未被读取（M-02） | 高 |
| C3 | 接口无入口 / 默认开启却空转 | `src/memory/store.js:540` `promoteFact(...)`；`src/memory/index.js:205-218` 仅转发；全仓（src/scripts/tools/launcher/tests 外）无调用；`src/pipeline/bot.js:950-952` `sharedPool: features.isOn(this.config,'memoryV2')`；`infra/features.js:89-95` `memoryV2 default:true` | 共享池注入已默认开启，但晋升/撤销无产品入口，永远为空（M-03） | 高 |
| C4 | 未完成门面 / 文档与实现漂移 | `src/memory/index.js:189-199` `consolidate()/forget() { return {skipped:true, reason:'not_implemented'} }`；`:181-186` `ingest` 无调用；`src/pipeline/bot.js:53-55,108-110,1071` 直接 require memory 子模块并调 `store.appendMessage`，而 `memory/index.js:8` 注释称“pipeline 只 import 这一个文件” | 导出的是占位 API；调用方绕过门面；易误以为晋升/整理链路已可用（M-07） | 高 |
| C5 | 孤立模块（仅测试引用） | `src/services/pluginSdk.js` 仅 `tests/plugin-sdk-catalog.test.js:15` require；`src/services/stickerLibraryLocal.js` 仅 `tests/sticker-library-local.test.js:8` require；启动器本地脚本 `launcher_flutter/scripts/local-stickers.cjs:6-29` 直接用 `stickers`/`stickerMeanings` | 生产无入口；可能是外部作者 CLI/旧启动器遗留，待确认（M-09）。`src/services/launcherSnapshot.js`、`src/adapters/linkPageWorker.js`、`unifiedPluginWorker.js`、`unifiedWasmWorker.js` 经子进程/Flutter 脚本被引用，**不是**孤立 | 中（外部工具是否加载待确认） |
| C6 | 循环依赖（lazy） | `src/infra/configPatch.js:256` `const personaStore = require('../persona/store')`；`src/persona/store.js:104`（save 内 `require('../infra/configPatch')`）、`:159`（presets 内的间接依赖）、`:210`（clear 内 `require('../infra/configPatch')`） | 依赖图脚本检出 `configPatch.js <-> persona/store.js`；均为函数内按需 require，启动未崩，但模块加载顺序脆弱、增加测试替换难度（M-10） | 高（存在）；影响低 |
| C7 | 重复实现（校验两套） | 作者/市场侧 `src/services/pluginProtocol.js:365` `validateManifest(...)`（脚本 `scripts/verify-market-plugins.js:17` 使用）；运行时侧 `src/services/unifiedPluginRuntime.js:164-186` `acceptedProviders` + `:226-278` `read` 另行校验 manifest/grant/agentTools | 同一 manifest 两套规则；一方更新另一方漏改会出现“市场校验通过、宿主拒绝”或反向（M-11） | 中（静态）；有 `plugin-protocol-matrix/integration` 测试文件（本轮未全跑） |
| C8 | 重复实现（本机分发器） | `src/services/hostCall.js:16-29` `dispatcherFor` 与 `src/services/hostCapabilities.js:17-28` `localDispatcher` 各自在缺少 `runtime.capabilities` 时重建 dispatcher | 仅夹具/裁剪装配路径，生产均走 `runtime.capabilities`；行为一致但两份装配逻辑需同步维护 | 高（存在）；影响低 |
| C9 | 跨层直调（路由/装配层越过 host/capability 或门面） | `routes/care.js:103-105` 直接 `runtime.store.ensureSession/isDuplicate/appendMessage`；`routes/memory.js:38-63` 直接 `runtime.store.chatStore.chats`/`resetSession`；`routes/moments.js:35-53` 直接 `runtime.momentComments.command`/`runtime.momentAutoComment.preview`；`routes/reminders.js:48,78` 直接 `service.list()`/`service.cancel()`；`routes/stickers.js:41,68-135` 直调 service 读盘/删图；`app.js:200,214,225,227,261` 向 Bot 实例外挂属性 | 多数注释说明是“仅本机/响应形状兼容/磁盘只读”，属有意分层；但绕过 `invokeHost` 的准入统计/schema/统一授权，也让“能力是唯一入口”的约束不成立（M-12） | 高（存在）；是否整改看契约 |
| C10 | 死能力/预留接口 | `src/services/features/message.js:16-17` 注释 `message.submit@1` 保持 `enabled:false`；registry `message.submit@1` 无 handler（脚本比对：63 个 enabled call 全部有 handler）；`src/services/features/reminders.js:60-73` `reminders.enqueue@1` 已实现但不在 `levels.4.calls`，`src/`、路由、桥接均无调用 | `message.submit@1` 为有意预留；`reminders.enqueue@1` 是**无人调用的 host-only 能力**，且 handler 忽略 `plugin` 不入归属；未来若开放给插件需先补归属（M-13/待确认） | 高（静态） |
| C11 | 死字段/未用属性 | `src/app.js:300` `runtime.durableStore = durableStore`；全仓再无 `runtime.durableStore` 读取 | 与 C2 同源；建议二选一：补生产者并使用该属性，或删除字段 | 高 |
| C12 | 旧能力名/未版本化字符串 | 全 `src/` 检索 `'chat.xxx'/'moments.xxx'` 等不带 `@1` 的命中，均为配置路径（`configSchema.js`/`configPatch.js`）、调度任务名（`memory.snapshot`/`moments.comments`/`moments.autoRead`）或数据权限词（`chat.history`/`model.prompt`/`conversation-history`），**未发现残留的旧版能力调用名**；`bot.js:682,1443` 同时兼容新旧 dataAccess 词 | 无旧接口调用残留；dataAccess 新旧词兼容为有意保留 | 高（静态检索） |
| C13 | 命名/职责重复（授权包装） | `reminders.pluginTaskAllowed`（`reminderService.js:55-62`）、`stickers`（`stickerService.js:224,435`）、`moments`（`moments.js:261-269`）、`momentsPublisher`（`momentsPublisher.js:153-161`）各自包一层 `pluginAllowed` | 四个队列都依赖 `app.js:540-543` 注入；新增队列漏赋 `pluginAllowed` 会 fail-closed 或未校验；可抽公共 `guardedTask` 减少漂移（观察项） | 高（存在） |

---

## D. 高风险点（P0–P3）

> 说明：ID `M-xx` 为本报告编号；级别 P0=阻断/数据丢失/安全；P1=高影响回归或核心承诺失效；P2=功能缺口/明显错误；P3=可维护性/诊断/低影响。**P0：本轮无确认项。**

### M-01（P1，置信度：高，静态+测试失败）正常停机的 `app.stop@1` 插件回调永远投递失败（`capability_shutdown`）

- **文件:行号**：`src/app.js:476-488`（`stopPluginLifecycles` → `capabilities.invoke('app.stop@1', ...)` `:483`）、`src/app.js:525-536`（`plugins.stop` 包装器先 `await stopPluginLifecycles()` `:528`）、`src/services/unifiedCapabilityDispatcher.js:115-116`（`invoke` 首行 `if (this.closed) throw failure('capability_shutdown')`）、`server.js:112-118`（`earlyDrains` 含 `capabilities`，teardown 开始即 `resource.dispose()`）、`server.js:137-144`（剩余资源逆序，但 `capabilities` 已被排除在 remaining 之外）。
- **证据（短引用）**：`app.js:483` `Promise.resolve(runtime.capabilities.invoke('app.stop@1', lifecyclePayload(current), ...))`；`unifiedCapabilityDispatcher.js:116` `if (this.closed) throw failure('capability_shutdown');`；`server.js:112` `const earlyDrains = resourceDisposers.filter(resource => resource.name === 'capabilities' || resource.name === 'scheduler');`。运行 `node tests/plugin-lifecycle.test.js` 结果：6 条中 5 pass / 1 fail；失败用例 `正常停机：await 一次 app.stop，重复 stop 不再通知`（`tests/plugin-lifecycle.test.js:153-166`）在 `:160` 断言 `actual 0 expected 1`，日志出现 `WARN src/app.js:484 [app.stop@1] 插件观察失败（不影响停机）：type=Error code=capability_shutdown msg=capability_shutdown`。
- **影响**：正常 `server.close()` / 进程退出时，所有已启动的插件都收不到 `app.stop@1`，插件无法释放自身资源、冲盘或清理子进程内状态；`stopPluginLifecycles` 还把 `flowStarts` 清空后静默记 warn，问题不会阻断关闭，故不易被发现。`tests/refactor-t18-service-lifecycle.test.js`、`d-package-teardown.test.js`、`d-package-startup-rollback.test.js` 均未覆盖此回调投递（本轮三者在 `capabilities` 先关闭时仍 pass）。
- **修复建议**：调整 teardown 顺序或实现方式，任选其一：① 在 `capabilities.close()` 之前先执行插件生命周期 stop（如把 `pluginLifecycle.stop`/`plugins.stop` 中的通知部分提前到 earlyDrain 之前，或单独注册一个 `pluginLifecycleStop` 早期资源）；② 给 `capabilities` 增加“只关 host 准入/新 provider 调用但允许已登记生命周期通知”或专门的 `notifyLifecycle` 通道（需明确仍受授权约束）；③ `stopPluginLifecycles` 不经已关闭的通用 `invoke`，复用 providers/plugins.invoke 直调已校验 provider（注意避免绕过安全闸）。修完确保 `app.stop@1` 只发一次、await 完成，并保持撤权/停用后旧快照不执行（现有测试）。
- **验证方法**：`node tests/plugin-lifecycle.test.js` 全部 6 pass；追加一个断言“关闭期间 host `invokeHost` 仍拒绝新调用、`app.stop@1` 恰好一次”的回归；`d-package-teardown.test.js` 保留。

### M-02（P2，置信度：高，静态；相关单测 pass）插件持久任务没有生产者，`submitDurable()` 在生产不可达

- **文件:行号**：`src/services/unifiedCapabilityDispatcher.js:429-446`（`submitDurable` 定义）、`:452-477`（`replayDurable`）；`src/app.js:293-309`（仅创建、`attachDurableStore`、`setImmediate(replayDurable)`）；`src/services/durableStore.js:60` `createDurableStore`；全 `src/` 无 `submitDurable(` 调用；`src/app.js:300` `runtime.durableStore` 无读取者。
- **证据（短引用）**：`unifiedCapabilityDispatcher.js:429` `async submitDurable(name, input, { key } = {}) {`；`app.js:302` `Promise.resolve(runtime.capabilities.replayDurable())`；grep `submitDurable` 仅 `unifiedCapabilityDispatcher.js`、`tests/durable-replay.test.js`、`docs/统一调度规范.md`、`docs/CHANGELOG.md`。`tests/durable-replay.test.js`、`tests/durable-store.test.js` 本轮直接调用均 pass，说明实现本身可用，缺的是生产调用方。
- **影响**：`data/host-tasks.jsonl` 在生产永远为空（除非外部工具手写），`replayDurable()` 每次启动空跑，日志无“重放”记录；文档/CHANGELOG 宣称的“持久任务”能力实际只能由测试触发；`runtime.durableStore` 成为死字段。不是数据丢失（因无任务入队），但功能承诺失效。
- **修复建议**：明确哪类任务是“持久任务”的合法生产者并接线（例如需要跨重启的提醒/消息/朋友圈任务由 host capability handler 或插件 runtime 在入队前调 `runtime.capabilities.submitDurable()`；注意插件调用需带授权快照）；若设计上只作为内部可选 API，应在文档标注“尚无调用方/预留”，或删除 `runtime.durableStore` 字段并在启动仅当存在文件时再装配，避免误以为已启用。
- **验证方法**：新增集成测试从真实入口（如 `reminders.create@1` 或消息发送）触发 `submitDurable` → 重启 `startServer` → 断言 `replayDurable` 统计/文件清理；若无生产者，补文档/删除死字段的回归。

### M-03（P2，置信度：高，静态；相关单测 pass）共享记忆池晋升无产品入口，默认开启的 `sharedPool` 注入恒为空

- **文件:行号**：`src/pipeline/bot.js:949-953`（`recallArchive: features.isOn(this.config,'memoryV2'), sharedPool: features.isOn(this.config,'memoryV2')`）；`src/infra/features.js:89-95`（`memoryV2` 默认 `true`）；`src/memory/index.js:140-154`（`store.sharedFor` → `renderShared`）；`src/memory/store.js:521-553`（`sharedFor` / `promoteFact` / `revokeShared`）；`src/memory/sharedStore.js:60-99`（`promote`）；全仓生产（src/scripts/tools/launcher）无 `promoteFact(`/`revokeShared(` 调用；测试仅 `tests/memory-v2-shared.test.js:107+` 直接调 `store.promoteFact`。
- **证据（短引用）**：`store.js:540` `promoteFact(key, uid, target = {}, ...)`；`memory/index.js:205` `function promoteFact(store, key, uid, target, opts)`；`bot.js:952` `sharedPool: features.isOn(this.config, 'memoryV2')`；`features.js:93` `default: true`。本轮 `memory-v2-shared.test.js` 11 pass（仅 Store 层）。
- **影响**：默认配置下模型每轮都尝试注入 `【可以公开的信息】` 区块，但共享池文件从未被创建，永远无内容；`scope.canPromote`、脱敏、幂等合并、撤销公开等策略代码在生产是死路径。若用户/部署者期望通过 API 晋升事实，无路由/无能力/无启动器入口。
- **修复建议**：补产品入口（如本机 `/api/memory/shared/promote|revoke` 路由或 `memory.promote@1` host 能力，或启动器记忆管理 UI），并在 `bot.js` 调用前确认 `sharedFor` 有数据；若暂不发布该功能，`memoryV2` 只保留三层记忆与原文检索，`sharedPool` 默认关闭/移除注入直至入口就绪；补一条“晋升后下一轮上下文出现公开事实”的端到端测试。
- **验证方法**：新增集成测试 `Bot.decide` 前向 `store.promoteFact`（或新入口）写入一条 → 断言 `decision.turns` 含 `【可以公开的信息】`；批量 grep 生产入口；回归 `memory-v2-shared.test.js`、`memory-v2-recall.test.js`。

### M-04（P2，置信度：高，静态；测试盲区）Agent 模式的“时效统计强制预搜索”丢失 `force`，会先多跑一次路由 LLM 调用

- **文件:行号**：`src/pipeline/bot.js:1299-1316`（`useAgent`、`mustSearch`、`shouldSearch`、`searchForChat(searchInput)`）、`:1327-1329`（插件搜索失败后的内置回退同样是 `searchForChat(searchInput)`）；`:1892-1907`（`searchForChat(input,{route,signal}={})` 把 `selectedRoute:route` 传给 `searchService.search`，**没有 `force` 参数**）；`src/services/search.js:128-148`（无 `selectedRoute && !force` 时才 `routeSearch(llm,text,...)`；`force=true` 可直接构造 `{need:true,query:text}`）；`:144-146`（`temporal.requiredSearch` 兜底）。
- **证据（短引用）**：`bot.js:1300-1302` `const mustSearch = useAgent && ... && !nativeSearch && require('../core/search/temporal').requiredSearch(clean.text);`；`bot.js:1316` `: await this.searchForChat(searchInput);`；`services/search.js:129-131` `let route = selectedRoute || (force ? { failed:false, need:true, ...} : {failed:true, need:false});`。
- **影响**：对非原生联网模型（如 deepseek-v4-pro 原生 Agent 或文本工具协议第三方模型）在 Agent 模式问“去年/今年/最新销量排名”等时效统计问题时，`mustSearch=true` 使 `_decide` 走内置搜索；但 `force` 丢失，`search.js` 会先额外调用一次 LLM 路由器（最多 2s、计一次模型用量），随后因 `temporal.requiredSearch` 才被纠回强制检索。增加首字延迟与成本；若路由器先耗尽 2s 预算且搜索总 deadline 8s 也被压缩，可能影响后续证据质量。测试 `tests/search-bot.test.js:206-217` mock 了 `searchService.search`（只断言调用次数 1），没有覆盖真实 `search` 的路由分支，故未暴露。
- **修复建议**：`searchForChat(input, { route, signal, force } = {})` 透传 `force` 到 `searchService.search({... force})`；`_decide` 在 `mustSearch` 或强制场景传 `force:true`（或直接构造 `route:{need:true,kind:'web',query:...}`）；回退调用同样传。补集成测试：不 mock `searchService.search`，仅注入 fake `llm.complete` 验证 Agent 时效问题**不调用**路由而直接搜索。
- **验证方法**：新测试断言 `routeSearch`/llm router 调用次数 0 且 `web` 搜索被调用；回归 `search-bot.test.js`、`search-service.test.js`。

### M-04b（P2，置信度：高，静态）内置搜索调用未传 `signal`，取消/断线不能中止内置搜索与路由请求

- **文件:行号**：`src/pipeline/bot.js:1316` `await this.searchForChat(searchInput)`、`:1329` `await this.searchForChat(searchInput)`（均无第二参）；`:1892-1901` `searchForChat(input,{route,signal}={})` 已支持并把 `signal` 传给 `searchService.search({..., signal})`；`src/services/search.js:245-250`（signal abort 监听 + reject `aborted`）、`:136-142`（路由调用用 `options().signal`）；`bot.js:1317-1336` catch 对 `turn.signal?.aborted || err?.code==='capability_aborted'` 才向上抛。
- **证据（短引用）**：`bot.js:1316` `: await this.searchForChat(searchInput);` vs `bot.js:1315` 插件分支 `invoke('chat.search@1', searchInput, { key, signal: turn.signal })`；`search.js:248-249` `abort = () => { controller.abort(); reject(searchError('aborted')); }; signal?.addEventListener('abort', abort, { once: true });`。
- **影响**：`bot.decide` 在搜索阶段 await 期间，即使外层 `turn.signal` 已 abort（桥接取消/流断线），内置 `searchService.search` 的控制器收不到 abort，会继续等待路线 LLM、API/本地搜索直到自身超时（默认 8s，可能更长）；流式/网关层取消收尾被延迟。同理插件搜索失败后的回退 `searchForChat` 也无 signal。`tests/search-bot.test.js:185-203` 只覆盖插件 provider 的 abort；`search-service.test.js:144-153` 只直接测 service 的 signal。
- **修复建议**：两处改为 `this.searchForChat(searchInput, { signal: turn.signal })`（并与 M-04 的 `force` 一起透传）；在 `catch` 已有 abort 判断下，修正后取消会按 `cancelled` 收尾。补一条内置搜索（无 chat.search provider）遇 abort 立即返回 `{action:'ignore',reason:'cancelled'}` 且搜索服务收到已 abort signal 的测试。
- **验证方法**：新增 `search-bot.test.js` 用例 mock `searchService.search` 监听 `args.signal`，调用 `bot.handle(msg,{signal})` 后 abort，断言 signal.aborted、无后续生成；回归流式 `streaming-chat`。

### M-05（P2，置信度：高，静态；仅 client 级测试）用量身份 `requestId` 未接入 `usageSince`，并发会话的成本/校准串账

- **文件:行号**：`src/llm/client.js:282-284`（`createRequestContext` 每次逻辑调用一个 id）、`:474-475`（`event = {seq,purpose,...}; if (requestId!==undefined) event.requestId=requestId`）；`src/pipeline/usage.js:114-125`（`usageSince(mark, purpose='chat')` 仅按 `seq>mark && (!purpose || usage.purpose===purpose)` 过滤，完全不用 `requestId`）；`src/pipeline/bot.js:2044-2046,2133`（`_handleReply` 只记 `usageMark=llm.usageSeq`，`recordUsage(decision, usageSince(usageMark))`）；`:1656-1660,1681`（流式/Agent 同）；`bot.js:1604`（普通 `llm.complete` 未传 `requestContext`）；`agentLoop.js:173,180`（仅 Agent 路径创建并传 `usageContext`）；`usage.js:25-29` 注释已承认“另一个会话也调了模型，acc.calls>1”。
- **证据（短引用）**：`usage.js:114` `usageSince(mark, purpose = 'chat') {`；`:121` `if (purpose && usage.purpose && usage.purpose !== purpose) continue;`（没有 requestId 条件）；全 `src/` 仅 `llm/client.js` 出现 `requestId`（`:160,446,475,780,834,859,908,1113,1152`），无读取 `event.requestId` 的消费者；`tests/refactor-t02-request-usage.test.js:74-98` 只断言 client 层事件按 `requestId` 区分。
- **影响**：两个会话并发聊天（`Bot.queueSession` 仅同会话串行，不同会话并发）时，A 轮的 `usageSince(mark)` 会累加 B 轮的 chat 调用，`lastUsage.promptTokens/cost` 虚增；`acc.calls>1` 使 `comparable=false`、`calibration.observe` 被跳过（`:29-35`），并发多时校准学不到样本；`usageEvents` 仅 64 条环形裁剪（`client.js:477-478`），长 Agent/高并发下可能丢失本轮早期事件导致少计。实际计费由服务商账单决定不受影响，但内核日志/状态/成本估算失真。
- **修复建议**：每次 `Bot` 回合（`_handleReply`/`generate`/`decide` 的生成入口）创建一个 `requestContext = llm.createRequestContext?.()`，传给本轮所有 `complete/stream/completeAgent`（含 `chatAgentClient` 与 `runAgentLoop` 共用同一个，重试复用），`usageSince(mark, purpose, requestId)` 同时按 `usage.requestId===requestId` 过滤（旧事件无 requestId 时保留原 seq/purpose 逻辑兼容测试/后台调用）；`createChatAgentClient` 确保使用传入的 requestContext 而不是每次新建。
- **验证方法**：新增 Bot 级并发测试：两个不同 `chatId` 用延迟 fake LLM 交错回复，断言各自 `lastUsage.promptTokens` 只含自己的 1 次调用、`calibration.observe` 被调用；回归 `refactor-t02-request-usage.test.js`、`usage-display.test.js`。

### M-06（P2，置信度：高，静态）`/api/budget/estimate` 把显示时区当计费时区，与预算模块注释及 `usage.js` 计费口径不一致

- **文件:行号**：`src/http/routes/budget.js:8-18`（`:17` `timeZone: runtime.config?.env?.timezone || 'Asia/Shanghai'` 传给 `estimate`）；`src/services/budget.js:38-42` 注释“注意：这是账单口径，不跟 env.timezone 走；用户把显示时区改成纽约，DeepSeek 的峰谷也不会跟着变。”；`:65-70` `pricingFor(provider, model, now = new Date(), timeZone = 'Asia/Shanghai')`；`:164-169` `estimate` 用传入 `timeZone` 计算 `pricing`/`cost.idle/peak`；`src/pipeline/usage.js:42` `budgetPricing.pricingFor(provider, model, new Date(at))`（未传时区 → 默认北京时间）并写 `cost.band/model/cny` 到 `lastUsage`。
- **证据（短引用）**：`routes/budget.js:17` `timeZone: runtime.config?.env?.timezone || 'Asia/Shanghai',`；`services/budget.js:41-42` `不跟 env.timezone 走；用户把显示时区改成纽约，DeepSeek 的峰谷也不会跟着变`；`pipeline/usage.js:42` `const pricing = budgetPricing.pricingFor(provider, model, new Date(at));`。`tests/usage-display.test.js:78-79` 明确验证 `pricingFor(...,'America/New_York')` 可以切换 band（函数支持），但没有路由/usage 一致性测试。
- **影响**：用户把 `env.timezone` 设为非 `Asia/Shanghai`（如纽约）时，预算页返回的 `cost.idle/peak`（同一时刻的峰谷价）与实际日志 `lastUsage.cost.band/cny` 使用不同时段，例如北京时间周二 10:00（高峰）在纽约是周一 21:00（谷时）：预算页“谷时”金额按纽约谷价算，而实际用量按北京高峰价；两个面向用户的费用数字不一致，易误导“省了多少钱”的判断。`PRICING` 本身未错，错在一处调用覆盖了默认。
- **修复建议**：预算路由不要传 `env.timezone`（使用 `pricingFor` 默认或显式 `'Asia/Shanghai'`），并更新 `services/budget.js:38-42` 后的调用约定；或者产品确认计费应跟随用户时区，则同时修改 `usage.js:42` 与注释/测试，保持单一计费时区口径。补回归测试：固定 `now`（mock 系统时间）且 `config.env.timezone='America/New_York'`，断言 `/api/budget/estimate` 的 `cost.idle/cached` 与 `recordUsage` 产生的 `lastUsage.cost` 同 band、同金额。
- **验证方法**：路由级测试注入 `env.timezone`/`now` 比较两处 `cost`；`usage-display.test.js`、`budget-estimate.test.js` 回归。

### M-07（P3，置信度：高，静态；测试覆盖仅断言占位）`memory/index.js` 的 `consolidate/forget` 为永远 skipped 的占位导出，且 pipeline 实际绕过该门面

- **文件:行号**：`src/memory/index.js:181-199`（`ingest` 定义但全 `src/` 无调用；`consolidate()/forget()` 固定返回 `{skipped:true, reason:'not_implemented'}`）、`:228-247`（导出 `ingest/consolidate/forget`）；`src/pipeline/bot.js:52-55,108-110,1071`（直接 require `memory/budget`/`memory/calibration`/`memory/knowledge`/`memory` 并调 `store.appendMessage`）；`decisionPrompt.js:1-5,9-20`（直接取 store/mem）；`src/services/features/memory.js:81-91`（直接 `runtime.store.manualRemember/appendMessage`）。测试 `tests/memory-v2-recall.test.js:67-68` 只断言 `memory.consolidate().skipped===true`。
- **证据（短引用）**：`memory/index.js:192-193` `function consolidate() { return { skipped: true, reason: 'not_implemented' }; }`；`:8` 注释 `pipeline 只 import 这一个文件，不再碰人物卡、事件、摘要这些结构`。
- **影响**：误导后续调用者/插件开发者以为有统一记忆门面；若新代码调用 `consolidate/forget` 会静默无操作；结构说明与实际依赖不符（维护/审计成本）。当前主流程无直接功能故障（episode 关闭由 `store.startupRecovery`/`appendMessage→rotateIfNeeded` 走 `store`/`episode`，不经过该门面）。
- **修复建议**：要么实现 `consolidate/forget` 并迁移 pipeline 的直接 `store` 调用到 `memory.ingest/recall` 等门面（`ingest` 已存在，替换 `bot.js:1071` 等即可）；要么删除/标注 `@deprecated` 这两个占位导出，修正 `index.js:8` 注释为实际依赖说明，避免死 API。
- **验证方法**：grep 确认 `memory.consolidate/forget` 无生产调用；若实现，补“consolidate 后中期摘要/长期记录可读、forget 后检索不再命中”的测试；至少补一个静态/文档检查。

### M-08（P3，置信度：中，静态+手工复现）Agent 工具执行失败被折叠为 `{"error":"tool_failed"}` 且日志不带错误码，故障难以诊断

- **文件:行号**：`src/pipeline/agentLoop.js:103-104`（`TOOL_FAILED`/`RESULT_TOO_LARGE` 常量）、`:216-231`（`try { result=await runStep(...); content=encodeResult(result); status='returned'; } catch { checkActive(); content=TOOL_FAILED; status='failed'; }`）、`:230`（`logger?.debug?.('[agent] stage=result tool='+name+' status='+status)`，无 `err.code`）；对比 `chat-agent-tools.test.js:36-55` 只断言 `status=failed` 与不回显私密内容。
- **证据（短引用）**：`agentLoop.js:224-228` `catch { checkActive(); content = TOOL_FAILED; status = 'failed'; }`；本次手工复现插件 worker 工具失败：`tool.execute({metric:true})` 抛出 `Error: spawn EPERM`（`code` 未打印），Agent 侧只得到 `{"error":"tool_failed"}`。虽然隐私约束（不记录参数/正文/结果/异常内容）合理，但**错误类别**（如 `invalid_agent_tool_input`/`grant_revoked`/`plugin_error`/`plugin_process_exit`/`EPERM`）被完全丢弃，连 debug 日志也没有，运维无法区分“工具参数错”“插件未授权”“worker 崩溃/环境权限”。
- **影响**：诊断成本高（本次只能写临时脚本直接调 runtime 才看到 `spawn EPERM`）；真实环境中 `grant_revoked` 与模型参数错误都显示 `tool_failed`，容易误判为模型/工具实现问题。安全上不泄露内容，但可用性受损。
- **修复建议**：在 catch 中记录脱敏后的错误类别到 debug 日志（仅 `err?.code || err?.name` 枚举化，例如只允许 `/^[a-z_]{1,40}$/` 的 code，不含 message/stack/内容），并在 `[agent] stage=result` 行追加 `code=...`；如需让模型自行纠正，可把已知安全类别的 `{error:'invalid_arguments'}` 返回给模型而不是通用 `tool_failed`，但保持不暴露内部信息。
- **验证方法**：补 `agent-loop.test.js` 用例：工具 `execute` 抛 `{code:'plugin_error'}` 时日志含 `code=plugin_error` 且仍不含异常 message/参数；确认 `result` 内容仍为 `{"error":"tool_failed"}`（若改返回码同步更新 `chat-agent-tools.test.js`）。

### M-09（P3，置信度：中，静态；待确认外部工具）`pluginSdk.js` 与 `stickerLibraryLocal.js` 在当前仓库无生产调用方（仅测试引用）

- **文件:行号**：`src/services/pluginSdk.js`（整文件；`module.exports` 见 `:63` 附近）；`tests/plugin-sdk-catalog.test.js:15`（唯一 require）；`src/services/stickerLibraryLocal.js`（整文件；`if (require.main === module)` CLI 入口与 `module.exports={run}`）；`tests/sticker-library-local.test.js:8`（唯一 require）；`launcher_flutter/scripts/local-stickers.cjs:6-29` 直接用 `src/adapters/stickers` 与 `stickerMeanings`，不调用 `stickerLibraryLocal.js`。依赖图脚本（只计 `src/` 静态 require）标为 `NO_SRC_IMPORTER`。
- **证据（短引用）**：`pluginSdk.js:9-11` 注释称“作者 CLI / 启动器 / 文档都能直接读”；`stickerLibraryLocal.js` 注释/CHANGELOG `docs/CHANGELOG.md:2249` 曾称启动器用它读库存。当前启动器脚本已换实现。
- **影响**：死代码维护负担；若外部工具仍在调用（例如发布在仓库外的作者 CLI/旧版启动器），删除会破坏兼容（待确认）。
- **修复建议**：先确认仓库外消费者（launcher_runtime、发布脚本、plugin-author CLI）；若无，删除两文件并迁移/删除对应测试；若保留，在文件头/文档标明“仅兼容/工具侧入口”，并把启动器调用路径接回或注明已废弃。
- **验证方法**：全仓 grep（除 tests）确认无引用；在发布包/启动器产物中搜文件名；跑 `plugin-sdk-catalog.test.js`、`sticker-library-local.test.js` 确认测试去留。

### M-10（P3，置信度：高，静态）`configPatch.js ↔ persona/store.js` 循环依赖（按需 require）

- **文件:行号**：`src/infra/configPatch.js:256`（`reloadRuntimeConfig` 内 `require('../persona/store')`）；`src/persona/store.js:104,210`（save/clear 内 `require('../infra/configPatch')`）、`:159`（presets 回写路径间接 require）；脚本结果：`CYCLE: src/infra/configPatch.js -> src/persona/store.js -> src/infra/configPatch.js`。
- **证据（短引用）**：均为函数体内 `require`，模块加载期未发现未定义错误，`persona.test.js` 等 pass。
- **影响**：当前无运行故障；但热更新/人设保存互相调用，容易在重构时变成初始化顺序错误或测试难以 mock（`configPatch` 顶层 require 时间接 require `personaStore` 的时机是 `reloadRuntimeConfig` 首次调用）。
- **修复建议**：把 `reloadRuntimeConfig` 中对 persona 的合并逻辑抽到独立模块（如 `persona/apply-to-config.js`），`persona/store` 与 `configPatch` 均依赖它，打破环；或在 app 启动时显式注入 `personaStore` 端口。
- **验证方法**：依赖图脚本无该环；`persona-*.test.js`、`configPatch`/settings 相关测试回归。

### M-11（P3，置信度：中，静态）manifest 校验两套实现，存在漂移风险

- **文件:行号**：`src/services/pluginProtocol.js:365-376` `validateManifest/validateThemeManifest`（市场/脚本侧，`scripts/verify-market-plugins.js:17` 使用）；`src/services/unifiedPluginRuntime.js:164-186` `acceptedProviders(manifest)`、`:226-278` `read(...)`（运行时另写 manifest/grant/agentTools 校验）；`tests/plugin-protocol-matrix.test.js`、`plugin-protocol-integration.test.js` 存在（本轮未运行）。
- **证据（短引用）**：`pluginProtocol.js:365` `function validateManifest(raw, { appVersion, appEpoch = 1, entryBytes } = {}) {`；`unifiedPluginRuntime.js:241` `const declared = acceptedProviders(manifest);`。
- **影响**：安装前（市场/脚本）与宿主加载时的接受集合可能不一致：合法插件被市场误拒/放行后运行时拒绝（启动日志只显 grant 无效，难定位）；agentTools/schema 规则改一处漏另一处。
- **修复建议**：将 manifest 结构校验与授权检查的公共规则下沉到 `pluginProtocol`（或共享 schema 模块），`acceptedProviders/read` 只保留 grant/文件哈希/权限运行期判断；加契约矩阵测试覆盖两边对同一 manifest 的 accept/reject 一致。
- **验证方法**：在 `plugin-protocol-matrix.test.js` 增加“validateManifest 与 UnifiedPluginRuntime.read 对全部 bad variants 结论一致”断言；运行 `node scripts/verify-market-plugins.js`（只读校验）。

### M-12（P3，置信度：高，静态；多为有意设计）路由层存在多处跨层直调，绕过统一 host 能力入口

- **文件:行号**：`src/http/routes/care.js:103-105`（直接 `runtime.store.ensureSession/isDuplicate/appendMessage`）；`src/http/routes/memory.js:38-63`（直接 `runtime.store.chatStore.chats` / `resetSession`）；`src/http/routes/moments.js:35-53`（直接 `runtime.momentComments.snapshot/command`、`runtime.momentAutoComment.settings/status/preview`）；`src/http/routes/reminders.js:48,78`（直接 `service.list()`/`service.cancel()`）；`src/http/routes/stickers.js:41,68-135`（直接 `stickerService.statusAsync/importPresets` 及 `stickers` 磁盘操作）；`src/app.js:200,214,225,227,261`（向 Bot 外挂属性）。
- **证据（短引用）**：`routes/reminders.js:46-48` 注释“列表投影是启动器专用的…所以这里仍读服务层投影”；`routes/moments.js:31` “评论队列含第三方数据，仅在本机管理端提供”；`routes/care.js:103-105` 无能力封装直接写 store。
- **影响**：这些调用不计入 `capabilities.hostStats()`、不走 host 准入/队列/关闭闸门（teardown 早关 capabilities 后仍可能直写 store/文件）；`care.js` 直写 store 绕过 `memory.ingest`/Bot 抽取路径，后续若给 store 加统一审计/锁需逐处补。多数是有意的仅本机/响应形状兼容，**不是立即故障**。
- **修复建议**：为纯本机管理操作建立明确豁免清单或独立 `admin` 能力（不暴露给插件）并统一走 dispatcher；`care` 的 assistant 消息落库可改走一个 host 内部方法（如 `memory.recordAssistant`）而非路由直写；在 `app.js` 把 Bot 外挂依赖收进构造函数参数对象或 `bot.attach(...)` 显式方法并校验，减少隐式属性缺失。
- **验证方法**：静态 grep 路由层 `runtime.store.`/`runtime.stickerService.` 清单化；若统一入口，补 hostStats 计数与 teardown 后拒绝写测试。

### M-13（P3，置信度：中，契约待确认）插件任务管理类能力的归属隔离不对称

- **文件:行号**：`src/services/features/message.js:32-51`（`message.status@1` 严格按 pluginId/hash/epoch/authRevision 归属过滤）；对比 `src/services/features/reminders.js:14-15,32-38`（`reminders.list@1` 返回所有提醒不按 plugin 过滤；`reminders.cancel@1` 只按 id 取消，不校验 `plugin` 归属）；`src/services/features/moments.js:83-86`（`moments.result@1` 对任意 id 返回结果，不要求 plugin 归属/授权）；`src/services/features/reminders.js:60-73`（`reminders.enqueue@1` 忽略 `plugin`，不写归属）。
- **证据（短引用）**：`features/reminders.js:32-35` `'reminders.cancel@1': input => { const id=text(input.id,80); ... const result = runtime.reminders.cancel(id);`（函数签名无 `plugin`）；`features/moments.js:83-86` `'moments.result@1': (input, plugin) => { ... return runtime.moments.result(text(body.id, 64)); }`（`plugin` 未用）。
- **影响**：若产品契约是“插件只能操作自己创建/被授权范围的提醒与任务”，则一个获授 `reminders.list/cancel@1` 或 `moments.result@1` 的 4 级插件可枚举并取消用户/其他插件的提醒、读取其他任务结果（ID 为 UUID 时才需猜测，但 `reminders.list@1` 直接给 id）。若产品把该能力视为“用户显式授予的全量提醒/朋友圈管理权”，则现状符合能力声明——**需产品/协议契约确认**。`reminders.enqueue@1` 未来若进 level4 白名单会因无归属校验 fail-open，需先修。
- **修复建议**：按契约二选一：A）对 `reminders.list/cancel@1`、`moments.result@1` 增加 plugin 归属过滤（参考 `message.status@1` 的 owner 字段），token 任务按 `pluginId/pluginCalls` 校验；B）在 registry/文档中明确这是“全量管理能力”并保持 level4 单项授权，同时至少给 `reminders.enqueue@1` 补 `capturePluginAuthorization`。补 `feature-capabilities-reminders/moments` 的越权/归属测试。
- **验证方法**：两插件 fixtures：A 插件创建提醒/朋友圈 job，B 插件调 cancel/result；断言按契约返回 403/not_found 或（方案 B）文档+测试固定行为；回归 `plugin-moments-authorization.test.js`、`feature-capabilities-reminders.test.js`。

### D 汇总表

| ID | 级别 | 置信度 | 位置（主） | 问题一句话 | 验证状态 |
|---|---|---|---|---|---|
| M-01 | P1 | 高 | `src/app.js:476-488,525-536`; `server.js:112-118`; `unifiedCapabilityDispatcher.js:115-116` | 正常停机 `app.stop@1` 被 `capability_shutdown` 拒绝，插件收不到 stop | 静态 + `node tests/plugin-lifecycle.test.js` 1/6 fail（真实回归） |
| M-02 | P2 | 高 | `unifiedCapabilityDispatcher.js:429-446`; `app.js:293-309` | `submitDurable` 无生产调用，`host-tasks.jsonl` 永远空 | 静态 grep；`durable-replay/store.test.js` pass |
| M-03 | P2 | 高 | `bot.js:949-953`; `memory/store.js:521-553`; `features.js:89-95` | 共享池晋升无入口，默认开启的 sharedPool 恒空 | 静态 grep；`memory-v2-shared.test.js` 11 pass（仅 Store） |
| M-04 | P2 | 高 | `bot.js:1299-1316,1327-1329,1892-1907`; `services/search.js:129-148` | Agent 强制预搜索未传 `force`，多跑路由 LLM | 静态；`search-bot.test.js:206-217` mock 掩盖 |
| M-04b | P2 | 高 | `bot.js:1316,1329,1892-1901`; `services/search.js:245-250` | 内置搜索调用未传 `signal`，取消不中止 | 静态；`search-bot.test.js:185-203` 仅插件路径 |
| M-05 | P2 | 高 | `llm/client.js:282-284,474-475`; `pipeline/usage.js:114-125`; `bot.js:2044-2046,2133` | `requestId` 未用于 `usageSince`，并发串账/校准挨饿 | 静态 grep；`refactor-t02-request-usage.test.js` 仅 client 层 |
| M-06 | P2 | 高 | `http/routes/budget.js:17`; `services/budget.js:38-42,65-70`; `pipeline/usage.js:42` | 预算页用显示时区算峰谷，用量用北京时间，费用不一致 | 静态；`usage-display.test.js:78-79` 仅函数级 |
| M-07 | P3 | 高 | `memory/index.js:8,181-199`; `bot.js:52-55,1071` | `consolidate/forget` 占位导出，pipeline 绕过门面 | 静态；`memory-v2-recall.test.js:67-68` 仅断言 skipped |
| M-08 | P3 | 中 | `agentLoop.js:103,216-231` | 工具失败折叠 `tool_failed`，日志无错误码 | 静态 + 手工复现仅得 `spawn EPERM` |
| M-09 | P3 | 中 | `services/pluginSdk.js`; `services/stickerLibraryLocal.js` | 当前仓库仅测试引用，疑似孤立/外部工具待确认 | 静态依赖图 + grep；两测试文件存在 |
| M-10 | P3 | 高 | `configPatch.js:256`; `persona/store.js:104,210` | `configPatch↔persona/store` 循环依赖（lazy） | 依赖图脚本检出；现有测试 pass |
| M-11 | P3 | 中 | `pluginProtocol.js:365-376`; `unifiedPluginRuntime.js:164-186,226-278` | manifest 两套校验，契约漂移风险 | 静态；protocol matrix/integration 测试未全跑 |
| M-12 | P3 | 高 | `routes/care.js:103-105`; `routes/memory.js:38-63`; `routes/moments.js:35-53`; `routes/reminders.js:48,78`; `routes/stickers.js:41-135` | 路由直调 store/service 绕过 host 能力/统计 | 静态；多为注释声明的有意例外 |
| M-13 | P3 | 中 | `features/reminders.js:14-38,60-73`; `features/moments.js:83-86` vs `features/message.js:32-51` | 插件任务管理能力归属校验不对称/待契约确认 | 静态；相关 feature-capabilities 测试 pass 但未覆盖跨插件归属 |

---

## E. 待确认与下一批范围

### E1. 待确认项

1. **M-02 持久任务生产者**：`docs/统一调度规范.md` 只描述 dispatcher 的 `submitDurable()` API，没有说明由哪个宿主/插件入口产生持久任务；需产品/架构确认是“预留能力”还是“漏接线”。若是预留，文档/字段应降级标注；若需接线，先定哪些能力允许落盘重放（提醒/消息/朋友圈入队前的幂等与授权冻结）。
2. **M-03 共享池晋升入口**：确认计划入口形态（启动器 UI、本机管理路由、还是插件能力）；在此之前 `memoryV2` 默认 `sharedPool:true` 是否应改为 `false`，避免每轮空组装与文档误导。
3. **M-09 外部消费者**：`pluginSdk.js` 是否被仓库外的作者 CLI/发布脚本引用；`stickerLibraryLocal.js` 是否被旧版启动器或打包脚本以子进程调用（当前 Flutter 启动器本地脚本已改用 adapters 直读）。需在发布产物/外部仓库确认后决定删除或标注。
4. **M-13 授权契约**：`reminders.list/cancel@1`、`moments.result@1` 是否本就授予 level4 插件“全量管理”语义；若是，需要在 registry 描述/作者文档醒目说明，并给 `reminders.enqueue@1` 补归属后再考虑开放。
5. **Worker 相关验证**：本会话沙箱 `spawn EPERM`，以下仅静态确认、需在非受限环境复跑：`chat-agent-tools.test.js` 2 条插件工具用例、`plugin-agent-tools-fakehost.test.js` 12 条 worker/Node 用例、`plugin-protocol-integration/matrix`、`plugin-sdk*`、`plugin-process-manager`、`plugin-compat-parity` 等真实起子进程的用例；并复跑 `feature-capabilities-persona-settings/control` 的 EPERM 失败（疑似同样为环境写权限，不列入代码缺陷，待确认）。
6. **朋友圈桥接端到端**：本轮验证了 kernel 侧 `moments*`/`feature-capabilities-moments` 单测与路由静态调用；未运行 Python bridge 的真实 UIA/OCR 流程与 `/api/moments/permission|claim|complete` 联调，`bridge/moments.py` 行号来自静态阅读（`bridge/moments.py:324,343,419`），需在 Windows 微信环境 E2E 确认。
7. **`runtime.fetchImpl`**：`features/message.js:123` 读取 `runtime.fetchImpl`，但生产 `src/` 从未赋值（仅测试/自定义注入）。若生产预期支持代理/自定义 fetch，需要接线；否则仅是测试注入点（低优先）。
8. **`chatAgentClient.nativeHistory`**：每次 `createChatAgentClient` 新建 Map，随工具调用回合增长，但仅保留带 `nativeCalls` 的 `text_tool_*` 条目；回合内次数受 `maxCalls` 限制（4 或 2），每轮实例用完即丢，未发现泄漏；记录为待确认的备注而非问题。

### E2. 下一批范围 / 建议优先级

1. **先修 M-01**（P1 真实回归）：调整 `server.js` teardown 顺序或给生命周期 stop 专用通道；补 `plugin-lifecycle.test.js` 通过 + `d-package-teardown` 不回归。随后复核 `plugins.stop` 是否还会在其他调用路径（`runtime.plugins.stop()` 直接调用时 capabilities 未关→正常；仅 server teardown 触发）。
2. **修 M-05 + M-06**（用量/预算口径）：先统一 `requestId` 用量归属（T02 收尾）和计费时区，补 Bot 级并发 + 路由级一致性测试；这是“预算”主题的核心可信度。
3. **补 M-04/M-04b + 集成测试**：`searchForChat` 透传 `force/signal`；将 `search-bot.test.js` 的时效用例改为真实 `searchService.search` + fake LLM，断言不调用路由、取消立即返回。
4. **决定并处理 M-02/M-03**：持久任务与共享池要么接线成端到端功能，要么降级为明确预留/默认关闭；同步 `docs/统一调度规范.md`、`docs/记忆系统.md`、`docs/CHANGELOG.md`、registry 描述。
5. **结构清理（可排期）**：M-07 记忆门面、M-09 孤立模块、M-10 循环依赖、M-11 manifest 单一校验、M-12 路由跨层、M-13 插件归属契约。
6. **下一批代码审计范围**：`bridge/` 与 `bridge_linux/` 的 HTTP 契约一致性（提醒/朋友圈/表情包/联系人同步/插件中继）；`src/adapters/**` 搜索适配器与 `services/search.js` 的供应商契约；`src/http/routes/index.js` 的 `pluginApiRoutes` 与 `pluginRelayManager` 路径白名单一致性；`tools/remote-console/`；插件进程管理真实 worker 行为（需非沙箱环境）。

---

## 附：本轮验证记录（供复现）

- 仓库：`git status --short` 为空（除本报告新文件外无改动）；HEAD `f2fa0a3c`。
- 静态依赖图脚本（临时文件，不入库）结论：`configPatch.js <-> persona/store.js` 单环；只被 `src/app.js` require 的模块（非孤立）：`gateway,scheduler,store,bot,contacts,digest,durableStore,pluginHost,relayManager,stickerService,streamingChat,moments*,momentComments,momentAutoComment,logger,mediaCache,ownerName,trace`；无 `src` require 的：`linkPageWorker`（`links.js` Worker 路径加载）、`memory/convert`（`scripts/migrate-memory.js`）、`launcherSnapshot`（`launcher_platform.dart` 子进程）、`pluginSdk`（仅测试）、`stickerLibraryLocal`（仅测试）、`unifiedPluginWorker/unifiedWasmWorker`（`unifiedPluginRuntime.js:465` 子进程路径）。
- 能力对照：registry 64 calls = 63 enabled + `message.submit@1`（enabled:false）；`createFeatureCapabilities` 实现 63 个 enabled handler（静态正则计数 62 + `voice.settings@1` 单行写法 1），无缺失 handler、无多余 handler。
- 通过的相关测试（`node tests/<file>`）：`agent-loop`、`agent-llm`、`agent-host-tools`、`agent-tool-selfawareness`、`chat-agent-client`、`durable-replay`、`durable-store`、`plugin-task-authorization`、`plugin-moments-authorization`、`stickers-plugin-attribution`、`diary`(31 pass)、`reminder`(28)、`bot-reminder-admission`(10)、`feature-capabilities-search-budget`(9)、`feature-capabilities-moments`(7)、`feature-capabilities-reminders`(31)、`feature-capabilities-memory`(7)、`feature-capabilities-contacts`(5)、`moments`(32)、`moment-auto-comment`(14)、`moment-comments`(8)、`budget-estimate`(9)、`memory-budget`(8)、`memory-budget-plan`(20)、`memory-v2-recall`(4)、`memory-v2-shared`(11)、`refactor-t03-moments-caller`(5)、`streaming-chat`(13)、`search-service`(33)、`search-router`(13)、`search-bot`(11)、`plugin-host`(5)、`plugin-relay-manager`(8)、`unified-capability-dispatcher`(13)、`unified-host-dispatch`(53)、`feature-capabilities-message`(9)、`refactor-t18-service-lifecycle`、`d-package-teardown`、`d-package-startup-rollback`、`refactor-t02-request-usage`、`usage-display`。
- 失败：`plugin-lifecycle.test.js` 1/6 fail（`正常停机…app.stop`，真实回归 M-01）；`chat-agent-tools.test.js` 2/12 fail、`plugin-agent-tools-fakehost.test.js` 12/14 fail、`feature-capabilities-persona-settings.test.js` 1/2 fail、`feature-capabilities-control.test.js` 1/9 fail，均为本沙箱 `spawn EPERM`/文件写 `EPERM` 环境限制（手工复现 `tool.execute({metric:true})` 抛 `Error: spawn EPERM`），不计为代码缺陷，需在非受限环境复跑确认。
