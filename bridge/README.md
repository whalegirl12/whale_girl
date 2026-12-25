# 微信桥接（Python）模块图

当前状态：桥接已从单个 `engine.py` 拆成 **组合根 + 领域 mixin**。

- `engine.py` 只保留模块级配置、兼容函数（`read_config` / `reload_config` /
  `list_accounts_cli` / `write_accounts_cache` / `_bg_cli`）和 `main()` 转发，约 450 行。
- `app.py` 是真正的启动入口：`BridgeRuntime.start()` 负责单实例锁、导入微信库、
  创建 DB/GUI、启动收发与心跳线程，然后进入主循环。
- `*_mixin.py` 按领域放运行时方法；共享状态统一挂在 `BridgeRuntime` 实例上
  （`self.db` / `self.gui` / `self.ACCOUNT` / 锁和队列），不再靠 300 多个闭包变量。

```
bridge/
├─ __main__.py           # python -m bridge 入口
├─ app.py                # 组合根：BridgeRuntime.start() / 生命周期
├─ instance_lock.py      # 桥接与 UIA 自检互斥
├─ account_mixin.py      # 数据库打开、账号识别、账号切换、发送闸
├─ window_mixin.py       # 窗口探测、前台/置顶、快照还原、UIA 静默
├─ sender_mixin.py       # bg / UIA / 键盘 / OCR 通道与 send_text/send_at
├─ receiver_mixin.py     # on_message / 合批 / 图片/表情/语音识别
├─ sticker_mixin.py      # 表情包 gate / claim / send_sticker / 测试轮询
├─ voice_mixin.py        # 语音回复发送与测试轮询
├─ loop_mixin.py         # 心跳、listener 守护、UIA 自愈、care/电量/提醒
├─ inbox.py              # 按账号的持久收件箱；processing 可恢复，sending/uncertain 不重放
├─ reminder_watch.py     # 桥接侧提醒准点调度（持久状态归内核提醒服务）
├─ pat.py / pat_worker.py # 拍一拍提示解析与一次性回拍进程
├─ moments*.py           # 朋友圈缓存读取、发表与点赞/评论/回复任务
├─ runtime_config.py     # 启动、重载和监听共用的桥接配置归一化
├─ listener_db.py        # 监听型数据库快照/轮询缓存
├─ group_idle.py         # 群聊沉默开场触发器（持久决策在 Node 侧）
├─ desktop_pipe*.py      # Windows 桌面内核命名管道传输（HTTP/1.1）
├─ bg_sender.py          # 零焦点发送通道（见 docs/微信消息后台发送.md）
├─ msg_pipeline.py       # 消息调度：同一会话串行、跨会话并发
├─ sticker_transport.py  # 表情包一次性发送（fail-closed，mock 可测）
├─ config_values.py      # 配置布尔/整数/小数、wechat.bgSend
├─ wechat_db.py          # 微信数据目录 / 多账号解析
├─ bridge_log.py         # 日志级别/轮转/boot/窗口问题节流
├─ guards.py             # 系统通知 / 重复消息 / 每分钟限流
├─ config.py            # read_config / build_bot_url / wait_for_server / ffmpeg
├─ voice.py              # 语音识别 Key / ASR 调用 / 转写清洗
├─ http_client.py        # 每线程一个 requests.Session，不读系统代理
├─ send_state.py         # SEND_STATE / 发送看门狗 / 会话身份错误
└─ engine.py             # 模块级配置 + 兼容函数 + main() 转发
```

## 消息调度：`msg_pipeline.py`

收 / 判 / 发三段里的「判」：

```
Listener（DB 轮询，0.4s）          收
    │  on_message(msg)
    ▼
MessagePipeline                    判（按会话串行、跨会话并发）
    │  on_message_inner：下载图片 / OCR / 调用 /webhook
    ▼
send_text()                        发（send_lock 串行，UIA 只能一个线程碰）
```

- `wechat.pipelineWorkers`（默认 4）：同时处理几个会话
- `wechat.pipelineQueueLimit`（默认 8）：单个会话最多积压几条，超出丢最早的
- `WHALE_PIPELINE_WORKERS=1`：立刻退回旧的全串行行为（排查用）
- 自检：`python scripts/bridge-pipeline-selftest.py`（不需要微信）

不同会话并行，同一会话严格保序；一张长截图的 OCR 不会挡住其他会话。配置范围由
`configSchema.js` 与 `runtime_config.py` 约束（并发 1–16，单会话积压 1–32）。

## 零焦点发送：`bg_sender.py`

按 `docs/微信消息后台发送.md` 实现的**零焦点**发送通道：`PostMessage` 伪焦点 +
GBK 字节 `WM_CHAR` + `PostMessage` 点发送按钮，全程不碰前台。

- 对外只有 `send(text, chat, hwnd, log, ...) -> (ok, reason)` 和 `probe()`
- `reason` 是稳定枚举（`sent` / `minimized` / `chat_not_found` / `uipi_denied` …），
  `sender_mixin.py` 据此决定要不要退回旧通道
- 不依赖 `wechatauto` 的 GUI 驱动，所以 UIA 引擎假死时它照样能用
- 纯逻辑自检：`python scripts/bg-selftest.py`（不需要微信在线）
- 实机自检：`python -m bridge --bg-probe`（会打印前后前台窗口号）

## 持久交接与朋友圈模块

- `inbox.py` 按账号保存待处理消息；进程重启后 `processing` 回到 `pending`，而 `sending`
  标为 `uncertain` 且清空正文，**不自动重放**结果未知的外部动作。
- `reminder_watch.py`、`pat_worker.py`、`moments_worker.py` 只在桥接进程内做调度或启动一次性
  子进程，提醒/互动/回拍等业务状态以内核的服务与回执为准。
- `moments*.py` 提供朋友圈缓存读取、人工发表与互动编排；相关能力仍受桌面端总开关与内核
  授权约束，真实账号的发表、点赞、评论结果以微信客户端与数据库回读为准。
- `bridge_linux/` 是独立实现，不复用本目录的 Windows UIA/数据库代码；Linux 入站字段与
  认证边界见 [`bridge_linux/README.md`](../bridge_linux/README.md)。

## Windows 启动和排障

同一 Windows 登录会话只允许一个常驻桥接或 UIA 自检操作微信。跨安装目录也会互斥。桥接退出后可重新启动，无需删除锁文件。锁占用和桥接在线是两件事，在线状态以当前内核收到的心跳为准。

Windows 启动器默认把本地内核的临时命名管道、会话密钥和进程号交给桥接。桥接核对管道服务进程号、内核健康响应和网关身份后才开始监听微信。内核重启后，启动器会为新会话重新拉起桥接。请勿手动复制密钥或把它写入配置文件。

要使用独立 HTTP 工具或第三方回调，在启动器启动前设置 `WHALE_DESKTOP_HTTP=1`。HTTP 模式按实际端口、健康检查和数据目录锁识别本机内核。显式设置 `WHALE_BOT_URL` 时沿用外部服务地址。参见[连接方式](../docs/架构总览.md#本地连接)和[排障命令](../docs/接入微信.md#状态与常见问题)。

维护边界：

1. 窗口/UIA/剪贴板 → `window_mixin.py`；发送通道 → `sender_mixin.py`；
   账号识别 → `account_mixin.py`；收消息/媒体 → `receiver_mixin.py`。
2. 新的共享状态挂 `BridgeRuntime` 实例（`self.xxx`），不要再往模块级加闭包变量。
3. 改动后至少跑：`python -m py_compile bridge/*.py`、`python -B -m unittest discover -s tests -p "test_*.py"`、
   `node --test "tests/*.test.js"`、`node scripts/release-check.js`。
4. 入口与 HTTP 协议（`/webhook/wechat`、`/api/bridge/heartbeat`）保持不变；
   `engine.py` 只做兼容转发，不再往里加业务逻辑。
