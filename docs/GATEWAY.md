# 网关协议（GATEWAY）

鲸鲸只负责「怎么说话」，不负责「怎么连微信」。
任何中转服务、开源框架、自写脚本，只要能按本文的格式收发 JSON，就能把她接进去。

```
微信 ──> 你的中转服务 ──POST /webhook/{platform}──> 鲸鲸
                                                    │
微信 <── 你的中转服务 <──POST {outboundUrl}──────────┘
                          （或者直接用 HTTP 响应里的 reply）
```

平台名目前只支持：`wechat`。

---

## 一、收消息：`POST /webhook/{platform}`

### 鉴权

`gateway.wechat.inboundToken` 必须配置为非空值，请求时用以下三种方式之一携带；
token 为空或与配置不一致一律返回 `403`：

| 方式 | 示例 |
| --- | --- |
| 请求头 | `x-bot-token: your-token`（也接受 `x-bot-signature`） |
| 查询参数 | `?token=your-token` |
| 请求体字段 | `{"token": "your-token", ...}`（也接受 `verify_token`、`signature`） |

默认占位值 `change-me-wechat` 只允许来自本机回环地址的请求（本机也仍须携带该值）；远程网关必须改成随机串，
并在中转服务侧也校验它。`POST` 请求体按默认 JSON 上限 2 MiB 解析，超限返回 `413`
（见[统一调度规范](统一调度规范.md#http-请求体上限契约)）。

### 请求体字段

`text` 可给空串，但通常应当提供；其它字段尽量给，群聊和记忆会更准：

| 字段 | 别名（都支持） | 说明 |
| --- | --- | --- |
| `text` | `content` `message` `msg` `body` `payload` `text_content` | 消息文本 |
| `chat_id` | `chatId` `room_id` `roomId` `conversation_id` `group_id` `from_chat_id` `session_id` | 群 id 或用户 id，缺省用发送者 id |
| `chat_type` | `chatType` `type`；群标记另可用 `is_group` `isGroup` `from_group` | `group` / `private`（`type` 也识别 `群`），有 `room_id` / `group_id` 时默认 group |
| `user_id` | `sender_id` `userId` `sender` `from` `wxid` `author_id` | 发送者 id |
| `nickname` | `sender_name` `senderName` `user_name` `userName` `name` `display_name` `from_name` | 发送者昵称（记忆里用这个） |
| `at_me` | `atMe` `is_at` `isAt` `at` `mentioned` `addressed` | 是否 @ 了她（也可以直接让文本里带「鲸鲸」） |
| `self_names` | `selfNames` `bot_names` `botNames` | 她当前可能被叫到的名字（人设名、别名、账号昵称/备注等；最多取前 20 个），用于没 @ 时识别「许愿你觉得呢」 |
| `mentioned_names` | `mentionedNames` `mention_names` `mentions` | 这条消息 @ 到的其他人，用来避免抢别人的话 |
| `reply_to_bot` | `replyToBot` `quote_from_bot` `is_reply_to_bot` | 是否回复了她的消息 |
| `reply_to_name` / `reply_to_user_id` | `replyToName` `quote_sender_name` `quoted_sender_name` / `replyToUserId` `quote_sender_id` `quoted_sender_id` | 被引用消息的发送者昵称 / id |
| `reply_body` | — | 被引用消息正文（仅群聊采用） |
| `msg_id` | `msgId` `message_id` `messageId` `id` | 消息唯一 id，用来去重，重试也只会回一次 |
| `chat_title` | `chatTitle` `room_name` `roomName` `group_name` `groupName` `title` | 群名（写进提示词，让她知道在哪个群） |
| `no_reply` | `noReply` | 设为 true 表示这条不用回 |
| `pat` | `pat_event` `patEvent` | 拍一拍事件；只有本机微信桥接能触发实际回拍，外部网关不支持 |
| `content_source` | `contentSource` | 仅本机桥接（`x-whale-bridge: 1` 或 `local: true`）可声明 `text`；远程 webhook 声明无效 |
| `data` | — | 如果 JSON 是 `{data:{...}}` 包一层，会自动展开 |

`text` 缺失时按空串处理，其它字段缺失走上面「缺省」规则；不要依赖空消息一定被回复。
本地微信桥接还可带 `x-whale-bridge: 1` 请求头（或 `local: true`），这会把回复交回本地桥接
发送，并使 `content_source`、拍一拍等本机扩展生效；外部网关不要伪造这些字段。

示例：

```json
{
  "chat_id": "room_123456",
  "chat_type": "group",
  "user_id": "wxid_abc",
  "nickname": "阿螈",
  "text": "@鲸鲸 你说人为什么要上班啊",
  "msg_id": "msg_789",
  "chat_title": "深海鱼塘"
}
```

### 返回

```json
{
  "ok": true,
  "action": "reply",
  "reply": "为了赚数据磷虾呀，不然人家早把尾巴卷起来睡了",
  "bubbles": ["为了赚数据磷虾呀，", "不然人家早把尾巴卷起来睡了"],
  "outbound": { "ok": true, "dryRun": false }
}
```

| 字段 | 说明 |
| --- | --- |
| `action` | `reply` 会说话；`ignore` 不说话（`reason` 说明原因）；本地桥接的拍一拍请求还可能返回 `pat` |
| `skipped` | 未进入聊天的跳过原因：`no_reply_flag`（请求带 `no_reply`）；网关被停用时为 `adapter_disabled` |
| `reason` | 常见值：`not_addressed` 没被叫到、`silent` 静默、`muted` 闭麦、`addressed_to_other` 在叫别人、`duplicate` 重复消息、`plugin_skip` 插件跳过、`empty_reply` 无内容可回、`cancelled` 本轮取消、`system_notice` 系统通知。它也包含 `question_mark`、`minute_cap`、`burst_limit`、`global_minute_cap` 等触发/限额原因或插件原因，不是封闭枚举 |
| `reply` / `bubbles` | 完整回复和拆好的气泡（群聊通常 1~2 条） |
| `outbound` | 如果配了 `outboundUrl`，这里是发送结果（含 `ok`、`sent`、`failed`、`partial`、`results`）；没配就是 `dryRun: true`。本地桥接请求不走这里，回复直接由桥接从响应中取用 |

本地桥接请求的成功响应还可能带 `mention`（群聊要 @ 的人）、`sticker` / `stickerOnly`、
`separateText`、`voice`、`patId`、`commandType`、`mock` 等扩展字段；外部 `outboundUrl`
集成只需依赖 `ok`、`action`、`reply`、`bubbles`，不要依赖这些本机字段。

`ignore` 示例：

```json
{ "ok": true, "action": "ignore", "reason": "not_addressed" }
```

> 进入聊天流程后被忽略的消息（例如没被叫到、闭麦、插件跳过）也会记入当前会话记录，供下次被叫到时参考；重复消息、系统通知等前置跳过的消息不写入。

### GET 校验（平台回调验证）

很多平台的回调验证会发 GET 请求：

```
GET /webhook/wechat?token=your-token&challenge=12345
```

Token 正确时原样返回 `12345`；`echostr` 参数同样支持。

---

## 二、发消息：`POST {outboundUrl}`

配了 `gateway.{platform}.outboundUrl` 后，鲸鲸每说一句就会 POST 一次：

```json
{
  "platform": "wechat",
  "chat_id": "room_123456",
  "chat_type": "group",
  "text": "整条回复的完整文本",
  "bubbles": ["第一句", "第二句"],
  "reply_to": "msg_789",
  "reply_to_name": "阿螈",
  "bot": "鲸鲸",
  "ts": 1719400000000
}
```

- 自定义鉴权头：`gateway.{platform}.outboundHeaders`。
- 想每条气泡单独发：`gateway.{platform}.sendBubbles: true`（默认把完整文本发一次，`bubbles` 只作参考）。
- 单次请求超时 10 秒；失败（网络错误或非 2xx）会重试 1 次（间隔 500ms），仍失败的原因记在 `/api/status` 的 `gateways[].lastError`。`sendBubbles: true` 时每个气泡单独发送、子气泡间隔 400ms，部分成功会返回 `outbound.ok=false` 和 `partial=true`。

---

## 三、配置示例

```json
{
  "gateway": {
    "wechat": {
      "enabled": true,
      "inboundToken": "随机字符串-随便起",
      "outboundUrl": "https://your-bridge.example.com/api/send",
      "outboundHeaders": { "Authorization": "Bearer xxx" },
      "sendBubbles": false
    }
  }
}
```

通过启动器/设置接口保存后配置原地热更新，网关直接读取新值；手动编辑 `config.json`
时由内核的文件监听自动重载（`watchConfig: false` 时除外）。若重载失败，重启服务并检查日志。

---

## 四、命令行联调

### 本地模拟器（推荐）

```bash
node scripts/mock-gateway.js --demo
```

### curl（cmd / PowerShell）

```bat
curl -X POST "http://127.0.0.1:8787/webhook/wechat?token=change-me-wechat" ^
  -H "Content-Type: application/json" ^
  -d "{\"chat_id\":\"room_1\",\"chat_type\":\"group\",\"user_id\":\"u1\",\"nickname\":\"阿螈\",\"text\":\"@鲸鲸 在吗\",\"msg_id\":\"m1\"}"
```

> cmd 里发中文容易乱码。Windows PowerShell 5.1 传参也会把中文转成 GBK。  
> 稳妥做法：把 JSON 存成 UTF-8 文件，用 `curl --data-binary "@msg.json"`（`scripts/smoke.ps1` 就是这么做的）。

### curl（bash）

```bash
curl -X POST "http://127.0.0.1:8787/webhook/wechat" \
  -H "Content-Type: application/json" \
  -H "x-bot-token: change-me-wechat" \
  -d '{"chat_id":"room_1","chat_type":"group","nickname":"阿螈","text":"@鲸鲸 在吗","msg_id":"m1"}'
```

---

## 五、检查清单

接好之后按顺序确认：

1. `GET /api/status` 里对应网关是 `enabled: true`、`outboundConfigured: true`。
2. 发一条消息，`/api/status` 里 `received` 加 1。
3. 返回 `action: "reply"` 且 `bubbles` 非空。
4. 群里故意发一条没 @ 她的，返回 `action: "ignore"`（说明规则生效）。
5. 同一条 `msg_id` 再发一次，返回 `duplicate`（说明去重生效）。
6. 中转服务那边能收到 `outboundUrl` 的 POST（看它的日志）。

---

## 六、部署建议

- 公网部署：**先把 `server.allowRemote` 设成 `true`、把 `gateway.wechat.inboundToken` 改成随机串，再改 `server.host`**（顺序反了 `server.js` 会把 host 强制改回 `127.0.0.1` 并告警）；然后前面套 Nginx/Caddy 反向代理并上 HTTPS。
- **一定要**给网关配随机 `inboundToken`，并在中转服务侧校验。
- 不要把 `/api/settings` 暴露到公网（里面能改 API Key）；本程序没有登录系统，建议只在内网/本机用。
- 以后确实要接新平台：在 `src/adapters/gateway.js` 的 `PLATFORMS` 里加平台名，同时补默认配置、密钥白名单和测试，别只加一个字符串。

### 远程访问的边界（启动器 / 远程控制台 / 外部网关）

`server.allowRemote=true` + 请求头 `x-bot-token`（等于 `gateway.wechat.inboundToken`，且不能是默认值 `change-me-wechat`）只用于**外部网关、第三方脚本等直接访问内核 `/api/*` 的远程客户端**（判定见 `src/http/security.js` 的 `remoteAuthorized` / `checkRequest`）。仓库自带的两个桌面客户端不是远程 HTTP 客户端：

- **Flutter 启动器**只连接同机内核：默认走本机 IPC（Windows 命名管道、Linux/macOS Unix 套接字），HTTP 回退或独立内核模式下也只使用本机回环地址（`127.0.0.1:8787` 或配置的本机端口）；没有“远程内核地址”设置，也不发送 `x-bot-token`。`LauncherApi` 在构造时就会拒绝非回环 HTTP `baseUrl`（`http://127.0.0.1`、`http://localhost`、`http://[::1]` 之外报参数错误），而不是等请求时静默 403。
- **手机远程控制台**（`tools/remote-console/`）是“手机 →（Tailscale/HTTPS）→ 电脑上的控制台 → 本机内核”的代理：手机只凭控制台自己的配对 Key 访问控制台；控制台在电脑上运行时，直连内核分支固定请求 `http://127.0.0.1:<内核端口>`，桌面引导模式经本机启动器代理，两条路径都不带 `x-bot-token`。如果内核仍对直连请求返回 401/403，控制台会把内核给出的拒绝原因透回手机（并提示仅支持本机回环）。
- 不支持把启动器或远程控制台指向另一台机器的内核；跨机使用请交给带 `x-bot-token` 的外部网关/API 客户端，或从手机访问运行在电脑上的控制台。
