# 跨进程接口契约审计（桥接 / 启动器 / 远程控制台 ↔ 内核）

> 审计对象：`whale_gril` 分支 `main`，HEAD `f2fa0a3c`（2026-12-22），工作树仅含本批 `docs/audit/` 新增文件。
> 方法：只读代码阅读 + 纯内存探测脚本（临时目录，不入库、不写仓库数据）。原定由 `指挥`（DeepSeek-V4.1-Flash）执行，因模型服务连续返回 `RATE_LIMIT 429` 无法完成，由 lead 原地补做（task-2 已改派 lead）。
> 约定：**静态**＝只读代码确认；标「待验证」的为需要真机/实跑才能定论的事项。未修改任何源码、配置、测试或 git 状态。

## A. 进程、入口与传输骨架

| 进程 | 入口 | 与谁通信 | 传输 | 鉴权/边界 |
|---|---|---|---|---|
| Node 内核（HTTP 模式） | `server.js` `startServer`（`server.js:67-217`） | 启动器、桥接、远程控制台、外部网关 | HTTP/1.1，默认 `127.0.0.1:8787`，可回退随机本机端口（`server.js:185-216`） | `checkRequest`（`src/http/security.js:91-130`）：`/api/*` 仅回环或 `allowRemote + x-bot-token`；带 `Origin` 的写请求校验同源，`/api/` 写必须是 JSON；桥接专用路由另验 `x-bot-token` |
| Node 内核（桌面 IPC） | `server.js` `--desktop-pipe`/`--desktop-ipc`，`desktopIpc`（`server.js:67-69,174-180,201-207`） | Windows 命名管道 `\\.\pipe\whale-<32hex>`；Linux/macOS Unix socket `<private>/kernel.sock` | 仍是 HTTP/1.1 语义，只是 `server.listen(path)`；每连接 `Connection: close`；不写 `server-port.txt` | 每次请求 `x-whale-desktop-key`（64hex）与启动时 `WHALE_DESKTOP_KEY` 恒定时间比较（`src/infra/localIpc.js:16-34,55-62`）；Windows 由 `bridge/desktop_pipe_acl.py` 收紧 DACL（`:36-53`）；Unix `chmod 0600` 且目录 0700 同用户 |
| Python 微信桥（Windows） | `bridge/__main__.py` → `bridge/app.py`、`receiver_mixin/loop_mixin/sender_mixin/...` | 内核；微信客户端 | `ThreadLocalHTTP`：桌面管道优先（`bridge/desktop_pipe.py`），否则线程局部 `requests.Session`（`bridge/http_client.py:19-47`）；`bot_url` 默认 `http://127.0.0.1:<port>/webhook/wechat`（`bridge/config.py:94-105`） | 业务请求统一带 `x-whale-bridge: 1` 与 `x-bot-token`（`bridge/receiver_mixin.py:1016-1018`、`bridge/loop_mixin.py:43,405-407`、`bridge/runtime_kernel_api.py:13-15`）；管道连接先核对服务端 PID（`bridge/desktop_pipe.py:23-25,148-165`；Flutter 侧 `desktop_pipe_client.dart:1090-1142`） |
| Python 微信桥（Linux） | `bridge_linux/daemon.py`，由 `bridge_linux/supervisor.py` 以 `--daemon --supervised` 启动 | 内核（localhost HTTP） | 读 `server-port.txt`，走 localhost HTTP | webhook 必须带非空 inboundToken（`bridge_linux/daemon.py:1245-1247`） |
| Flutter 启动器 | `launcher_flutter/lib/data/api/launcher_api.dart`（`LauncherApi`）、`desktop_pipe_client.dart` | 内核；Linux 经 supervisor 控制 socket | 桌面 IPC 优先（Windows 管道 / Linux `kernel.sock`），否则 HTTP | 管道每请求带 `X-Whale-Desktop-Key`（`desktop_pipe_client.dart:646-647`）；先以 `/api/status` 的 `pid` 校验对端（`launcher_api.dart:917-935`）；HTTP 不带 token，依赖内核回环放行（`launcher_api.dart:881-887`） |
| Linux Supervisor | `bridge_linux/supervisor.py`、`runtime_control.py` | Flutter ↔ supervisor；supervisor 管 Node/Python | Unix 控制 socket（0600）+ 一行 JSON 请求/响应 | 控制 token 文件 0600、64hex（`runtime_control.py:308-323`）；`kernel-endpoint` 仅认证连接且 `WHALE_DESKTOP_IPC=1` 时返回 `{path,key,pid}`（`supervisor.py:885-892`） |
| 手机远程控制台 | `tools/remote-console/server.js` | 手机浏览器；本机内核或经启动器代理 | 独立端口 HTTP，默认 `127.0.0.1:8790`，`WHALE_CONSOLE_HOST=0.0.0.0` 才对外（`server.js:13-15,1267-1283`） | 每请求 `Authorization: Bearer <48hex 配对密钥>` + `sameSite`（`server.js:180-183,1209-1216`；`desktop-proxy.js:13-22`）；只认 `/console/*` 白名单端点；往内核只允许 `launcher-control.js:22-40,49-84` 白名单路径 |

## B. 跨进程协议表

### B1. 微信桥 → 内核：webhook 入站与回复（Windows，完整链路）

| 项 | 证据 | 契约 |
|---|---|---|
| 请求 | `bridge/receiver_mixin.py:998-1023` | `POST <bot_url>`，`headers: x-whale-bridge: 1, x-bot-token`；`timeout=(10, None)`（仅连接超时 10s，读不设上限） |
| 载荷（桥接填充） | `receiver_mixin.py:998-1014,1000-1013` | `chat_id, chat_type(group/private), user_id, senderId, sender_id, senderName, nickname, text, msg_id, at_me, mentioned_names, self_names, chat_title, content_source, reply_body(群引用), reply_to_user_id, reply_to_bot, reply_to_name, diagnosticFlowId, pat` |
| 内核归一化 | `src/adapters/gateway.js:38-79` | 读取同名/别名（`chat_id|chatId|...`、`sender_id|user_id|...`、`at_me|atMe|...`、`pat|pat_event` 等），输出 `msg{platform,chatId,chatType,senderId,senderName,text,contentSource,atMe,replyToBot,replyBody(群),replyToName,replyToUserId,mentionedNames,selfNames,msgId,chatTitle,noReply,pat}` |
| 内核路由与鉴权 | `src/http/routes/bridge.js:20-50`；`gateway.js:211-223` | `POST /webhook/{platform}`：先 `verifyToken`（header `x-bot-token|x-bot-signature`、query `token`、body `token|verify_token|signature` 任一相等）→ 403；平台不存在 404；`gateway.options.enabled=false` 返回 `{ok:true,skipped:"adapter_disabled"}`；本地桥接由 `x-whale-bridge: 1` 或 `body.local` 判定 |
| 内核处理 | `gateway.js:225-267` | 用 `chat.handle(...)`；每轮 `AbortController`，`turnTimeoutMs` 默认 120000、上限 600000、0 不限（`:123-128,246-256`）；同会话由 Bot 串行 |
| 响应（内核 → 桥接） | `gateway.js:278-330`；`receiver_mixin.py:1031-1056,1058-1085` | 桥接只认 `ok===true`，再读 `skipped, action, reply, bubbles, mention, pat, patId, stickerOnly, sticker, mock, reason`；`action!=="reply"` 且无 `pat` 时仅记 no-reply 日志 |
| 桥接回执 | `receiver_mixin.py:1060-1063`；`sender_mixin.py:591-616` | 拍到/拍失败都 `POST /api/pat/ack {chatId,patId,ok,reason≤60}` → 路由仅 loopback+桥接 token（`src/http/routes/pat.js:25-43`）→ `pat.ack@1`（`src/services/features/pat.js:8-13`；schema `reason.maxLength=60`） |

### B2. 桥接轮询 / 领取 / 回执类接口（内核为服务端，桥接为客户端）

| 能力 | 内核路由与能力实现（file:line） | 桥接调用点 | 字段核对 |
|---|---|---|---|
| 桥接心跳 | `POST /api/bridge/heartbeat`（`src/http/routes/bridge.js:8-17`）；`Gateway.heartbeat`（`gateway.js:168-194`）；`Gateway.status().bridge`（`:441-473`）；`bridgeStatus()` 45s 在线阈值（`:201-209`） | `bridge/loop_mixin.py:398-408`；Linux `daemon.py:336` | 桥接发 `platform,uia,rest,listener,ffmpeg,account,account_wxid,account_nick,account_ok,account_why,account_guard,window,wechat_pid,bridge_elevated,listener_metrics,inbox_metrics`；内核按同名 snake_case 读取并转成 camelCase 存储，**一致**；响应 `{ok,online,serverTime}`，桥接只读 `contactsRefresh` |
| 联系人同步 | `POST /api/wechat/contacts/sync`（`src/http/routes/wechat.js:103-120`）验 bridge token（不要求显式 loopback，公共闸已限回环或远程 token）；`contacts.sync@1` | `bridge/loop_mixin.py:493-518`；Linux `daemon.py:656` | `body{account,items,at,complete}`，返回 `{ok:true,...out(count/account)}`，桥接只看 HTTP 200，**一致** |
| 提醒领取/回执 | `GET /api/reminders/due`、`POST /api/reminders/ack`、`/permission` 均在 `BRIDGE_ONLY`（`src/http/routes/reminders.js:22-34`）；`reminders.due@1` 返回 `{items,nextDueAt,now}`（`services/features/reminders.js:76-80`）；ack 收 `{id,ok,error,uncertain}`（`:83-87`）→ `ReminderService.ack`（`services/reminderService.js:457-466`） | `bridge/reminder_watch.py:160-171,205-288` | 桥接发 `{id,ok,error[,uncertain:true]}`；读 `items[].{id,text,wxid,name,chatType,atName,delivery,coverId,coverArtifact,coverSha256,coverSize,plugin*}` 与 `nextDueAt`。回执最多 3 次簿记重试；`uncertain` 由服务端围栏禁止重发。**一致** |
| 群聊冷场开场 | `POST /api/wechat/group-idle/prepare`（`routes/care.js:20-34`）、`/claim`（`:35-45`）；`POST /api/care/sent`（`:91-111`，幂等键 `care:<id>`） | `bridge/group_idle.py:42-44,65,81-86` | prepare 发 `{activities}` 收 `{due,reason,target,ticket,text}`；claim 发 `{ticket,activity}` 收 `{ok,allowed}`；sent 发 `{id:'group-idle:'+ticket,chat,text,group:true}` 收 `{ok}`。**一致** |
| 主动搭话 | `GET /api/care/due`（`:48-77`）、`GET /api/care?chat=`（`:80-89`）、`POST /api/care/sent`（`:91-111`）**仅回环，不验桥接 token** | `bridge/loop_mixin.py:50,75,105` | 查询参数 `last,sentToday,active`；回执 `{id,chat,text,group}`；`/api/care` 返回 `{text,...}`。**字段一致；鉴权强度与 group-idle 不对称**（见 X-04） |
| 表情包队列 | 路由模式 `^/api/stickers`（`src/http/routes/stickers.js:39-57`），`BRIDGE_ONLY` 五个端点验 token（`:29,52-56`）；`pending/claim/cancel/ack/gate`（`:275-312,59-64`）→ `features/stickers.js:22-46` → `StickerService`（`src/services/stickerService.js:426-500`） | `bridge/sticker_mixin.py:50-58,192-228,230-251,253-267` | gate 读 `{ok,enabled,generation,jobs[{id,status,generation}]}`；claim 发 `{id}` 收 `{ok:true,item{id,generation,status:'sending',chat,chatUsername,path}}`；ack 发 `{id,status,error}`（终态 confirmed/failed/unconfirmed 等由 `TERMINAL` 校验）；cancel 发 `{id,generation,chatUsername}` 收 `item.status==='cancelled'`。**一致**；claim/ack 的 404/409 错误由服务抛出、路由按 `statusCode` 返回，桥接对 ack 的 200/404/409 都停止重试（`:220`） |
| 朋友圈任务 | `POST /api/moments/{claim,permission,complete,publish-gate}`（`src/http/routes/moments.js:130-135,153-172`）均 `bridge()`=回环+token；`features/moments.js:128-144` | `bridge/moments.py:324-325,343-344,358,391-393,419-420` | claim 发 `{account}` 收 `{ok:true,job|null}`，job 字段 `{id,action,query,...}`；permission 发 `{id,account}` 收 `{ok,allowed,status}`；complete 发 `{id,account,items,status,error,performed,publishStatus}`；publish-gate 发 `{id,account}` 收 `{allowed}`。字段与 `services/moments.js:688-720` / `momentsPublisher.complete` **一致** |
| 发言许可 | `POST /api/wechat/send-permission`（`routes/wechat.js:23-40`）：回环 + bridge token；读 `{chatId,name}` 返回 `{ok,allowed,reason}` | `bridge/sender_mixin.py:462-465` | **一致**（reason 取值 `not_whitelisted/unresolved_chat/...`，桥接按已知键映射中文，未知一律显示「已静音」） |
| 视觉识别 | `POST /api/vision`（`routes/vision.js:30`） | `bridge/receiver_mixin.py:669` 发 `{image,mime,prompt}` | 未逐字段核对，列入下批 |

### B3. 启动器 ↔ 内核（桌面 IPC 与 HTTP 回退）

| 项 | 证据 | 契约 |
|---|---|---|
| 端点生成 | `desktop_endpoint.dart:53-83`；`localIpc.js:16-34`；`server.js:201-207` | Windows：`\\.\pipe\whale-<32hex>`；macOS/Linux：私有目录 `kernel.sock`（≤103 字节）；key 为 64hex；内核启动时从环境读取并立即删除 `WHALE_DESKTOP_PIPE/KEY`，防止进入插件子进程（`server.js:69-75`） |
| 客户端握手 | `desktop_pipe_client.dart:646-647,1090-1142`；`server.js:174-180`；`localIpc.js:55-62` | 客户端以 `pid` 核对服务端进程；每个请求带 `X-Whale-Desktop-Key` 与 `Connection: close`；内核先 `authorize` 再进 `handler`，并删掉该请求头避免透传 |
| Linux supervisor 会话 | `linux_runtime_client.dart:204-283`；`supervisor.py:885-892`；`runtime_control.py:308-323,343-388` | Flutter 读 `runtime.token`（64hex），向控制 socket 发一行 `{version:1,token,action,payload}`；响应 `{ok:true,data}` 或 `{ok:false,error:{code,message}}`；`kernel-endpoint` 返回 `{path,key,pid}`，Flutter 以 `DesktopEndpoint.validUnixPath` 等复验后当作 IPC 端点 |
| 启动器 HTTP 回退 | `launcher_api.dart:225-231,850-915` | `127.0.0.1:8787` 时强制直连（不经代理）；请求头仅 `Accept` 与写时的 `Content-Type: application/json; charset=utf-8`，**不带 `x-bot-token`**；出现 `Timeout/Socket/Client/FileSystem` 异常时进入 `_afterTransportFailure` 区分离线本地存储或重连 |
| 状态读取 | `GET /api/status`（`routes/status.js:9` → `services/status.js:64-107`）；`_ensureIpcVerified`/`_verifyIpcStatusPid`（`launcher_api.dart:973-1038`） | 启动器解析 `ok,nodeUp,nodeReady,externalNode,ownedNode,pid,port,probe,wechat,gateways[platform=wechat].bridge.{online,accountOk,accountWhy,accountNick,account,uia,listener,wechatPid,window,accountGuard,lastSeenSec,stats},budget.lastUsage,...`（`launcher_api.dart:134-210`） |
| 配置/设置/记忆/表情包/朋友圈管理 | 启动器 `launcher_api.dart:1222-1411` 直调 `/api/config`、`/api/settings`、`/api/persona*`、`/api/memory/*`、`/api/wechat/*`、`/api/stickers/*`、`/api/moments/*` | 绝大部分为**启动器专用本机路由**，字段级核对见 `docs/audit/03-modules.md` A/B 表与 `docs/audit/01-kernel-comm.md` 路由表 |

### B4. 手机远程控制台 ↔ 启动器/内核

| 项 | 证据 | 契约 |
|---|---|---|
| 入口与鉴权 | `tools/remote-console/server.js:13-15,1174-1216` | 仅 `/console/*` 具名端点；`sameSite(req)` + `Authorization: Bearer <48hex>`；配对密钥过期时间可选（`:1213-1216`） |
| 经启动器代理 | `server.js:341-384`；`launcher-control.js:21-40,49-84`；`launcher_flutter/lib/platform/phone_kernel_request.dart:5-54` | `controlLauncher('kernel-request', {method,path,body|query})`；只允许 `/api/` 前缀、无 `\\ # // %`、GET/POST 白名单；启动器侧 `_getPaths/_postPaths` 与 `kernelGetPaths/kernelPostPaths` 两份白名单需同步（见 E） |
| 直连内核 | `server.js:385-420` | `fetch('http://127.0.0.1:'+kernelPort()+url)`，**不带 token**，依赖内核回环放行；读请求超时 3.5s，写 25s（`accounts/refresh` 32s）；失败时不重发写请求（`server.js:396-406`） |
| 离线设置回退 | `server.js:314-317,331-339,397-400` | 仅 `offlineReads/offlineWrites` 集合内的路径在 `ECONNREFUSED` 时转给启动器的 `configuration-read/save`；其余一律 503 |
| 手机侧动作 | `server.js:34-160,429-1168` | 设置项通过 `patchConfig('/api/config',{patch:{...}})` 等已登记映射下发；未逐一核对全部 1000+ 行 handler，列入下批 |

## C. 字段一致性核对（只列已核与漂移）

| # | 契约点 | 生产端（file:line） | 消费端（file:line） | 结论 |
|---|---|---|---|---|
| C1 | 入站消息蛇形/驼峰双写 | `bridge/receiver_mixin.py:998`（同时发 `user_id/senderId/sender_id`、`senderName/nickname`） | `gateway.js:38-79` 按别名表取值 | 一致 |
| C2 | 回复 `action/reply/bubbles/pat/patId` | `gateway.js:278-330`、`pipeline/finalize`（经 03 报告 B1） | `receiver_mixin.py:1058-1085` | 一致 |
| C3 | 拍一拍回执 `reason` 长度 | `sender_mixin.py:616` 截断 60 | registry 的 `pat.ack.input@1` schema 规定 reason maxLength 为 60 | 一致 |
| C4 | 心跳字段 | `loop_mixin.py:398-404` | `gateway.js:168-194` | 一致 |
| C5 | 提醒 due/ack 字段 | `features/reminders.js:76-87`、`reminderService.js:457-466` | `reminder_watch.py:160-171,211-236` | 一致（`uncertain` 有版本探测兼容旧桥接：`:195-199,275-276`） |
| C6 | 群冷场/主动搭话字段 | `routes/care.js:20-45,48-111` | `group_idle.py:44,65,81-86`、`loop_mixin.py:50,75,105` | 一致 |
| C7 | 表情包队列字段 | `stickerService.js:426-500`；`routes/stickers.js:275-312` | `sticker_mixin.py:54-58,204-228,236-246,258-264` | 一致 |
| C8 | 朋友圈任务字段 | `features/moments.js:128-144`、`services/moments.js:688-720`、`momentsPublisher.complete` | `bridge/moments.py:324-325,343-358,391-420` | 一致 |
| C9 | Linux 控制 socket 信封 | `runtime_control.py:364-388` | `linux_runtime_client.dart:19-55,238-252` | 一致（`{ok,data}` / `{ok:false,error:{code,message}}`） |
| C10 | **网关统计字段形状** | `gateway.js:441-473`：`status()` 把 `received/replied/sent/failed` **平铺**在网关对象上（`:471` `...this.stats`）；`routes/status.js:9` → `services/status.js:96` 原样输出 | `launcher_api.dart:150-157,200-208` 只读 `gateway['stats'][key]` | **漂移** → X-01 |
| C11 | **Linux 桥接入站字段集** | `bridge_linux/daemon.py:1461-1473` 只发 `chat_id,chat_type,user_id,senderId,sender_id,senderName,nickname,text,msg_id,chat_title,local` | `gateway.js:38-79` 可缺省为 `atMe=false,mentionedNames=[],selfNames=[],replyToBot=false`；`bot.js:899-924` 仅靠正文 `@别名` 回填 `clean.atMe`（`src/persona/messageText.js:11-31`） | **缺字段（部分可退化）** → X-02 |
| C12 | 启动器 HTTP 鉴权头 | 内核 `security.js:121` 对非回环 `/api/*` 要求 `allowRemote + x-bot-token` | `launcher_api.dart:881-887` 从不发 `x-bot-token` | 本机回环场景一致；远程启动器场景不成立 → X-04 |
| C13 | Webhook 超时预算 | 内核 `turnTimeoutMs` 默认 120s、可配 0 不限（`gateway.js:123-128,246-256`） | 桥接 `timeout=(10, None)`（`receiver_mixin.py:1023`）；管道客户端按 connect/read 分别应用、read=None 即无 deadline（`desktop_pipe.py:342-360,393-409`） | 不一致的兜底上限 → X-03 |
| C14 | 远程控制台直连内核鉴权 | 同 C12 | `server.js:385-395` 无 token | 本机回环一致；仅对 127.0.0.1 内核有效 → 记入说明 |

### X-01（P2，置信度：高，静态 + 纯内存探测）启动器状态页「本次收发」恒为 0：网关统计字段形状与解析不一致

- **证据（生产端）**：`src/adapters/gateway.js:153` 初始化 `this.stats = {received,replied,sent,failed,lastMessageAt,lastError}`；`Gateway.status()` 在 `gateway.js:441-473` 返回 `{platform,enabled,outboundConfigured,inboundPath,bridge:{...},...this.stats}` —— 统计字段平铺，**没有 `stats` 子对象**。`src/http/routes/status.js:9` 直接输出 `statusPayload(runtime)`；`src/services/status.js:96` `gateways: [...gateways.values()].map(g => g.status())` 未做包装。
- **证据（消费端）**：`launcher_flutter/lib/data/api/launcher_api.dart:150-157` 从 `gateways` 中取 `platform == 'wechat'` 的对象为 `gateway`；`:200-208` `gatewayStats: { for key in [received,replied,sent,failed] key: intOf(obj(gateway['stats'])[key]) }` —— 只读嵌套 `stats`。UI 消费点：`lib/ui/pages/status_page.dart:388-389`（「本次收发 收到 … 回复 … 发送 … 失败 …」）、`lib/data/theme/theme_business_summary_service.dart:49-52`（主题业务计数）。
- **探测结果**（临时脚本 `new Gateway({platform:'wechat',options:{enabled:true},...})` 后设置 `g.stats.received=3,replied=2,sent=1`，调用真实的 `g.status()`）：
  `status keys: platform,enabled,outboundConfigured,inboundPath,bridge,received,replied,sent,failed,lastMessageAt,lastError`；`stats nested? false  received= 3 replied= 2 sent= 1`。
  → 启动器 `obj(gateway['stats'])` 恒为空 Map，`gatewayStats` 恒 `{received:0,replied:0,sent:0,failed:0}`。
- **影响**：启动器状态页与主题业务摘要永远显示 0 收发计数；失败信号 `failed` 也永远为 0，用户与主题作者无法从该字段发现异常（内核日志/`gateway.stats` 本身正常，不影响收发）。属于跨进程字段契约漂移，不是数据丢失。
- **修复建议**（任选其一，优先 ①）：
  ① 在 `Gateway.status()` 返回对象里补一个嵌套 `stats: { ...this.stats }`，同时保留现有平铺字段（避免破坏可能读平铺字段的其他消费方与既有测试）；Flutter 解析不动。
  ② 改 `launcher_api.dart:200-208` 先读 `gateway['stats']`，为空时回退读 `gateway[key]`。
  并加一条跨端契约测试：Node 侧新增断言 `statusPayload(runtime).gateways[0].stats.received` 与平铺字段一致；Flutter 侧新增 `LauncherRuntimeSnapshot.fromJson(fixture)` 断言 `gatewayStats['received']==3` 等。
- **验证方法**：上述 Node 断言 + `flutter test` 新增用例；修复后真实启动一次，让桥接发一条私聊消息，状态页应显示 `收到 ≥1`。
- **备注**：该形状问题解释了为何 01/03 报告中未把它当插件契约问题（插件不读 `gateways[].stats`）；仅启动器读取。

### X-02（P3，置信度：中，静态；Linux 实机待验证）Linux 桥接入站载荷缺少结构化群聊寻址字段，群内回复/提及判断退化

- **证据**：Windows 桥接发送 `at_me, mentioned_names, self_names, reply_to_bot, reply_to_name, reply_to_user_id, reply_body, content_source, pat`（`bridge/receiver_mixin.py:998-1013`）；Linux 桥接在 `bridge_linux/daemon.py:1461-1474` 的入站载荷只有 `chat_id, chat_type, user_id, senderId, sender_id, senderName, nickname, text, msg_id, chat_title, local`，无上述任何字段。`bridge_linux/daemon.py:579-593` 的 `_inbound_payload` 里虽有 `at_me: true`，但该函数在整个 `bridge_linux/` 中**只有定义、无调用点**（grep 仅命中 `daemon.py:579`）。
- **内核侧后果**：`normalizeInbound` 把缺省字段落成 `atMe:false, mentionedNames:[], selfNames:[], replyToBot:false`（`gateway.js:47-53,58-78`）；`Bot.handle` 里 `atMe = msg.atMe || clean.atMe`（`bot.js:906`），`clean.atMe` 只来自正文中以 `@`/行首/中段出现的角色别名（`src/persona/messageText.js:11-31`）。因此：
  - 群消息正文若保留 `@鲸鲸 …` 字样，仍可被别名匹配唤醒（**不是完全不可用**）；
  - 但「引用回复她」没有 `reply_to_bot`，`isAddressed`（`src/core/addressing.js:28-30`）只能靠正文别名，纯引用不带 `@` 时不会命中 `addressed`；
  - `talkingToOthers` 的 `mentionedNames` 守卫（`addressing.js:52-59`）、`groupTarget` 的 `mentionedNames/replyToUserId` 分支（`:63-72`）、`herNames` 的账号昵称补充（`:12-17`）在 Linux 桥下没有结构化输入。
- **影响**：Linux 群聊（若启用）对「回复她」与「@ 了别人」的识别比 Windows 弱；非原生 Linux 专属现象，但契约字段集不一致会在两端行为分叉时难以定位。README 自述 Linux 桥仍需实机认证，故列 P3/待验证。
- **修复建议**：Linux 桥在 `daemon.py:1461-1473` 的载荷补齐与 Windows 同名的结构化字段（至少 `at_me`：由正文 `@自己昵称/别名` 或 AT 元数据推导；`mentioned_names`：排除自己；`self_names`：当前账号昵称；`reply_to_bot`：由被引用消息作者推导）；或明确在文档声明 Linux 桥只支持正文别名叫法并同步内核侧注释。补一条载荷形状的桥接单测（对 `_inbound_payload` 同级的 DB 组包函数）与一条在 Linux 真实微信上的群 @/引用回复验证。
- **验证方法**：在 Ubuntu + 目标微信版本上，用一个群发「@鲸鲸 …」「引用鲸鲸消息但不加 @」「@群友 …」三类消息，看内核日志 `addressed`/`trigger` 原因是否符合预期；对照 Windows 结果。

### X-03（P3，置信度：高，静态）桥接 webhook 读超时无上限，内核单轮预算可配为 0，极端卡死会挂住接收线程

- **证据**：`bridge/receiver_mixin.py:1023` `G.LOCAL_HTTP.post(self.bot_url, json=payload, headers=headers, timeout=(10, None))`，上一行注释说明“模型生成耗时由内核控制，桥接不再用 120 秒读超时截断本轮回复”。内核侧单轮预算来自配置：`gateway.js:123-128` 默认 120000ms、最大 600000ms；`:246-256` `timeoutMs > 0` 才设 `setTimeout(() => controller.abort(), timeoutMs)`，`timeoutMs=0` 不建 timer（不限）。管道模式 `bridge/desktop_pipe.py:342-360,393-409` 对 `read_timeout=None` 不设 read deadline。
- **影响**：默认配置下内核最迟 120s 中止本轮并返回，桥接不会无限等；但若用户把 `chat.turnTimeoutMs` 设为 0，或内核事件循环/依赖出现非响应卡死，桥接发起该 webhook 的线程将一直阻塞在读响应，期间该聊天回调无法处理后续消息（同进程其他线程/心跳是否受影响取决于调用线程，本次未实测）。属可靠性兜底缺口，不是已证实事故。
- **修复建议**：给 webhook 读超时设一个大于内核最大单轮预算的硬上限（如 620s）作为兜底，或由内核/配置计算；超时后按 `uncertain` 处理且不重发。若产品明确选择无限等待，至少在文档与状态诊断里标注此设计。
- **验证方法**：单测注入一个永不返回的 fake 内核响应，断言桥接在硬上限内超时并记录网络类错误、不重发；或在测试开关下把上限调小验证。

### X-04（P3，置信度：高，静态；是否符合产品定位待确认）两处“回环即可”的隐式契约，使远程访问场景不成立

- **证据**：
  1. 启动器 `launcher_api.dart:881-887` 只设 `Accept`/`Content-Type`，全 `launcher_flutter/lib` 无 `x-bot-token` 字样；内核 `security.js:121-127` 对非回环 `/api/*` 要求 `server.allowRemote=true` 且 `x-bot-token` 等于 `gateway.wechat.inboundToken`。
  2. 远程控制台直连内核分支 `tools/remote-console/server.js:389-395` 的 `fetch` 不带任何 token，只有 `127.0.0.1` 回环地址能用；`kernelViaLauncher` 的由启动器代理分支（`server.js:342-383`）最终仍由启动器以回环身份发请求（`phone_kernel_request.dart` → `LauncherApi`），同样依赖启动器与内核同机。
  3. `/api/care*`（`routes/care.js:48,80,91`）与 `/api/bridge/heartbeat` 中的 care 系只依赖 `checkRequest` 的回环闸，没有像 group-idle（`:22,37`）和 `/api/wechat/send-permission`（`routes/wechat.js:18-26`）那样再验桥接 token；同机任意本机进程都可调用。
- **影响**：按当前 `docs/架构总览.md` 的描述，`server.allowRemote + x-bot-token` 是远程 API 的官方路径，但现有两个客户端（桌面启动器、远程控制台直连模式）都不会携带该 token；一旦有人把启动器/远程控制台指向非回环内核地址，所有 `/api/*` 请求会 403。当前正常部署均在同机回环，不触发。care 接口的鉴权不对称不越过现有“本机可信”边界，但会在未来收紧本机进程信任模型时成为缺口。
- **修复建议**：明确“客户端仅支持同机回环”并在文档/配置校验中写死（远程只走控制台 + 启动器代理），或给启动器 HTTP 客户端和远程控制台直连补 `x-bot-token` 注入路径；为 `/api/care*` 与 group-idle 统一桥接 token 要求或明文注释豁免理由。
- **验证方法**：若选择补 token：用 fake 内核断言请求头含 `x-bot-token` 且非回环地址可用；若选择限定回环：在启动器 `baseUrl` 解析与远程控制台 `whale()` 入口拒绝非回环主机并给单测。

## D. 已核对一致、无问题的关键链（摘要）

1. **webhook 入站与回复**：字段双写与别名归一化一致（`receiver_mixin.py:998` ↔ `gateway.js:38-79`）；响应读取一致（`gateway.js:278-330` ↔ `receiver_mixin.py:1058-1085`）；bridge token 三处来源兼容（`gateway.js:211-223`）。
2. **状态与会话轮换**：桌面 IPC 每次启动生成新端点与 key，内核读后即删环境变量（`server.js:69-75`、`localIpc.js:16-34`）；启动器以 `/api/status`.`pid` 校验管道对端（`launcher_api.dart:917-935`、`desktop_pipe_client.dart:1131-1142`）；Linux 经 supervisor `kernel-endpoint` 取会话并在重启后由控制 socket 重新获取（`supervisor.py:885-892`）。
3. **提醒领取与回执**：字段一致（C5），`uncertain` 围栏与有界簿记重试（`reminder_watch.py:268-288`）和内核 `ack` 幂等分支（`reminderService.js:460-466`）配套。
4. **朋友圈 / 表情包 / 媒体**：字段一致（C7/C8）；表情包 claim 在发送前原子领取、ack 失败只重试簿记不重发（`sticker_mixin.py:192-228`）；朋友圈 `complete` 的 `publishStatus` 分支进入 `momentsPublisher.complete`（`features/moments.js:140-144`）。
5. **启动器控制与离线**：`launcher_api.dart` 的 IPC 验证、离线回退在结构上自洽；`phone_kernel_request.dart:8-54` 与 `launcher-control.js:22-40` 两端白名单目前条目一致（脚本比对：两端 GET 各 15 条、POST 各 27 条，路径集合完全一致，无单边多出项）。
6. **远程控制台**：鉴权（Bearer + sameSite）与端点白名单闭环（`remote-console/server.js:1209-1216`）；直连内核仅用于回环。

## E. 待确认项与下一批范围

1. **X-01 的修复口径**：是否允许在 `Gateway.status()` 增加嵌套 `stats`（是否有仓库外/脚本消费平铺字段）——本仓库内未找到读取 `gateways[0].stats` 的其它消费方；需确认无外部监控脚本依赖现有形状。
2. **X-02 的 Linux 实机结果**：当前无 Ubuntu + 微信 4.1.13.29 环境，无法确认 DB 中群 `@` 正文是否保留 `@昵称` 文本、以及引用消息的 `reply_to_bot` 是否值得在 Linux 桥补齐。
3. **X-04 的产品定位**：`server.allowRemote` 是否只服务第三方外部网关（而非启动器/远程控制台）；若是，应在文档明确。
4. **未逐字段核对的接口**（下一批建议）：`/api/vision` 的请求/响应（`routes/vision.js` ↔ `receiver_mixin.py:669`）；`/api/wechat/accounts*`、`/api/stickers/*` 管理类、`/api/moments/*` 管理类、`/api/memory/*` 的启动器消费字段；远程控制台 `server.js` 第 429-1168 行各 `update` 分支与内核响应字段；`bridge_linux/daemon.py` 其余端点（heartbeat/contacts/reminders/stickers 的 Linux 实现 `:336,656,681-696,923-1063`）逐字段核对。
5. **测试与环境**：本轮未运行 Flutter 测试与 Node 测试（除 03 报告已跑的用例），未真机联调微信 UIA/OCR；Linux 相关均为静态结论。

## 附：本轮额外核查记录

- 扫描 `launcher_flutter/lib/**/*.dart` 中 72 个 `/api/...` 字面量路径与 `src/http/routes/*.js` 静态注册对照，未匹配的 30 个均为 `router.pattern` 正则族（stickers/moments/reminders/memory/knowledge/plugins），已人工确认存在对应路由模式，无失效路径。
- 纯内存探测：`src/adapters/gateway.js` 的 `status()` 返回键集（见 X-01），命令行 `node` 在临时目录执行，未写入仓库。
- 已读对照文档：`docs/架构总览.md`（本地连接章节与实际 `localIpc.js`/`server.js` 一致）。
