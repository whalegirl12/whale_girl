# 聊天里的个人 Agent 工具

聊天模型在同一轮里可以调用的工具，现在分三层：**内置只读**（梗词库、知识检索、网页搜索、本机信息）、**宿主能力**（本文，记忆/通讯录/日记/朋友圈/状态/语音/朋友圈互动）、**插件工具**（作者声明，逐插件授权）。三层的定义都进同一份 `tools`，提示词里的「你能用的工具」由同一份目录生成，不另写一份说明。

## 工具表

| 模型名 | 干什么 | 对应宿主能力 | 门槛 |
| --- | --- | --- | --- |
| `memory_recall` | 按关键词翻本会话旧聊天 | `memory.recall@1` | 任意会话，只查当前会话 |
| `contact_lookup` | 按名字/备注找人和群 | `contacts.search@1` | 主人 |
| `self_status` | 桥接是否在线、UIA/ffmpeg、插件数 | `status.read@1`、`wechat.status@1`、`plugins.status@1` | 任意会话 |
| `diary_read` | 读某天/最近一篇日记 | `diary.read@1` | 主人 + 私聊 |
| `moments_read` | 看本地朋友圈快照（最近 8 条） | `moments.latest@1` | 主人 + 私聊 |
| `voice_status` | 语音开关、概率、音色 | `voice.settings@1` | 微信通道 |
| `moments_interact` | 点赞/取消赞/评论/回复 | `moments.action@1` | 主人 + 私聊 + 主人明说 |

## 每轮预算

- 有宿主工具在场：每轮最多 **4** 次工具调用（`budgetFor()`）；
- 只有插件工具的旧回合：仍是 **2** 次（`agentLoop.MAX_CALLS` 默认值，行为不变）。

## 参数与身份都由宿主注入

模型只填它该填的字段。会话标识、说话人、桥接账号一律由宿主补：

- `memory_recall` 自动带上当前 `chatId` / `chatType` / `platform`，不能查别的会话；网页会话按 `web:` 前缀召回，不会错查微信会话；
- `moments_interact` 的 `account` 取 `wechat.status@1` 里桥接**当前确认**的账号，模型填了也不认；同一个动作类工具每轮只执行一次，重复调用只回 `already_called`；
- `contact_lookup` 只投影显示名与备注，没有昵称/备注的联系人显示为「未命名」，最多返回 8 条，`total` 是本次搜索命中条数；
- 朋友圈互动仍按原样要求「发布者准确昵称 + 正文关键词」定位动态，关键词应取自 `moments_read` 读到的正文，不允许凭记忆编；主人说「取消赞」时不会把 `like` 当成同意。

## 动作类的同意语义

启动器里是「主人点按钮」；聊天里没有按钮，因此把**主人这一条消息明确提到该动作**当作那次点击（`hostTools.CONSENT`）。不满足时工具只回 `needs_master_word`，她应当先问一句「要不要我点」，不自己动手。主人在制止（「别点赞」「先不要评论」等，`hostTools.DECLINE`）时回 `master_declined`；主人说的是取消赞而模型填了 `like` 时回 `action_mismatch`；评论/回复缺内容或回复对象时分别回 `missing_content` / `missing_reply_to`。只有真的排队成功才占用该动作工具每轮一次的写入机会，参数不对或桥接离线时纠正后还能再试。

回执照抄原来的语义：任务只是排队执行，返回 `unconfirmed: true`，对外只能说「点了，你在微信里核一下」，不重复点、不自动重试。桥接离线或账号未确认时直接 `bridge_offline`，不猜账号。

## 输出裁剪

工具结果会进模型输入，因此只投影该说的字段：

- 通讯录：只回 `name/remark/isGroup`，去掉 `wxid`、`wechatId` 和账号目录；
- 朋友圈：只回昵称、正文片段（120 字）、时间、图/视频数量、是否她点过赞，不含媒体地址与评论者；
- 语音：只回开关、私聊/群开关、概率、音色，厂商、模型名和「语气指令」留在宿主；
- 自身状态：只回内核版本、桥接在线/UIA/ffmpeg/最后心跳、插件总开关与当前可加载的插件数，去掉 `accountWxid` 等账号字段；
- 记忆：最多 3 段、每段 800 字；日记正文最多 1200 字。

## 诊断

调试日志的 `[agent] stage=request` 标出本轮协议（`text` 或 `native`）和工具数量，`stage=response calls=N` 是适配器交给循环的调用数，尚未校验工具名、参数和预算。服务端原生联网单独记为 `stage=call tool=native_web_tools`。

`stage=call` 表示尝试调用，`stage=result` 的 `returned` 表示执行函数返回，`failed` 表示抛错。插件可以正常返回无结果或业务错误，因此 `returned` 和 `stage=final usedTools=true` 都不能证明查到了资料。工具抛错时，模型收到统一的 `{"error":"tool_failed"}`；调试日志只追加脱敏类别 `code=<category>`（只接受符合 `[A-Za-z][A-Za-z0-9_]{0,39}` 的 `err.code`，否则取 `err.name`，再否则 `unknown`），不记录 message、stack、参数、聊天正文或返回内容。

## 回归

```powershell
node tests/agent-host-tools.test.js        # 本文的工具与裁剪、预算、同意
node tests/chat-agent-tools.test.js        # 内置工具与插件工具的闭环
node tests/agent-tool-selfawareness.test.js # 「她能说出自己有什么工具」
node tests/plugin-agent-tools-fakehost.test.js # 插件 agent.tool@1 经真实运行时与 Wasm worker
```

插件作者看 [只读 Agent 插件工具](只读Agent插件工具.md)；朋友圈本身的实现与风险见 [朋友圈实现](朋友圈实现.md)。
