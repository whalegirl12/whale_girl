# Linux Runtime 与微信桥

目标为 Ubuntu 24.04 x86_64 官方微信 `4.1.13.29`。Supervisor 负责 profile、
会话、进程归属、控制 socket、重启预算和 Web/stream；微信桥只负责数据面、
导航、单次提交和回读。当前代码基线仍需 Linux 实机认证。

## 组成

- `contracts.py`：`desktop`、`server-headless`、`server-browser` 配置契约和冲突校验。
- `supervisor.py`：单实例锁、Node/Python/Web/stream 生命周期、状态、退避与恢复。
- `runtime_control.py`：0600 Unix socket、控制 token、白名单动作和人工控制租约。
- `session.py`：host-x11 与 Xvfb + DBus + Openbox/Fluxbox 会话。
- `catalog.py`：稳定会话 ID、显示名唯一性和匿名重复标题拒绝。
- `a11y_bus.py`：带预算的 AT-SPI 快照和稳定节点路径。
- `ui_jobs.py`：pending/claimed/sending/confirmed/uncertain 状态机与单写者租约。
- `navigator.py`：搜索、目标复核、单次提交和数据库回读编排。
- `readback.py`：只有新增本人消息匹配才算 confirmed。
- `login.py`：登录状态和按需二维码裁剪，不缓存二维码。
- `backup.py` / `migration.py`：脱敏备份、恢复预检和迁移矩阵。
- `version_gate.py`：从 dpkg 读取微信版本，非目标版本直接拒绝。
- `atspi.py`：区分搜索框与当前聊天编辑框，用右侧消息区几何和同组操作栏确认主
  聊天视图；发送前必须匹配会话标题、正文和控件几何。
- `app_control.py`：拉起微信时强制开启 Qt accessibility，否则主窗口不会进入 AT-SPI 树。
- `daemon.py`：常驻桥。由 Supervisor 以 `--daemon --supervised` 启动，读 localhost
  `server-port.txt`，带 token 和
  `x-whale-bridge: 1` 调 webhook；首次启动只建立消息 baseline。
- webhook 已生成但尚未确认发送的回复写入 XDG 数据目录下的 `0600` outbox，
  同时写 UI job：
  `pending` 可续发，`sending/uncertain` 跨重启保持阻塞且不自动重试，
  `confirmed` 才推进消息游标。outbox 内容不写日志。
- `db.py`：只读 SQLCipher/WAL 快照。主库变化时重建，仅 WAL 增长时增量合并；
  增量结果先写临时副本并 `quick_check`，成功后才原子替换。
- `paths.py`：XDG 数据/配置/运行时路径和 localhost 内核端口解析。
- `x11.py`：按微信 PID/XID 验证窗口，并在 mouse 提交前验证前台和缩放坐标。
- `cli.py`：`init`、`doctor`、`start`、`stop`、`status`、`logs`、`diagnostics`、
  `backup`、`restore`、`migrate`、配对和控制权命令。
- `__main__.py`：桥自检和文本发送命令。

## 入站寻址字段

数据库监听（`daemon.py` 的 `database_inbound_payload`）发往 `/webhook/wechat` 的载荷除原有
`chat_id/chat_type/sender*/text/msg_id/chat_title/local` 外，还带与 Windows 桥接同名的字段：

- `at_me`：群聊正文里 `@` 到 `self_names` 时为 true。`self_names` 来自 `config.json` 的
  `persona.name` 与 `persona.aliases`（过滤 wxid/账号目录名和广播词）；裸名字不加 `@` 不算，
  仍由内核的别名叫法清理逻辑判断。
- `mentioned_names`：`@` 到的其他显示名，排除自己、`所有人`/`全体成员`/`all` 和群名，最多 8 个。
- `self_names`：上面整理出的本人显示名，私聊也一并下发给内核。
- `content_source`：仅数据库里的 `文本` 消息标 `text`，其它类型标 `derived`。

私聊不做群聊 `@` 寻址推导（`at_me=false`、`mentioned_names=[]`）。纯函数也支持结构化
`<atuserlist>`（`source` 参数），但当前数据库快照读取器还没有读取 msgsource 列，生产路径
只按正文显示名推导。`@` 显示名以 U+2005、空白、标点或行尾结束。

**尚未补齐、待 Linux 实机确认**：`reply_to_bot` / `reply_to_name` / `reply_to_user_id` /
`reply_body`（需要确认目标版本 SQLite 里引用消息的 `refermsg` 布局与被引用作者字段）
以及 `pat`。这些字段目前不下发，内核按缺省值（非回复、非拍一拍）处理；`bridge_linux/db.py`
也尚未解析引用消息的 XML 正文。离线回归见 `tests/test_bridge_linux_inbound.py`、
`tests/test_bridge_linux_mentions.py` 与跨端契约 `tests/linux-inbound-contract.test.js`。

## 安全边界

- 不修改 `/opt/wechat`。
- 不写入微信数据库。
- 不注入微信进程、不 ptrace、不远程线程，也不写 `/proc/<pid>/mem`。
- 允许只读 `/proc/<pid>/mem`，仅用于扫描候选 SQLCipher 密钥并通过页 1 HMAC 验证；原始内存不落盘。
- 默认验证客户端 SHA-256 匹配的 CipherConfig 对象、十六进制和盐邻域候选，并保留 `com.Tencent.WCDB.Config.Cipher` 附近二进制扫描；诊断时可显式设置 `WHALE_MEMORY_SCAN_FULL=1` 扩大二进制扫描。
- 解密快照写入 `WHALE_DATA_HOME` / XDG runtime 下 `0700` 目录，不使用 `/tmp`。
- daemon 默认 `WHALE_LINUX_BRIDGE_SEND=0`，不会自动点击发送。只有显式设为 `1`
  且 AT-SPI 结构、标题、草稿、前台窗口和缩放坐标全部通过时才进入发送。
- AT-SPI 消息项没有可靠的发送者/方向元数据时只做诊断 baseline，不自动回帖。
- 未生成 `linux/bridge-certification.json` 时，内核状态接口显示“未认证”；
  Flutter Linux 只能通过 Runtime Client 连接 Supervisor，尚不能宣称正式可用。

注意：Flutter Linux 客户端已改为通过 Supervisor 的 Unix socket 控制 runtime，
但仍需在 Ubuntu 上构建和实测，不能把 Windows 的 `flutter analyze` 当作 Linux
客户端验收。

## 部署入口

- `linux/bin/whale-linux`：统一 CLI。
- `linux/systemd/`：原生服务模板。
- `installer/linux/server/`：服务器安装和卸载。
- `installer/linux/docker/`：headless/browser Compose 与 entrypoint。
- `installer/linux/selkies/`：连接同一 Xvfb 的可选串流组件。

完整部署、恢复、Web 页面和认证说明见
[`docs/linux-deployment.md`](../docs/linux-deployment.md)。

## 本地自检

独立密钥可用性检查：在仓库目录执行 `/usr/bin/python3 -B -m bridge_linux.key_probe`。
仅输出权限错误、数据库数及通过 HMAC 的密钥数，不保存或显示密钥、不启动微信。
返回 `memory_access_denied` 时扫描尚未执行；可在正常桌面终端运行相同命令，
区分代理进程权限与桌面进程权限。命令不会调整系统安全设置或提升权限。
扫描优先堆、匿名可写区，然后其他可写区和只读映射。诊断默认读取预算为 2048 MiB，
可用 `--max-mib 4096` 显式增加（范围 64–8192）；按 4 MiB 块读取，不一次分配整个预算。
`scanComplete` 仅表示已读取所有可读映射，不代表所有缓存格式或候选来源均已覆盖。
`scan.candidateStrategy` 说明当前验证十六进制、已知数据库盐附近及标记附近二进制候选。
另外，官方客户端二进制 SHA-256 为 `a1ca2063839833af48b15f1f9042399c71425fa37a369a4b50d7010b70fe2018`
时启用只读 CipherConfig 对象布局（详细依据见 [Linux CipherConfig 只读布局调查](../docs/linux-wcdb-layout.md)）。
不匹配时报告 `configProfile=unavailable`；对象读取不调用微信函数，不保存原始或解码后的缓冲区。
盐附近候选逐字节检查，累计最多验证 32768 个；达到上限明确报告，不将形状匹配当作密钥。
`[vvar]` / `[vvar_vclock]` 特殊内核数据映射不参与扫描；其他读失败按 errno 汇总。

取得密钥后，可用 `python3 -B -m bridge_linux.key_probe --verify-databases` 做一次性
数据库验收。该模式逐页验证 HMAC，解密并合并已提交 WAL 到匿名内存文件，
再将私有快照加载到内存 SQLite 检查 `quick_check`、会话表和文件传输助手消息结构。
单库快照预算为 256 MiB，仅输出完整性结果和计数；不显示密钥、正文或保存明文数据库文件，
不把密钥交给常驻桥，不代表普通权限启动器已经获得读取能力。
主库页 1 认证并解密后，逻辑页数之外的完整零尾页作为未使用的预分配空间计数，
不尝试 AES 解密；逻辑范围内的零页和任何非零页认证失败仍拒绝。
WAL 快照按最后已认证提交帧的数据库页数截断，不按物理预分配长度扩展。
页面认证失败会报告页号；SQLite 错误只报告枚举及已知分类，不输出原始错误文本。
验收保留全部数据库的 `ok`，并单独报告 `messageReadReady` 和 `filehelperReadVerified`。
常驻桥只排除明确的 contact/favorite/message FTS 搜索索引，消息主表仍执行原有
完整性检查；缺少会话库或消息主库密钥时拒绝准备监听快照。
FTS tokenizer 缺失不等于消息主表不可读，也不表示搜索功能已完成。
找到所有数据库密钥会提前结束扫描，`scan.stopReason=all_database_keys_verified`，
此时 `scanComplete=false` 仅表示无需继续遍历剩余映射。

```bash
/usr/bin/python3 -B -m unittest discover -s tests -p 'test_bridge_linux*.py' -v
python3 -B -m bridge_linux --self-check
python3 -B -m bridge_linux --atspi-status --atspi-chat '文件传输助手'
python3 -B -m bridge_linux --atspi-visual-status --atspi-chat '文件传输助手'
python3 -B -m bridge_linux --atspi-read-once --atspi-chat '文件传输助手'
python3 -B -m bridge_linux --atspi-send '鲸鲸 Linux 桥接自检 2026-12-07：文字发送测试。' --atspi-chat '文件传输助手'
python3 -B -m bridge_linux --atspi-send '鲸鲸 Linux 桥接自检 2026-12-07：文字发送测试。' --atspi-chat '文件传输助手' --resume-existing --submit-method mouse --confirm-send
python3 -B -m bridge_linux --atspi-clear-exact '鲸鲸 Linux 桥接自检 2026-12-07：文字发送测试。' --atspi-chat '文件传输助手'
WHALE_LINUX_BRIDGE_SEND=1 python3 -B -m bridge_linux --daemon
```

发送命令只有显式 `--confirm-send` 才会真正提交；没有该参数只做预检。
截图方向诊断只读当前前台微信，输出左右方向计数且不保存图片。文件传输助手中手机和电脑发送都可能位于右侧，不能把方向直接当作发送设备或自动回复依据。
`--submit-method mouse` 还会先激活属于同一微信 PID 的 X11 窗口，重新读取目标、
草稿和控件几何，按逻辑到物理坐标缩放后只点击一次。任何一项不一致都拒绝。

多账号未配置 `wechat.account` 时，daemon 只接受 `/proc/<pid>/fd` 或
`/proc/<pid>/maps` 能唯一证明的当前账号；不会按目录排序猜一个账号。
