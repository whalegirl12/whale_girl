# 05 启动器 `/api` 字段级契约核对（第二批只读审计）

- 范围：`launcher_flutter/lib/data/api/launcher_api.dart`、`lib/data/theme/*`、`lib/app/*`、`lib/ui/pages/*` 中所有直接调用内核 `/api/*` 的代码 ↔ `src/http/routes/*.js`、`src/services/status.js`、`src/services/moments.js`、`src/services/features/moments.js`、`src/services/reminderService.js`、`src/services/stickerService.js`、`src/persona/*`、`src/services/settings.js` 等响应生产者。
- 方法：先全量提取客户端 `/api/*` 字面量（76 个路径，含平台白名单与动态拼接；排除 `lib/platform/` 的白名单/前缀后，客户端直接请求的字面量路径去重为 70 个，另有按动作动态拼接的 `/api/moments/comments/{generate,reply,ignore}` 与 `/api/persona/preset/reset-market` 等），再按任务优先级逐接口核对「内核响应形状 → `LauncherApi` 解码/投影 → 页面/主题服务字段消费」。
- 只读纪律：未改任何源码、配置、测试、git；仅新增本文件；未运行 `flutter analyze/test`（按任务要求避免环境挂起）。运行证据限于 Node 纯内存 fixture（临时脚本放在 `%TEMP%`，未写入工作区）：以桩 `runtime` 调用 `statusPayload()`、`Gateway.status()` 与 `personaStore.summary()`，确认了 `gateways[].stats` 与平铺字段同时存在、`budget.lastUsage` 字段集、`bridge` 字段集，以及 `persona.summary()` **不含** `emojiChance`。
- 工作树说明：审计期间 `src/http/routes/care.js` 被其他协作者更新；本报告以最终读取到的工作树为准（`/api/care/due` 现已豁免桥接 token，仅要求回环，见 `src/http/routes/care.js:57-58`；因此不把它列为问题）。`src/adapters/gateway.js:471-475` 已同时输出平铺统计与嵌套 `stats`（X-01 的内核侧已修）。
- 严重级口径：P1 需运行证据，本轮没有；P2＝消费端无回退且造成真实显示错误/功能失效；P3＝影响较小的显示/诊断偏差、或仅影响可执行主题的待确认项。

## A. 结论摘要

| 项目 | 数量 | 说明 |
|---|---:|---|
| 核对端点 | 70 个直接请求端点（另有 4 个动态动作路径；矩阵按 36 组列出） | 其中完整字段级核对 24 个优先端点与其直接写入端点；其余核对到被消费的顶层字段或仅 `ok` 判定，细项见「未核清单」 |
| P0 / P1 | 0 / 0 | 无运行证据支持 P1；未发现阻断/数据丢失级契约错误 |
| P2 | 3 | **L-01**（X-01 在内核与 `fromJson` 已修，但控制器重建快照时把 `gatewayStats` 丢掉，状态页/主题计数仍恒 0）、**L-03**（账号确认值 `verifiedWechatAccount` 是昵称，桥接页拿它和账号目录 ID 比较，账号卡永不显示「当前账号」并触发 15s 切换锁）、**L-04**（朋友圈动态时间是 `create_time` 秒级数字，启动器读 `time`，读取结果/主题列表时间恒空） |
| P3 | 5 | **L-02**（控制器同一次重建还丢掉 `wechatWindow`/`wechatAccountGuard`）、**L-05**（`/api/settings/test` 成功结果把 `message/sample` 嵌在 `probe` 内，前端把 Map 当文案并读错层级）、**L-06**（`/api/persona` 不返回 `emojiChance`，主题人设编辑器却把它列为可读字段）、**L-07**（提醒列表查不存在的 `time`，把 `dueAt` 毫秒原样显示）、**L-08**（`moments.result` 的 `unconfirmed` 终态未被等待循环识别，120 秒后才报误导性的超时） |

**最值得先修的一条**：L-01。X-01 的修复让 `LauncherRuntimeSnapshot.fromJson()` 能读到 `gateway['stats'][key]`（`launcher_api.dart:200-207`），但 `LauncherAppController._refreshStatusNow()` 在 `launcher_controller.dart:512-536` 重新构造快照时没有传入 `gatewayStats`；构造函数默认值是空 Map（`launcher_api.dart:86`），于是 `status_page.dart:388-389` 的「本次收发」和 `theme_business_summary_service.dart:49-52` 的主题 `counters` 仍然全为 0。现有 `test/launcher_api_test.dart:33-38` 只测 `fromJson`，`test/theme_business_*` 直接注入手写快照，均绕过控制器，所以测试全绿也发现不了。

**未重复报告 X-01 本身**：`Gateway.status()` 现已在 `src/adapters/gateway.js:471-475` 同时给出平铺字段与嵌套 `stats`，`launcher_api.dart:200-207` 也只读嵌套 `stats`，二者是一致的；问题只在控制器把已解析结果丢掉。

## B. 核对矩阵

> 字段结论中的「一致」指生产者发送的字段名/类型与消费端读取及回退逻辑相容；「部分」指只核对了消费端实际读取的字段；「漂移」对应 C 节问题 ID。

| # | 接口（方法） | 内核生产者 file:line | 客户端消费 file:line | 字段与结论 |
|---:|---|---|---|---|
| 1 | `GET /api/status` | `src/http/routes/status.js:9`；`src/services/status.js:64-107`（`budget/usageSnapshot` `:17-62`）；`src/adapters/gateway.js:441-476` | `launcher_api.dart:134-211,1241-1261`；`launcher_controller.dart:505-541`；`status_page.dart:94-105,255-280,380-391`；`theme_business_summary_service.dart:42-60`；`diagnostics_page.dart:89-90,124` | `provider/model/needsKey/hasKey/mock/uptimeSec/pid/port/lastUsage(hitRate,ratio,cost.cny,promptTokens,cacheHitTokens,completionTokens,estimatedPromptTokens)` 一致；`cost.band` 客户端暂未消费。**漂移 L-01/L-02**：控制器重建快照漏传 `gatewayStats/wechatWindow/wechatAccountGuard`（`fromJson` 已读，`:198-207`）。`diagnostics_page` 仅把原始 JSON 透传给 `diagnostic-report.cjs`，不读字段。 |
| 2 | `GET /api/recent` | `src/http/routes/status.js:11-15`；`src/services/status.js:136-154` | `launcher_api.dart:1263-1267`；`status_page.dart:15-20,340-366` | 内核 `items[{ts,who,text,role,chatType,platform}]`；客户端读 `ts/who/text`，一致。 |
| 3 | `GET/POST /api/config` | `src/http/routes/config.js:16-50`；`src/infra/configPatch.js:159-184` | `settings_page.dart:197-213,265-267,286-296,353-367`；`bridge_page.dart:165-196,407-411`；`reminders_page.dart:128-163`；`persona_page.dart:164-184`；`theme_reminder_rules_service.dart:41-60`；`launcher_controller.dart:292-305` | `{ok,config,secrets,secretMasks,configFile,settingsFile}` 一致；`secrets['admin.spell']`、`secretMasks`、`config.*` 读取与 `publicConfig`/`SECRET_PATHS` 匹配。POST 的 `changed/clearedSettings/status` 客户端未读（只用 `ok`）。 |
| 4 | `GET/POST /api/settings` | `src/http/routes/settings.js:24-35`；`src/services/settings.js:31-77,336-353` | `settings_page.dart:197-267,395-470,503-578,881-960`；`persona_page.dart:151-194,371-375` | `providers{label,baseUrl,model,needsKey,hint,models,visionModels}`、`vision{provider,baseUrl,model,keyMasked}`、`thinking/userName/temperature/keyMasked/hasKey`、`group.cooldownSec` 均一致；POST 的 `status/settings` 客户端未读。 |
| 5 | `POST /api/settings/test` | `src/http/routes/settings.js:37-59`；`src/llm/client.js:1032-1058` | `launcher_api.dart:1340-1350`；`launcher_settings_service.dart:20`；`settings_page.dart:620-630` | **漂移 L-05**：成功返回 `{ok:true,probe:{ok,sample,...}}`，客户端按顶层 `message/sample` 读取并把 `result['probe']`（Map）直接拼进状态文案。 |
| 6 | `GET/POST /api/features` | `src/http/routes/features.js:9-22`；`src/infra/features.js:252-272` | `phone_features.dart:224-229`；`plugins_page.dart:183-193,873` | `features` 是数组，元素含 `key/value` 等；两端只按 `key+value` 判定，一致。 |
| 7 | `GET/POST /api/persona` | `src/http/routes/persona.js:13-36`；`src/persona/store.js:268-292`；`src/services/persona.js:38-103` | `persona_page.dart:149-270,326-386`；`theme_persona_editor_service.dart:70-127`；`theme_persona_presets_service.dart:93-101` | `persona{name,age,job,personality,appearance,background,customPrompt,privateMaxChars,groupMaxChars,maxBubbles,historyTurns,groupHistoryTurns,sourcePreset}`、`presetSource`、`ok/error` 一致；原生页 `emojiChance` 从 `/api/config` 的 `chat.emojiChance` 回退读取（`persona_page.dart:205-207`），但主题编辑器只读 `/api/persona` → **漂移 L-06**。 |
| 8 | `GET /api/persona/presets` | `src/http/routes/persona.js:39-41`；`src/persona/presets.js:146-220` | `launcher_api.dart:1287-1291`；`persona_page.dart:249-271`；`theme_persona_service.dart:26-41`；`theme_persona_presets_service.dart:62-82` | `presets[{id,name,source,...}]`；`_project` 校验 `id/name`、按 `source` 投影，一致。 |
| 9 | `POST /api/persona/preset`（含 `GET` 预览） | `src/http/routes/persona.js:52-94`；`src/services/persona.js:180-196` | `persona_page.dart:298-303`；`theme_persona_service.dart:62-75`；`theme_persona_presets_service.dart:99-101` | 导入只读 `ok/error`、`applied`（原生页只判 `ok`）；`error` 文案在 `too_long` 时正确返回；一致。 |
| 10 | `POST /api/persona/preset/save|rename|delete|reset-market` | `src/http/routes/persona.js:96-121`；`src/services/persona.js:124-159`；`src/persona/presets.js:281-322,401-415` | `theme_persona_presets_service.dart:102-137`；`persona_page.dart:419-462` | `save`/`rename` 返回 `preset{id,name,source,...}`，`_project(saved)` 与 `result.data['preset']` 匹配；`delete` 只读 `ok`；一致。 |
| 11 | `POST /api/persona/export` | `src/http/routes/persona.js:43-48`；`src/services/persona.js:168-171`；`src/persona/presets.js:235-...`（`fromConfig`） | `persona_page.dart:510-543` | 读取 `result.data['persona']['customPrompt']`；`shareDocument` 的 `document` 来自 `fromConfig`，含 `customPrompt`，一致。 |
| 12 | `GET /api/reminders` | `src/http/routes/reminders.js:42-52`；`src/services/reminderService.js:190-205,543-548` | `launcher_api.dart:1281-1285`；`reminders_page.dart:126-170,509-523`；`theme_bridge.dart:493-518` | 顶层 `items` 被 `_listFrom(['reminders','items'])` 命中；`rules` 被忽略（页面改从 `/api/config` 读 `reminder.*`）。`items[]` 实际键为 `{id,wxid,name,chatType,text,dueAt,status,attempts,error,createdAt,finishedAt}`，无 `time`；**漂移 L-07**。 |
| 13 | `POST /api/reminders/create` | `src/http/routes/reminders.js:55-72`；`src/services/features/reminders.js:17-30` | `theme_bridge.dart:530-592` | 返回 `item{id,dueAt,status}`；主题桥接按同样三个字段校验并投影，一致。 |
| 14 | `POST /api/reminders/cancel` | `src/http/routes/reminders.js:74-82`（`service.cancel` 返回 `{ok,item}`/错误体） | `theme_bridge.dart:594-600`；`reminders_page.dart:310-321` | 两端只判 `ok/error`；一致。 |
| 15 | `GET/POST /api/moments/settings` | `src/http/routes/moments.js:67-78`；`src/services/features/moments.js:88-102`；`src/services/configCommands.js:49-86` | `launcher_moments_operations.dart:29-38,48-53`；`moments_page.dart:850-888,928-971` | GET 返回 `{ok,autoLike,autoLikeMaxPerDay,autoReadEveryHours}`；客户端先取 `result['settings']` 再回退到扁平对象，命中。POST 同时接受 `moments.autoLike` 与短名，一致。 |
| 16 | `GET/POST /api/moments/publish-settings` | `src/http/routes/moments.js:79-106`；`src/services/momentsPublisher.js:65-78,99-117` | `moments_page.dart:826-847,1035-1047`；`theme_moments_service.dart:24-43,117-137` | GET/POST 扁平返回 `{ok,featureEnabled,enabled,withImage,account,interval,maxPerDay,nextCheckAt,status,count,...}`；`_loadSettings`/`_project` 对 `settings` 嵌套有回退到顶层，一致。 |
| 17 | `POST /api/moments/publish-test` | `src/http/routes/moments.js:107-120`；`src/services/features/moments.js:110-126` | `launcher_moments_operations.dart:17-20`；`moments_page.dart:1049-1063` | 客户端只判 `ok/error`；一致（成功仅代表入队，非送达，已由注释说明）。 |
| 18 | `POST /api/moments/publish-folder` | `src/http/routes/moments.js:121-129` | `launcher_moments_operations.dart:22-27`；`moments_page.dart:1065-1075`；`phone_features.dart:145` | 读取 `dir`（字符串），生产者返回 `{ok,dir}`，一致。 |
| 19 | `GET /api/moments/latest`、`POST /api/moments/read|action`、`GET /api/moments/result` | `src/http/routes/moments.js:136-152`；`src/services/moments.js:151-170,516-518,596-612,673-...,748-753` | `launcher_moments_operations.dart:110-180`；`moments_page.dart:1018-1033,1084-1100,1449-1467`；`theme_moments_service.dart:53-82` | `snapshot{items[{id,nickname,text,create_time,imageCount,videoCount,own,likedByMe}]}`、`result{ok,id,status,error,items}` 中除时间字段外一致：客户端读 `time`（字符串）而内核发 `create_time`（秒级数字）→ **L-04**；等待循环漏认终态 `unconfirmed` → **L-08**。 |
| 20 | `GET /api/moments/auto-comment`、`POST /api/moments/auto-comment/preview` | `src/http/routes/moments.js:47-54`；`src/services/momentAutoComment.js:100-113,155-172,401-411` | `launcher_moments_operations.dart:40-53,103-108`；`moments_page.dart:892-926,994-1015` | `settings{enabled,maxPerDay,minGapMinutes,maxChars,window,useImage,targets[]}`、`status{count,inWindow,accountReady,...}`、`preview{comment,item.nickname}` 全部一致。 |
| 21 | `GET/POST /api/moments/comments/*` | `src/http/routes/moments.js:32-45`；`src/services/momentComments.js:21-48,102-125` | `launcher_moments_operations.dart:59-101`；`moments_page.dart:276-372,775-823` | `snapshot{account,settings{enabled,auto,prompt,interval,limit,daily,start,end,whitelist},pending,history,today,ignored,lastCheck,initialized,busy,revision,error}` 与页面读取一致；`command` 只判 `ok`。 |
| 22 | `GET /api/stickers/status` | `src/http/routes/stickers.js:66-72`；`src/services/stickerService.js:501-592,624-632`；`src/adapters/stickerMeanings.js:20-38` | `launcher_api.dart:1305-1319`；`stickers_page.dart:201-321,1005-1019`；`theme_sticker_service.dart:55-135` | 顶层 `enabled/mode/fallback/ensureSend/dir/configuredDir/collectReceived/demandChance/maintenance/pending/testChat/emotions[]` 与 `emotions[].{key,label,items[{id,name,path,version,hash,metadata}]}` 的关键字段一致（`items` 由 `annotate()` 补 `hash/metadata`）。仅核对顶层与关键子字段，未逐字段核对全部 metadata。 |
| 23 | `POST /api/stickers/packs/*` | `src/http/routes/stickers.js:80-86`；`src/services/stickerPackManagement.js:63-101`；`src/adapters/stickerPacks.js:33-36,116-121` | `sticker_pack_dialogs.dart:20-200,360-455,638-650,1172-1181,1283-1294`；`plugins_page.dart:303-340`；`sticker_pack_market.dart:119-242` | `items[]`（list/catalog）、`manifest{id,name,author,version,category,description,license,imageCount,animatedCount,...}`、`images[{data,mime,summary,meaning}]`、`rebuilt`、`sha256` 在消费端均有对应键；顶层一致（未逐个核对 manifest 全部字段与 export 分支）。 |
| 24 | `POST /api/stickers/{rescan,test,category,import-presets,upload,delete,meaning,recognize,match}` | `src/http/routes/stickers.js:74-78,88-90,115-137,187-273`；`src/services/stickerManagement.js:28-91`；`src/adapters/stickers.js:992-1035` | `launcher_stickers_operations.dart:10-78`；`sticker_dialogs.dart:613-728,955-982`；`stickers_page.dart` 多处 | `uploaded[].name`、`uploaded` 列表、`metadata`、`items` 一致；只核对被消费字段，`metadata` 子字段未逐项展开。 |
| 25 | `GET /api/stickers/image` | `src/http/routes/stickers.js:94-113` | `stickers_page.dart:941,1910`（拼接 query） | 只核对路径/查询参数（`emotion`,`name`）基本形式；完整 URL 构造与各调用点未逐行核对（见未核清单）。 |
| 26 | `GET /api/diary`、`POST /api/diary/generate` | `src/http/routes/diary.js:11-19`；`src/services/diary.js:39-45`；`src/services/features/diary.js:14-22` | `reminders_page.dart:238-270` | `status/message/file/enabled/time/sendToOwner` 中客户端读 `status/message`，生成 202 的响应同样带 `message`，一致。 |
| 27 | `GET /api/wechat/accounts` | `src/http/routes/wechat.js:45-47`；`src/services/wechat.js:229-263,61-116` | `launcher_api.dart:1269-1273`；`bridge_page.dart:271-359` | 顶层 `accounts[]` 含 `account/wxid/nick/lastActive/active`，客户端 `nick/account/wxid/active` 读取一致；`current/wanted` 为账号目录（`wechat.js:247-248`），与 `verifiedWechatAccount` 的昵称语义冲突 → **L-03**。 |
| 28 | `POST /api/wechat/accounts/refresh` | `src/http/routes/wechat.js:49-54`；`src/services/wechat.js:266-...`（`refreshWechatAccounts`） | `launcher_api.dart:838-847`；`bridge_page.dart:246-269` | 客户端判 `ok && refreshed!==false`、错误取 `error||data['error']`；失败响应为 200 + `refreshed:false,error`，一致。 |
| 29 | `POST /api/wechat/account` | `src/http/routes/wechat.js:56-71` | `bridge_page.dart:376-396`（`launcher_api.post`） | 读取 `wanted/current/accounts/ok/error`；字段存在，但 `current`/`accounts[].account` 是目录 ID，`_awaitConfirmation(current)` 与 `verifiedWechatAccount` 比较同一问题 → **L-03**。 |
| 30 | `GET /api/wechat/contacts` | `src/http/routes/wechat.js:75-93`；`src/services/features/contacts.js:61-74`；`src/services/contacts.js:21-38,140-147` | `launcher_api.dart:1275-1279`；`contact_picker.dart:6-14,69-114`；`bridge_page.dart:817-904`；`persona_page.dart:595-628`；`moments_page.dart:1508-1543` | 默认 GET 返回 `{ok,account,updatedAt,total,items[{wxid,name,remark,isGroup,label}]}`，消费端均有回退，一致。`wechatId` 仅在 `includeWechatId=1` 时附带（`wechat.js:84-91`），`launcher_api.contacts()` 未带该参数，`persona_page.dart:627` 读到的 `wechatId` 恒空；但该值只随 `ownerContacts.entries` 落盘、当前 `master.js` 匹配不使用它且界面不显示，**无可见功能/显示影响，不列为问题**（见 D 节）。 |
| 31 | `GET /api/care/due` | `src/http/routes/care.js:57-87`（当前工作树仅回环、不要求桥接 token，注释 `:20-23,57`） | `status_page.dart:60-91` | 读取 `ok/due/reason/waitMinutes`，均存在且类型一致。审计中途该路由曾要求桥接 token 导致本调用会 403，现已由协作者修复，按最终工作树判为一致。 |
| 32 | `GET /api/knowledge`、`POST /api/knowledge/{save,delete,import}` | `src/http/routes/knowledge.js:7-17`；`src/memory/knowledge.js:33,55,70-78` | `knowledge_panel.dart:101-127,171-224` | `entries[{id,scope,key,text,source,updatedAt}]`、导入/保存/删除只判 `ok`；一致。 |
| 33 | `GET /api/memory/chats`、`POST /api/memory/chats/reset` | `src/http/routes/memory.js:35-75` | `persona_page.dart:552-589,669-684` | 返回 `chats[{key,title,chatType,platform,messageCount,peopleCount,lastActiveAt}]`；页面优先读 `key/title`，存在；reset 只判 `ok`，一致。 |
| 34 | `GET /api/memory/import/status`、`POST /api/memory/import`、`POST /api/memory/import/ack` | `src/http/routes/memory.js:77-142`；`scripts/migrate/import-4.0.js:103-135,501-546` | `legacy_memory_import.dart:28-50`；`settings_page.dart:1188-1235` | `pending/plan{imported,merged,messages,notes}/idle/imported/merged/messages/notes` 与消费端一致；`ack` 只判 `ok`。 |
| 35 | `GET /api/plugins/status` | `src/http/routes/plugins.js:33`；`src/services/features/core.js:98-102` | `launcher_api.dart:1293-1297` | 客户端封装存在，但全 `lib/` 无调用点（死方法）；无字段漂移。 |
| 36 | `POST /api/settings/test-service`、`POST /api/vision/test` | `src/http/routes/settings.js:15-23`；`src/services/apiProbe.js:21-60`；`src/http/routes/vision.js:10-30` | `launcher_api.dart:1352-1375`；`settings_page.dart:620-631` | `message/sample` 在顶层，客户端读取正确；与 L-05 的 `/api/settings/test` 嵌套形状不同，故只有聊天连接测试命中 L-05。 |

## C. 问题表

> 每条均给「内核侧 / 客户端侧」双侧行号；置信度为静态证据强度。

### L-01（P2）控制器重建快照漏传 `gatewayStats`，X-01 修复在真实 UI 路径上仍未生效

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P2** / 高 |
| 位置 | 内核：`src/adapters/gateway.js:471-475`（`stats` 嵌套）；客户端：`launcher_flutter/lib/app/launcher_controller.dart:509-536`（重建快照），`launcher_flutter/lib/data/api/launcher_api.dart:86,114,200-208`，`launcher_flutter/lib/ui/pages/status_page.dart:388-389`，`launcher_flutter/lib/data/theme/theme_business_summary_service.dart:49-52` |
| 问题 | `LauncherRuntimeSnapshot.fromJson()` 已从 `gateway['stats']` 解析 `gatewayStats`；但 `_refreshStatusNow()` 用 `LauncherRuntimeSnapshot(...)` 重新组装快照时没有传入 `gatewayStats`，构造函数默认空 Map。`snapshot` 是页面与主题服务的唯一数据源，因此无论内核 `Gateway.status()` 发什么，真实运行时读到的计数恒为 0。 |
| 证据短引 | `gateway.js:474`：`stats: { ...this.stats },`；`launcher_api.dart:200-207`：`gatewayStats: <String, int>{ for (final key in const ['received','replied','sent','failed']) key: intOf(obj(gateway['stats'])[key]) }`；`launcher_controller.dart:512-536` 的新快照参数列表止于 `lastUsage: next.lastUsage`（`:535`），无 `gatewayStats`；`launcher_api.dart:86`：`this.gatewayStats = const <String, int>{}`；`status_page.dart:388`：`'本次收发  收到 ${snap.gatewayStats['received'] ?? 0} …'`。 |
| 影响 | 状态页「本次收发」四项恒为 0（失败数为 0 也不标红）；主题 `diagnostics.read` 业务摘要 `counters.{received,replied,sent,failed}` 恒为 0。即使按 X-01 修复了内核与 `fromJson`，用户看到的仍是 0。 |
| 为什么不是更高/更低 | 不是 P1：无崩溃/数据丢失，且 `fromJson` 本身已有单测；不是 P3：两处真实消费点持续显示错误数据，属于 X-01 同类核心功能失效。 |
| 修复建议 | 在 `launcher_controller.dart:512-536` 补齐 `gatewayStats: next.gatewayStats`（同时补 L-02 两字段）。更稳妥的是给 `LauncherRuntimeSnapshot` 加 `copyWith`/复用 `next`，避免以后新增字段再次漏拷。 |
| 验证方法 | 在 `launcher_flutter/test/` 新增控制器级单测：伪造 `LauncherApi.status()` 返回带 `gateways[0].stats` 的响应，调用 `controller.refreshStatus()`，断言 `controller.snapshot.gatewayStats == {'received':8,...}`，并经 `ThemeBusinessSummaryService.diagnosticsSummary()` 断言 `counters` 透传。现有 `launcher_api_test.dart:33-38` 只测 `fromJson`，不能覆盖此缺陷。Node 侧 fixture 已确认 `statusPayload()` 的 `gateways[0].stats` 含四键（与平铺字段同值）。 |

### L-02（P3）同一次快照重建还丢失 `wechatWindow` / `wechatAccountGuard`

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P3** / 高（显示偏差，影响限于状态卡片一行） |
| 位置 | 内核：`src/adapters/gateway.js:463,467`（`bridge.accountGuard/window`）；客户端：`launcher_flutter/lib/data/api/launcher_api.dart:84-85,198-199`（已解析）；`launcher_flutter/lib/app/launcher_controller.dart:512-536`（未传入）；`launcher_flutter/lib/ui/pages/status_page.dart:276` |
| 问题 | `fromJson` 已读 `bridge['window']` 与 `bridge['accountGuard']`，控制器重建快照时漏掉这两个字段，回落默认值 `''`/`false`，状态页永远显示「窗口 未知 · 双开守卫 已关」。 |
| 证据短引 | `gateway.js:467`：`window: online ? this.bridge.window : '',`；`:463`：`accountGuard: this.bridge.accountGuard,`；`launcher_api.dart:198-199`：`wechatWindow: '${bridge['window'] ?? ''}', wechatAccountGuard: boolOf(bridge['accountGuard'])`；`launcher_controller.dart:512-536` 无这两个命名参数；`status_page.dart:276`：`窗口 ${snap.wechatWindow.isEmpty ? '未知' : snap.wechatWindow} · 双开守卫 ${snap.wechatAccountGuard ? '已开' : '已关'}`。 |
| 影响 | 微信在线且 `accountOk` 时，状态卡仍把窗口显示为「未知」、把已开启的双开守卫显示为「已关」，误导用户判断当前微信连接是否受保护。 |
| 为什么不是更高/更低 | 只影响状态卡展示，不影响实际守卫逻辑或消息收发，故 P3；但它无回退且必然显示错误，不能算纯卫生。 |
| 修复建议 | 同 L-01：在 `_refreshStatusNow()` 中传 `wechatWindow: next.wechatWindow, wechatAccountGuard: next.wechatAccountGuard`。 |
| 验证方法 | 复用 L-01 的控制器单测，fixture 带 `bridge.window:'normal', accountGuard:true`，断言 `refreshStatus()` 后快照两字段保留；再加 `status_page` widget 断言卡片文案不再出现「窗口 未知」「双开守卫 已关」。 |

### L-03（P2）账号确认值用昵称、账号卡用目录 ID 比较：当前账号永不命中且切换被锁 15 秒

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P2** / 高 |
| 位置 | 内核/桥：`bridge/loop_mixin.py:400`（心跳 `'account': self.db.account, 'account_nick': self._self_nick`）；`src/adapters/gateway.js:176-178,458-460`（保存/回传 `account/accountNick`）；`src/services/wechat.js:241-248,116-124`（`accounts[].account` 与 `current` 均为账号目录名）；客户端：`launcher_flutter/lib/data/api/launcher_api.dart:183-185`（`verifiedWechatAccount = accountNick ?? account`）；`launcher_flutter/lib/ui/pages/bridge_page.dart:305-316`（`id = item['account']` 目录 ID）、`:323-326`（`current = id == verifiedWechatAccount`）、`:126-128`（`_waitingFor` 比较）、`:394`（`_awaitConfirmation(result.data['current'])`） |
| 问题 | 内核里同一个 `bridge` 对象有 `account`（账号目录，如 `wxid_xxx_abcd`）与 `accountNick`（微信昵称）两种不同语义。启动器只保留一个 `verifiedWechatAccount`，优先取 `accountNick`；桥接页账号卡的 `id` 是 `item['account']`（目录）并拿它与 `verifiedWechatAccount` 比较；切号后 `_waitingFor` 也被设为 `current`（目录）。只要桥接上报了非空昵称（正常登录都有），两边就永不相等。 |
| 证据短引 | `loop_mixin.py:400`：`'account': self.db.account, 'account_wxid': self.db.wxid, 'account_nick': self._self_nick, ...`；`bridge/app.py:241-245`：`_self_nick = str(info.get('nick_name') or info.get('remark') or '').strip()`；`launcher_api.dart:183-185`：`verifiedWechatAccount: verified ? '${bridge['accountNick'] ?? bridge['account'] ?? ''}'.trim() : ''`；`bridge_page.dart:308-312`：`final id = folder.isNotEmpty ? folder : ...`；`:324-325`：`final current = id.isNotEmpty && id == c.snapshot.verifiedWechatAccount && _waitingFor.isEmpty;`；`:127`：`c.snapshot.verifiedWechatAccount == _waitingFor`；`wechat.js:247-248`：`const current = matchAccountDir(accounts, wanted) ...; for (const a of accounts) a.active = a.account === current;`。 |
| 影响 | 桥接页：已连接账号的卡片不会显示「当前账号」，而显示「已选，待确认」；切号后 `_waitingFor` 无法被新心跳清除，`_switchLocked` 让整个切号/刷新入口保持禁用直到 15 秒定时器超时（`bridge_page.dart:30-42`），用户以为切换失败。 |
| 为什么不是更高/更低 | 是真实功能受阻（切号界面被锁 15 秒、状态误报），但不会导致错误切号或消息发错，故 P2 而非 P1。 |
| 修复建议 | 拆开两个语义：保留 `verifiedWechatAccountNick`（用于 `status_page.dart:276` 显示）与 `verifiedWechatAccountId`（= `bridge['account']`，用于和 `accounts[].account`/`current`/`_waitingFor` 比较）；或让 `verifiedWechatAccount` 改回目录 ID 并新增昵称字段。`_accountCard`/`_onKernelChanged` 统一比较 ID。 |
| 验证方法 | ① `LauncherRuntimeSnapshot.fromJson` fixture：`bridge:{online:true,accountOk:true,account:'wxid_abc_1234',accountNick:'鲸鲸'}`，断言 `verifiedWechatAccountId == 'wxid_abc_1234'` 且昵称单独可读；② `bridge_page` widget 测试：模拟心跳确认后卡片出现「当前账号」；切号后 `current == 'wxid_abc_1234'` 时 `_waitingFor` 立即清空，按钮无需等 15 秒。Node 侧可直接断言 `wechatAccountsPayload` 的 `current` 等于 `accounts[].account`。 |

### L-04（P2）朋友圈动态时间字段漂移：内核发 `create_time`（秒级数字），启动器读 `time`（字符串）

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P2** / 高 |
| 位置 | 内核：`src/services/moments.js:727`（读取任务写入 `create_time`）、`:165`（`loadLatest` 重放快照同样只有 `create_time`）、`:516-518`（`snapshot()` 返回 `items`）、`src/http/routes/moments.js:136-140`；客户端：`launcher_flutter/lib/ui/pages/moments_page.dart:1465-1466`（读取结果行显示 `post['time'] ?? ''`）、`launcher_flutter/lib/data/theme/theme_moments_service.dart:75-80`（`'time': text(item['time'], 120)`） |
| 问题 | 内核 `moments.snapshot()` / 读取任务 `items[]` 的时间键是 `create_time`（`Number`，Unix 秒）；启动器两处消费端都只读 `time`，既没有 `create_time` 回退，也没有秒→毫秒/格式化。结果：点「读取」后的结果卡片所有动态的作者后面都是空的「· 」；主题 `moments.list()` 返回的 `time` 恒为空字符串。 |
| 证据短引 | `moments.js:727`：`text: cleanText(x.text, 6000), create_time: Number.isFinite(Number(x.create_time)) ? Number(x.create_time) : 0,`；`theme_moments_service.dart:78`：`'time': text(item['time'], 120),`（`text()` 只接受 `String`，数字 `create_time` 也不会被接受）；`moments_page.dart:1466`：`'${post['nickname'] ?? ...} · ${post['time'] ?? ''}'`。 |
| 测试盲区 | `launcher_flutter/test/moments_page_test.dart:234` 与 `test/theme_voice_moments_service_test.dart:298,318` 的 fixture 都直接写 `'time': '刚刚'`，而不是内核真实的 `create_time`，所以测试通过但真实接口不匹配。旧 WPF 历史参考 `launcher_flutter/docs/control-audit.json` 中读取的是 `create_time`，也印证内核字段名。 |
| 影响 | 启动器「朋友圈 → 读取结果」每条动态不显示发布时间；主题 API `moments.list()` 的 `time` 永远为空，依赖时间展示的主题界面缺字段。属于显示错误但非崩溃，P2。 |
| 修复建议 | 在客户端对齐真实字段：`moments_page.dart:1466` 读取 `post['create_time']`（秒→毫秒）并按本地时间格式化，`time` 仅作旧数据回退；`theme_moments_service.dart:78` 用 `create_time` 生成有界字符串（例如本地格式化时间或统一 ISO 字符串），仍保留 `time` 回退。若决定改内核而不是客户端，则应在 `moments.js:727`/`:165` 同时输出向后兼容的 `time` 字段并更新 WPF/测试，但这会触碰更多消费者，优先改客户端两处。 |
| 验证方法 | 用 `moments.js` 真实字段形状写 Dart 单测/fixture：`items:[{id,nickname,text,create_time:1766400000,...}]`，断言 `ThemeMomentsService.list()` 的结果 `time` 非空且不是裸数字；`moments_page` widget 测试断言渲染出格式化时间。现有两处 fixture 同时改为 `create_time` 防止回归漏检。 |

### L-05（P3）`/api/settings/test` 成功响应把 `sample` 嵌在 `probe`，设置页按顶层字段读并把 Map 当文案

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P3** / 高（展示瑕疵，仅聊天连接测试成功时触发） |
| 位置 | 内核：`src/http/routes/settings.js:46-58`；`src/llm/client.js:1032-1058`；客户端：`launcher_flutter/lib/data/api/launcher_api.dart:1340-1350`；`launcher_flutter/lib/ui/pages/settings_page.dart:620-630` |
| 问题 | 内核成功路径返回 `{ ok: true, probe }`，其中 `probe` 才是 `{ provider, model, ms, sample: '咕噜', ... }`；失败路径才在顶层额外放 `error`。设置页把所有测试路径统一读成 `result['message'] ?? result['probe'] ?? '接口调用成功'` 与 `result['sample']`：聊天测试成功时 `message` 不存在，`probe` 被字符串化成 Dart Map 文本（形如 `{provider: deepseek, ..., sample: 咕噜}`）显示，顶层 `sample` 永远不存在。 |
| 证据短引 | `routes/settings.js:58`：`return json(res, 200, { ok: true, probe });`；`client.js:1050`：`return { ...base, ok: true, ms: ..., sample: String(sample).slice(0, 60) };`；`settings_page.dart:629-630`：`setState(() => _status = '${result['message'] ?? result['probe'] ?? '接口调用成功'} ${result['sample'] ?? ''}');`。 |
| 影响 | 「测试连接」成功后状态栏显示一段带花括号的原始 Map，而不是「模型回复：咕噜」之类的可读文案；不影响功能。P3。 |
| 修复建议 | 设置页解析时先取 `final probe = result['probe'] is Map ? result['probe'] as Map : const {};`，再读 `result['message'] ?? probe['message'] ?? '接口调用成功'` 与 `result['sample'] ?? probe['sample']`；或在路由层把 `probe.message/probe.sample` 提升到顶层并保留 `probe` 兼容旧消费者。 |
| 验证方法 | 用 `MockClient`/fixture 返回 `{ok:true, probe:{ok:true, provider:'deepseek', ms:12, sample:'咕噜'}}`，断言设置页状态文案为「接口调用成功 咕噜」且不含 `{provider:`；同时覆盖失败样本 `{ok:false,error:'...',probe:{...}}` 保持原有错误文案。 |

### L-06（P3）`/api/persona` 摘要不返回 `emojiChance`，主题人设编辑器却把它当作可读可写字段

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P3** / 高（只影响可执行主题使用 `persona.get` 的字段完整性） |
| 位置 | 内核：`src/persona/store.js:268-292`（`summary()` 返回 21 个键，无 `emojiChance`；`emojiChance` 存于 `config.chat.emojiChance`，见 `store.js:40,168`）；`src/services/persona.js:47`（写路径接受 `emojiChance`）；`src/http/routes/persona.js:13-17`；客户端：`launcher_flutter/lib/data/theme/theme_persona_editor_service.dart:21-29`（`numberRanges` 含 `emojiChance`）、`:78-96`（`get()` 只投影 `raw[key]` 存在的字段）；原生页正确来源：`launcher_flutter/lib/ui/pages/persona_page.dart:205-207`（读 `persona['emojiChance'] ?? chatConfig['emojiChance']`） |
| 问题 | `summary()` 只输出 `emoji`（档位字符串），不输出钳制在 0–1 的 `emojiChance`；原生人设页从 `/api/config` 的 `config.chat.emojiChance` 补读，但 `ThemePersonaEditorService._read()` 只请求 `/api/persona`，`get()` 的 `for (final key in numberRanges.keys) if (raw[key] is num...)` 对 `emojiChance` 永不成立，字段被静默省略。主题按编辑器契约读 `emojiChance` 只能得到 `undefined`/空；若主题回写该字段还可能与用户原设置不一致。 |
| 证据短引 | `store.js:268-292` 的 `summary()` 键列表不含 `emojiChance`（Node fixture 已确认：`Object.keys(summary)` 无该键）；`theme_persona_editor_service.dart:28`：`'emojiChance': [0, 1]`；`:86-95` 只对 `raw[key] is String/num` 的键投影；`persona_page.dart:205-207`：`persona['emojiChance'] ?? chatConfig['emojiChance'] ?? 0`。 |
| 影响 | 主题无法读取当前「表情/颜文字使用比例」；原生页面不受影响（有 `/api/config` 回退）。P3。 |
| 修复建议 | 首选在 `personaStore.summary()` 增加 `emojiChance: Number(config.chat.emojiChance) || 0`（与原生页的回退口径一致，注意 `emoji` 档位为「关」时真实有效概率为 0，见 `persona/expression.js:31-40`）；或让 `ThemePersonaEditorService` 同时请求 `/api/config` 并按原生页逻辑合并 `chat.emojiChance`。同步补 summary 的字段测试。 |
| 验证方法 | Node fixture 断言 `personaStore.summary(cfg).emojiChance` 存在且等于 `cfg.chat.emojiChance`；Dart 测试给 `/api/persona` 返回真实 `summary` 形状（含 `emojiChance`）断言 `ThemePersonaEditorService.get()` 包含该字段；若选客户端方案则 mock 两个端点并断言合并结果。 |

### L-07（P3）提醒列表把 `dueAt` 毫秒时间戳原样显示为提醒时间

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P3** / 高（纯显示；不影响取消/状态等其余字段） |
| 位置 | 内核：`src/services/reminderService.js:190-205`（item 只有 `dueAt`，无 `time`）、`:543-548`（`list()` 投影的键集合无 `time`）；路由 `src/http/routes/reminders.js:42-51`；客户端：`launcher_flutter/lib/ui/pages/reminders_page.dart:517-519` |
| 问题 | 页面用 `item['time'] ?? item['dueAt'] ?? ''` 作为列表第一行大号时间文本。内核从不发送 `time`，于是永远取 `dueAt`（`add()` 存的是 `Date.getTime()` 毫秒整数），直接字符串插值成 `1766…` 这样的裸毫秒数，没有本地时间格式化。 |
| 证据短引 | `reminderService.js:197`：`dueAt,`，`:545-547` 返回 `id,wxid,name,chatType,text,dueAt,status,attempts,error,createdAt,finishedAt`；`reminders_page.dart:518`：`'${item['time'] ?? item['dueAt'] ?? ''}'`。 |
| 影响 | 每条提醒的「时间」位置显示 13 位毫秒数，用户无法一眼看出何时提醒；目标/正文/状态/取消按钮仍正常。P3。 |
| 修复建议 | 在 `reminders_page.dart:518` 把 `dueAt` 转为本地时间字符串（`DateTime.fromMillisecondsSinceEpoch(dueAt).toLocal()` 格式化），保留 `time` 作为旧/替换字段优先；或在 `reminderService.list()` 增加展示用 `time` 字符串。前者不动内核契约，优先。 |
| 验证方法 | `reminders_page` widget 测试用真实 API 形状 `{'dueAt': 1766400000000, ...}` 断言列表显示格式化时间（例如 `2025-12-22 16:00`）且不含 `1766400000000` 裸串；Node 侧 fixture 可断言 `ReminderService.list()` 不返回 `time`。 |

### L-08（P3）`moments.result` 的 `unconfirmed` 终态未纳入等待循环，提示被拖延 120 秒并误报超时

| 项 | 内容 |
|---|---|
| 级别 / 置信度 | **P3** / 高（诊断/提示错误；不会自动重试、不会伪造成功） |
| 位置 | 内核：`src/services/moments.js:525-531`（`executing` 超时置 `unconfirmed`）、`:714-716`（桥接回 `performed:true` 或 `executing` 置 `unconfirmed` 并写入「请在微信中确认，不要重复点击」错误）、`:753`（`result()` 返回 `{ok,id,status,error,items}`）；客户端：`launcher_flutter/lib/app/launcher_moments_operations.dart:159-179`（只把 `error/failed/cancelled` 当终态，`:173` 只认 `done` 或 `snapshot`） |
| 问题 | 对 `interact()`（点赞/评论/回复）而言，`waitResult()` 每 500ms 轮询；若内核返回终态 `status:'unconfirmed'` 且带 `error`，客户端既不把它当失败终态也不当成功，继续循环 240 次（约 120 秒），最后抛出「操作超时，请确认桥接在线」，丢掉内核真正的原因与「不要重复操作」的提醒。 |
| 证据短引 | `moments.js:715-716`：`job.status = body.performed === true || job.status === 'executing' ? 'unconfirmed' : 'failed'; job.error = body.performed === true ? '已执行界面操作，未核验微信服务器结果，请在微信中确认；不要重复点击。' : ...`；`launcher_moments_operations.dart:169-172`：`if (const ['error','failed','cancelled'].contains(result.data['status'])) { throw LauncherApiException('${result.data['error']}'); }`；`:173-178` 仅 `done` 或 `snapshot is Map` 返回，否则循环到 `:179` 超时。 |
| 影响 | 一次已开始但未核验的互动，界面会空白转圈两分钟，随后给出「桥接在线？」的误导性错误；内核明确写好的「结果待确认，不要重复点击」提示被吞。用户可能因超时文案误以为没执行而重试（重复评论/点赞风险）。不自动重试，故 P3（若产品把未确认提示的即时展示视为关键，可上调 P2）。 |
| 修复建议 | 在 `waitResult()` 把 `unconfirmed` 视为终态：遇到时立即抛出 `LauncherApiException(result.data['error'] ?? '操作结果待确认，请在微信中核实，不要重复操作')`；最好把 `unconfirmed` 与 `failed/cancelled/error` 分开处理，界面可提示“去微信确认”。 |
| 验证方法 | Dart 单测伪造 API：`/api/moments/action` 返回 `{ok:true,id:'j1'}`，`/api/moments/result` 返回 `{ok:true,id:'j1',status:'unconfirmed',error:'已执行界面操作，未核验微信服务器结果，请在微信中确认；不要重复点击。'}`；断言 `interact()` 首次结果即抛错、文案包含内核 error、且轮询次数为 1（不是 240）。 |

## D. 已核对但不构成问题的项（防误报）

1. **X-01 的内核/解码层**：`src/adapters/gateway.js:471-475` 已同时输出平铺字段与嵌套 `stats`；`launcher_api.dart:200-207` 读嵌套 `stats`；Node fixture（`statusPayload()` 桩）确认 `gateways[0].stats={received,replied,sent,failed,lastMessageAt,lastError}` 与平铺值一致。本报告只指出控制器重拷贝丢字段（L-01），不重复 X-01。
2. **`/api/care/due` 鉴权**：当前工作树的 `src/http/routes/care.js:20-23,57-58` 明确把只读 `GET /api/care/due` 豁免桥接 token（仅回环），与 `status_page.dart:76` 的无 token 调用一致；审计中途曾出现的 403 风险已由协作者修复，**不计入问题**。`/api/care`、`/api/care/sent` 仍需桥接 token，启动器不调用它们。
3. **`/api/wechat/contacts` 的 `wechatId`**：`launcher_api.contacts()` 未带 `includeWechatId=1`，所以 `persona_page.dart:627` 从 `contact['wechatId']` 取到的恒为空并写入 `ownerContacts.entries`；该字段当前无 UI 展示，`src/core/master.js:60-75` 的主人文匹配只用 `wxid/names`，`masterWarnings` 也不读它 → 仅存量字段缺失，无显示/功能影响，记录为已知待确认项，不定级。
4. **`features` 字段**：`features.list()` 是数组而非对象；`phone_features.dart:224-229` 与 `plugins_page.dart:185-190` 均按 `any(key && value==true)` 消费，与 `infra/features.js:252-272` 匹配。
5. **`/api/moments/settings`、`/api/moments/publish-settings` 的扁平/嵌套两种形状**：客户端均有 `result['settings'] is Map ? … : result` 回退，匹配路由的 `{ok:true, ...out.settings}` / `{ok:true, ...out.publish, ...out.status}`。
6. **`/api/stickers/status`**：`enabled/mode/fallback/ensureSend/demandChance/dir/configuredDir/collectReceived/testChat/maintenance{phase,done,total}/pending/emotions[]` 在 `stickerService.js:501-592,624-632` 与 `meanings.settings()` 中均存在；`stickers_page.dart` 对这些键按原类型读取、对缺失有 `??` 默认值，未发现同类漂移（但只做了顶层+关键子字段核对，未声称全字段覆盖）。
7. **`/api/diary`、`/api/reminders/create`、`/api/moments/publish-folder`、`/api/persona/preset*`**：被消费的 `status/message`、`item{id,dueAt,status}`、`dir`、`ok/error/preset` 字段均与生产者一致。
8. **`/api/settings` 的 `vision.*`、`voice.*`、`search.*` 与 `windows-settings.json` schema**：schema 的 `interface.readPath`（如 `vision.provider/baseUrl/model/keyMasked`）均能在 `getSettings()` 的 `vision.status()`/`followStatus()` 输出中找到对应路径；`api.chat` 的 `deepseek.*` 属 `config-patch`，由 `/api/config` 的 `config.deepseek.*` 读取（`config.js:140-152`），不是 `/api/settings` 字段。

## E. 未核清单（如实声明）

1. **未运行 Flutter**：没有执行 `flutter analyze`、`flutter test`、真机/桌面启动器；所有启动器结论均为静态阅读 + Node fixture 对内核形状的验证。Dart 侧行号基于当前工作树；实际渲染/交互需按 C 节验证方法补测试。
2. **只做了顶层/关键子字段核对的接口**：
   - `POST /api/stickers/packs/{catalog,list,preview,install,enable,uninstall,rebuild,export}`：核对了 `items/manifest/images/rebuilt/sha256` 的顶层消费；`manifest` 的全部必填字段、`export` 的 `filename/data`、安装/重建错误文案与对话框分支未逐项走完。
   - `GET /api/stickers/status`：核对了顶层消费键与 `emotions[].items[].{id,name,path,version,hash,metadata}` 的关键键；未逐个核对 `metadata` 的所有子字段（`emotion,intent,tone,action,useWhen,avoidWhen,keywords,intensity,enabled,source,visibleText` 等）在各页面的读写闭环。
   - `POST /api/stickers/{meaning,recognize,match}` 与 `upload/delete/category/import-presets/rescan/test`：核对了 `metadata/items/uploaded[].name/ok` 的主路径；`normalize()` 的具体字段清洗、二进制校验错误码、`match` 分数展示边界未逐项核对。
   - `GET /api/stickers/image`：只确认 URL 查询参数名 `emotion/name` 与内核一致；各调用点（相册缩略图、匹配候选、资源包图片 `pack:` 前缀）的编码/版本参数未逐个核对。
3. **未做完整字段级核对的接口/变体**：
   - `/api/config`、`/api/config/reset`、`/api/config/clear-secrets`：正常路径与被设置页/桥接页/提醒页/人设页/主题服务消费的键已核对；`reset` 的 `unknown`、`clearSecrets` 的 `cleared` 等边角分支、以及 `/api/config` 的 `settingsFile` 未使用字段只做了存在性确认。
   - `/api/settings/test-service`、`/api/vision/test`：核对了成功/失败顶层 `message/sample/error` 的消费方式；`voice` 上传 2 MiB/格式失败分支的详细错误体未逐项核对。
   - `/api/moments/read|action` 的桥接回执子字段（`items` 各项、`performed`、`commentAllowed` 等）只核对了启动器实际读取的 `status/error/items/snapshot`；自动评论 `status.log`、`remaining/nextEligibleAt` 等未消费字段未展开。
   - `/api/moments/comments/{check,generate,reply,ignore}`：只核对了 `ok` 判定与 `snapshot` 投影；错误分支 `fail()` 的 HTTP 状态与文案由路由 `json(res,200,runtime.momentComments.command(...))` 抛出后如何被 `json` 捕获未核对（本轮未跟踪 `src/http/util.js` 的异常包装）。
   - `/api/wechat/accounts/refresh` 的失败子分支（30s 超时、桥接脚本缺失、Linux 分支）只核对了响应键 `refreshed/error`，未逐项验证。
   - `/api/wechat/contacts` 的 `q/type/refreshStatus/includeWechatId` 变体：只核对了默认调用与 `includeWechatId` 的条件输出；白名单选择器对 `wxid=='*'` 等特殊项的处理未核对。
   - `/api/persona/presets` 的用户/市场/内置三类条目的扩展字段（`chars`、`order`、`updatedAt`、`file` 等）未消费部分未逐项核对；`/api/persona/preset` 的 `GET` 预览路径（启动器未直接调用）未核对。
   - `/api/memory/import/notice`（启动器是否/如何消费未跟踪）、`/api/memory/groups*`、`/api/plugins/status`（无调用点）只做了存在性确认，未做字段级审计。
   - `/api/knowledge/import` 的返回 `documentId/chunks` 客户端未读；只核对 `ok`。
4. **未审计的客户端层**：
   - `lib/platform/launcher_platform.dart` 的 `localRead/localWrite` 离线本地配置实现（Dart 侧自造 `/api/config`、`/api/settings`、`/api/stickers/status`、`/api/wechat/accounts` 响应）**未与内核在线形状逐一对比**；`localConfiguration('/api/stickers/status')`、`localConfiguration('/api/wechat/accounts')` 的离线字段一致性是独立缺口。
   - `lib/platform/phone_kernel_request.dart` 的手机请求白名单/转发只确认了无字段读取；其请求参数过滤与本地 IPC 响应包装未逐项核对。
   - `lib/platform/desktop_pipe_client.dart`、`unix_socket_client.dart` 的传输层只确认不影响 JSON 字段（本轮未核对）。
   - 可执行主题 JS/HTML 实际调用 `persona.get/moments.list/stickers.list/reminders.list/bridge.getStatus` 时的运行时取值未在真实主题中运行验证；只核对了 Dart 侧 `theme_*_service.dart` 投影。
   - `theme_bridge.dart` 中 `settings.get/settings.update` 走 `call(request)` 的宿主实现不在本轮 `/api` 字段范围，未追踪。
5. **未运行的验证**：未跑 `node scripts/check-layers.js`、`node scripts/release-check.js`、`node scripts/privacy-scan.js .`（本任务只读文档，未改代码，但如实说明未跑）；未跑任何 Flutter 测试；Node fixture 仅覆盖 `statusPayload()` 与 `personaStore.summary()`，未启动真实内核/桥接。

## F. 建议的契约测试清单（供后续修复配测）

| 对应问题 | 测试位置 | 断言要点 |
|---|---|---|
| L-01 / L-02 | `launcher_flutter/test/launcher_lifecycle_test.dart`（或新控制器测试） | 假 `LauncherApi.status()` 返回带 `gateways[0].stats`、`bridge.window/accountGuard` 的响应；`refreshStatus()` 后快照保留 `gatewayStats/wechatWindow/wechatAccountGuard`；`ThemeBusinessSummaryService.diagnosticsSummary()` 的 `counters` 非零。 |
| L-03 | `launcher_flutter/test/launcher_api_test.dart` + `bridge_phone_test.dart` | `fromJson` 用真实 `bridge.account` 目录与 `accountNick` 昵称区分；断言账号 ID 与昵称各自正确；`bridge_page` 在 `current==accountId` 时显示「当前账号」并立即清 `_waitingFor`。 |
| L-04 | `moments_page_test.dart`、`theme_voice_moments_service_test.dart` | 把 fixture 从 `'time':'刚刚'` 改为真实内核形状 `create_time:<秒>`；断言页面显示格式化本地时间、主题 `list()` 的 `time` 非空且不是裸数字。 |
| L-05 | `settings_behavior_test.dart`（或设置页 widget 测试） | Mock `/api/settings/test` 返回 `{ok:true,probe:{ok:true,sample:'咕噜',...}}`，断言状态文案可读且不含 `{provider:`；失败样本仍走错误分支。 |
| L-06 | Node：`tests/persona*.test.js`；Dart：`theme_other_business_services_test.dart` | `personaStore.summary(cfg)` 含 `emojiChance`（= `config.chat.emojiChance`）；`ThemePersonaEditorService.get()` 对真实 summary 形状返回该字段。若客户端合并 `/api/config`，则 mock 两接口断言合并值。 |
| L-07 | `reminders_page_test.dart` | fixture 使用 `{dueAt: 1766400000000, ...}`（无 `time`）；断言 UI 显示格式化时间，不出现 13 位裸毫秒串。 |
| L-08 | 新增 `launcher_moments_operations` 单测（或在 `moments_page_test.dart`） | `/api/moments/result` 返回 `status:'unconfirmed'` 且带内核 error；断言 `interact()` 立即抛出包含该 error 的异常、只请求一次 result、不会 240 次轮询后报「桥接在线」。 |
| 通用跨端护栏 | Node 侧 `tests/` 新增契约 fixture + Dart `fromJson`/投影测试 | 对 `/api/status`、`/api/moments/latest`、`/api/reminders`、`/api/persona` 的真实响应样本做「键集合快照」测试：内核发送键与启动器读取键集合有差异时红。（可防止下一次重命名/新增字段漂移。） |

---

**一句话总结**：X-01 的「内核发平铺、前端读嵌套」已在两端修好，但启动器控制器复制快照时仍漏掉 `gatewayStats`（及 `wechatWindow/wechatAccountGuard`），所以用户侧计数还是 0；另外两个真实的 P2 是桥接账号确认值拿昵称和目录 ID 比较（L-03）以及朋友圈时间读错键（L-04）。其余为显示/诊断级 P3，均已在问题表给出双侧行号与可落地验证方法。
