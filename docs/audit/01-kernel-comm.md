# 内核侧全局通信层协议审计

> 范围：Node 内核正常协议与功能一致性静态核对；未修改源码/配置/测试，未运行写数据测试。结论中的“测试覆盖”仅指仓库已有测试文件。

## A. 内核模块清单

| 模块 | 职责/入口 | 对外接口与依赖 | 风险 |
|---|---|---|---|
| `server.js` | HTTP/Unix socket 启动、监听、teardown | `createServer`、插件 IPC；依赖 runtime、HTTP server | 启停顺序影响正在执行的请求 |
| `src/http/router.js` + `routes/index.js` | 安全前置、精确/正则路由、统一错误响应 | 21 个路由模块；`runtime.pluginApiRoutes` 暴露元信息 | 正则路由按注册顺序匹配 |
| `src/http/security.js` | Origin、CSRF、远程 token 检查 | 所有 HTTP 请求 | loopback 与桥接 token 语义需保持一致 |
| `src/adapters/gateway.js` | webhook 入站、聊天 turn deadline、outbound 发送 | `/webhook/{platform}`、网关 token、Bot/统一能力 | `sent/submitted` 不等于微信送达 |
| `src/services/unifiedCapabilityDispatcher.js` | host/plugin capability 注册、校验、授权、并发、幂等、关闭 | `invokeHost`、`invoke`、`defineHost` | 注册表、白名单、插件授权任一不一致即拒绝 |
| `src/services/features/index.js` | 宿主 handler 唯一装配点 | 64 个 registry calls 中 63 个有 handler；`message.submit@1` disabled | 新增能力必须同步注册、装配、授权/测试 |
| `src/core/events.js` | 动作账本/状态文案，不是通用事件总线 | memory/persona 等调用 | `submitted`、`unconfirmed` 等状态不能被上层误读为送达 |
| `src/core/trace.js` | 会话决策摘要 JSONL/raw 留存与清理 | Bot 记录 `msg/decision/state` | 写失败静默，不影响回复，故障需从日志外确认 |

## B. 全局通信协议表

### B1 HTTP 入站与桥接

| 接口 | 方向/载荷 | 生产者→消费者 | 错误、超时、顺序、生命周期 | 风险 |
|---|---|---|---|---|
| `POST /webhook/{platform}` | bridge/gateway JSON；token 可在 header/query/body | 桥接或外部网关→`gateway.handleInbound`→Bot | token 缺失/不符 403；未知平台 404；禁用返回 200 skipped；turn timeout 默认 120000ms，0 不限；同会话由 Bot 串行 | HTTP 200 只代表内核处理结果，回复送达另有回执 |
| `GET /webhook/{platform}` | token + challenge/echostr | 网关探活→gateway | token 403；challenge 原文 200 text/plain；无 challenge 返回 status | token query 兼容性需保留 |
| `POST /api/bridge/heartbeat` | `{platform,...}` + bridge token | bridge→`gateway.heartbeat` | 未知平台 404、token 403、成功 200；无独立 deadline | heartbeat 与 webhook 都会更新桥接在线态 |
| `POST /api/chat` | `{text,mode,sessionId,...}`；SSE 输出 | launcher/UI→`runtime.chat.stream` | 空 text 400；断开 Abort；首事件后流错误发 SSE done；未开始流错误 500 | SSE 客户端须处理断线与 `done.error` |
| `/api/config`, `/api/settings`, `/api/persona`, `/api/memory/*`, `/api/moments/*`, `/api/plugins/*` | JSON 读写 | Flutter launcher→HTTP | router 统一 400/404/405/500；配置/领域路由分别做 loopback/token 约束 | 启动器消费路径见 `launcher_flutter/lib/data/api/launcher_api.dart` |
| `/api/care/*`, `/api/pat/*`, `/api/reminders/*`, `/api/stickers/*` | 桥接回执/领取/确认 JSON | bridge→宿主能力 handler | 许多 bridge 操作使用 gateway token；部分 gate/status 仅 loopback；排队/领取结果不是完成 | 回执接口的重复提交与未知结果依赖各领域状态机 |
| `/healthz` | 无载荷 | 任意方法→HTTP router | 任意 method 均 200 `{ok:true,up:true,...}` | 与“健康”仅表示 HTTP 进程存活一致，不表示桥接/模型可用 |

HTTP 共性：`router.handle` 先解码 URL、写安全头、执行 `checkRequest`，精确路由优先、随后正则路由；方法不匹配 405、未知 404；异常状态使用 `statusCode`，500 对外泛化，其他错误只返回脱敏首行。`readBody` 上限 2 MiB，非对象 JSON 400，超限 413（继续读完以便客户端收到响应）。证据：`src/http/router.js:44-85`、`src/http/protocol.js:5-65`、`src/http/routes/index.js:5-37`。

### B2 插件 hook 与 capability

注册表声明 14 个 providers：`chat.handle/generate/reply/search/pre_reply/received/prompt/before_send/dispatched@1`、`app.start/stop@1`、`tool.run@1`、`agent.tool@1`、`task.tick@1`。下表选取六个聊天阶段；另有 handle 接管、search 搜索和 reply 结果处理（`src/pipeline/bot.js:170-188,1310-1315,1429-1457`）。

| 阶段 | 方向/输入输出 | 失败/取消语义 |
|---|---|---|
| `chat.received@1` | Bot→observe providers，收到规范化消息 | observer 失败记录日志，不阻断主线（已有 `tests/plugin-chat-hooks.test.js`） |
| `chat.pre_reply@1` | Bot→gate，决策/消息 | gate 取消按故障处理，可能阻断回复 |
| `chat.prompt@1` | Bot→enhance，system/prompt/history | 仅声明 conversation-history/chat.history 才注入最多 12 条 history |
| `chat.generate@1` | Bot→replace/route，提示词→生成文本 | 生成阶段结果进入后续 reply/finalize |
| `chat.before_send@1` | Bot→enhance，发送文本→改写文本 | 取消抛出；普通异常保留原文 |
| `chat.dispatched@1` | Bot→observe，action/sent/reason | observer 失败只记日志，不改变发送结果 |

`runtime.capabilities.invokeHost()` 链路为：registry call 存在且 enabled → 活跃上下文/取消 → plugin approved → plugin calls 声明 → input schema → host handler → deadline → admission/执行；未知、禁用、撤权、未声明、schema 错误、无 handler、超时均 fail closed。证据：`src/services/unifiedCapabilityDispatcher.js:694-733`、`src/services/hostCapabilities.js:17-33`。宿主启动时将 `createFeatureCapabilities(runtime)` 全量登记，未登记会导致 `host_capability_unknown`：`src/app.js:282-293`。

幂等：非只读 host write 能力可按“能力+调用者+key”在进程内缓存 5 分钟/最多 256；在途同 key 共享 promise，成功结果深拷贝复用，禁用/撤权/校验仍先执行。已有测试覆盖 completed write reuse、不同 key 新执行：`tests/unified-host-dispatch.test.js:1289-1315`、`tests/feature-capabilities-cover.test.js:105-113`。不跨进程，崩溃后的外部未知结果仍需领域回执语义（文档 `docs/统一调度规范.md:92-112`）。

### B3 事件账本、trace、关闭闸门

- `events.js` 规范化动作类型为 sticker/send/link/web/pat，截断 type/detail/status，并将 `queued/sending/confirmed/submitted/unconfirmed/...` 映射为诚实文案；它是动作账本，不是广播总线（`src/core/events.js:17-60`）。
- `trace.record` 以 platform/chatId/msgId/text 前 200 字 hash 生成 fp，写摘要 JSONL；raw 可选覆盖写入，记录失败静默；按 60 秒触发 prune，raw 24h/200 个，摘要 3 天（`src/core/trace.js:68-141`）。
- `runtime.capabilities.closeAndDrain()` 是 capability 关闭资源；应用把 capabilities、plugins、scheduler、store 等注册为资源并在 teardown 逆序释放。关闭期间新调用/排队失败，运行中 handler 允许收尾（设计文档 `docs/统一调度规范.md:147-154`；已有关闭测试 `tests/unified-capability-dispatcher.test.js:21`、`tests/refactor-t18-service-lifecycle.test.js:52`）。

## C. 接口清单与兼容性

| 接口族 | 定义/调用点 | 兼容性风险/适配层 |
|---|---|---|
| `Router.get/post/any/pattern/handle` | `src/http/router.js:19-75`；routes/index 注册 | 精确方法表与 pattern 顺序是协议；新增路由需避免 shadow |
| `gateway.verifyToken/handleInbound/send` | `src/adapters/gateway.js:211-267,360+`；bridge 和 webhook | token 三处兼容输入及 `local` 标志不能删 |
| `capabilities.invokeHost/invoke/defineHost` | dispatcher；hostCapabilities 转发 | 插件旧 `host.call` 由 facade 保持；未声明不自动开放 |
| 六阶段 chat hooks | `src/pipeline/bot.js:643-779` 及调用点 | gate/observe/enhance 的失败策略必须保持；已有测试仅覆盖部分 observer/registry |
| `events.clampEvent/formatEvent` | `src/core/events.js`；memory/persona | 状态文案是用户可见协议，不能把 submitted 改成 confirmed |
| `trace.record` | `src/core/trace.js`；Bot 决策路径 | trace 为旁路，失败不应阻断主链；raw 配置需继续核对 |
| Flutter API | `launcher_flutter/lib/data/api/launcher_api.dart`、`lib/platform/phone_kernel_request.dart` | 客户端路径列表需随 HTTP 变更同步；本次仅静态核对，未构建启动器 |

## D. 风险分级与验证建议

| ID | 级别/置信度 | 证据与问题 | 影响/建议/验证 |
|---|---|---|---|
| KCOMM-P3-01 | P3，高 | `src/adapters/gateway.js:360-393`：无 outboundUrl 时 `outbound.dryRun=true`。`src/app.js:53-56` 排除非本地 dryRun；`bridge/receiver_mixin.py:1061-1079` 按 action、reply 和 bubbles 处理文字回复。`src/http/routes/wechat.js:23-39` 返回发言许可，不是送达回执。 | 本地交给桥接属正常路径，未见上述消费者仅凭 ok 判送达。建议明确提交与送达的区别；已有 `tests/plugin-chat-hooks.test.js:381-390` 区分本地与非本地 dryRun，未执行。 |
| KCOMM-P3-02 | P3，高 | `src/services/pluginProtocolRegistry.json:81,121` 同一数组重复声明 `message.sendImage@1`；`src/services/pluginSdk.js:16-17` 用 Set 去重。 | 注册表卫生问题，不增加 SDK 可见权限。建议检查原始数组唯一性并比较去重前后 SDK 列表。 |
| KCOMM-P3-03 | P3，高 | `src/core/trace.js:137-141` 明确让摘要写入失败静默降级，避免阻断回复。 | 仅影响排障可见性。建议增加失败计数；用不可写目录验证回复正常且计数递增。 |
| KCOMM-P2-01 | P2，高 | HTTP body 仅 2 MiB，超限后继续消费请求并返回 413（`src/http/protocol.js:33-60`）；客户端必须正确处理而不能等待业务响应。 | 大媒体/导入接口若未走独立上传协议会失败。建议对涉及导入的路由明确限制与错误契约，补边界测试。 |
| KCOMM-P2-02 | P2，高 | 关闭闸门、排队、幂等均进程内；文档明确幂等不跨进程且崩溃后副作用未知（`docs/统一调度规范.md:92-112`）。 | 重启/多进程部署可能重复外部动作。建议外部动作使用领域回执/幂等键，验证 crash-after-side-effect 场景。 |
| KCOMM-P3-04 | P3，中 | `src/http/router.js:58-62` 前置检查通过后，`/healthz` 不区分方法。`docs/架构总览.md:85` 仅说明 GET，`tests/sticker-startup.test.js:82-108` 测启动及维护期间可用性，未证明任意方法是兼容要求。 | 存活不代表业务就绪；建议用 GET 探活，结合状态和心跳判断业务可用性。非 GET 兼容意图待确认，变更前补方法矩阵测试。 |

无 P0、无 P1；P2 两项、P3 四项。未证实主链中断或错误报告送达。P2 是需验证的客户端边界与重启恢复风险，不代表已有事故；P3 是契约说明、注册表卫生或可观测性建议。

## E. 待确认与下一批建议

1. 需在具备网络证书的环境只读重查 origin/upstream `main` 与开放 PR（本环境访问 GitHub API 因 TLS/SSRF 失败），确认是否有未合并的 bridge timeout/fork 同步变更。
2. 需完整读取 `src/app.js` lifecycle、`server.js` teardown 以及 `src/services/pluginProtocol.js` runtime 授权生命周期，补充关闭时序图与插件安装/撤权边界。
3. 需运行现有只读单元测试或由 CI 提供结果，区分静态结论与自动化覆盖；本报告未执行测试。
4. 需 Flutter `flutter analyze/test` 或客户端集成证据，确认 `/api/status`、config/settings、memory、stickers、moments 路径与响应字段兼容；本报告仅静态搜到调用点。
5. 需核对完整 HTTP 路由 handler 的逐接口 payload/schema（尤其 persona/config/memory/moments/stickers/reminders），本报告先覆盖路由注册、桥接主链及 capability 链路。

## 证据边界

结论均来自本地代码/仓库文档和已有测试文件的静态阅读；没有修改源码、配置、测试或 git 状态，没有执行会写数据的测试，也没有把网络查询失败当作远程状态结论。
