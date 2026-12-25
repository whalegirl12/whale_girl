# 鲸鲸 Linux 部署与验收

> 当前状态：Linux 运行时代码与部署入口已具备，但仓库当前不包含
> `linux/bridge-certification.json`，**尚未通过正式认证，不得发布 Linux 正式支持版本**。
> Docker、原生 systemd 与 Flutter 桌面按本文步骤部署；真实账号登录、收发、数据库回读、
> 二维码与网页桌面操作、开机启动、故障恢复、迁移和 168 小时稳定性仍需在目标实机逐项验收。
> 发布门禁见文末「发布认证」。

## 1. Profile

统一使用三种内部模式：

| Profile | 会话 | 微信归属 | Web | 网页桌面 |
| --- | --- | --- | --- | --- |
| `desktop` | `host-x11` 或 `xvfb` | attached 或 managed | 可选 | 可选 |
| `server-headless` | `xvfb` | managed | 必须 | 关闭 |
| `server-browser` | `xvfb` | managed | 必须 | 开启 |

Linux 配置写在现有 `config.json` 的 `linux` 节中。完整模板见
[`config/config.example.json`](../config/config.example.json)。

```json
{
  "linux": {
    "schemaVersion": 1,
    "profile": "server-headless",
    "session": "xvfb",
    "wechat": {
      "mode": "managed",
      "executable": "/usr/bin/wechat"
    },
    "browserDesktop": false,
    "stream": { "manager": "supervisor" },
    "web": { "enabled": true },
    "desktop": { "closeAction": "keep-running" },
    "ports": {
      "kernel": 8787,
      "web": 8788,
      "stream": 3001
    }
  }
}
```

配置冲突会直接报错，不会自动把虚拟会话改成用户桌面，也不会启动第二个微信。
`attached` 只能配合 `host-x11`；`xvfb` 会话必须使用 `managed` 微信。
`server-browser` 要求 `browserDesktop: true` 且 Web 开启，`server-headless` 不能开启网页桌面。

## 2. 统一 CLI

仓库内入口：

```bash
./linux/bin/whale-linux status
```

原生安装会建立 `/usr/local/bin/whale-linux`。

```bash
whale-linux init --profile server-headless --force
whale-linux doctor
whale-linux start
whale-linux restart
whale-linux reload
whale-linux status
whale-linux logs --component bridge
whale-linux diagnostics
whale-linux pairing
whale-linux backup -o /secure/whale-linux.tar.gz
whale-linux restore /secure/whale-linux.tar.gz --preflight
whale-linux control-status
whale-linux stop
```

`logs --component` 可为 `supervisor`、`kernel`、`bridge`、`web` 或 `stream`，`--lines` 默认 200。
`pairing` 生成网页控制台配对 Key，`pairing --revoke` 吊销旧 Key；`backup`、`restore`、
`migrate` 和 `control-*` 的用法分别见下文对应章节。命令输出 JSON；`start --foreground`
会同时把 Supervisor 日志直接写到终端，排障时使用，正常情况下用默认后台启动。

初始化示例：

```bash
# Ubuntu 桌面，连接用户当前 X11 会话和已打开的微信
whale-linux init --profile desktop --session host-x11 --wechat-mode attached

# Ubuntu 桌面，使用独立虚拟微信
whale-linux init --profile desktop --session xvfb --wechat-mode managed

# 原生服务器或 Docker
whale-linux init --profile server-headless --force
whale-linux init --profile server-browser --force
```

`start` 默认启动一个脱离终端的 Supervisor。排障时可前台运行：

```bash
whale-linux start --foreground
```

修改 `linux.profile`、session、端口或 restart 策略后运行：

```bash
whale-linux reload
```

`reload` 会短暂停止旧 session、内核、桥接和 Web，重新校验配置后再启动。
如果控制 socket/token 路径被改变，则拒绝进程内切换，要求从 systemd 或容器外层
重启，避免控制通道中途失效。

重复启动不会创建第二个 Supervisor。控制 socket 和 token 位于
`$XDG_RUNTIME_DIR/whale-girl/`，文件权限为 `0600`。

## 3. Ubuntu 桌面

前置条件：

- Ubuntu 24.04 x86_64。
- 官方 Linux 微信 `4.1.13.29`；安装包和 `wechat` ELF 都要自行核对 SHA-256，
  再写入认证记录。
- `DISPLAY` 和 `DBUS_SESSION_BUS_ADDRESS` 指向当前图形会话。
- AT-SPI、`xprop`、`xwininfo` 和 Qt accessibility 可用。
- 系统 Python 3 及桌面运行库（GTK 3、AT-SPI、x11-utils 等）。

### 预构建归档（tar.gz）

Linux 发布产物是 gzip 压缩的 tar 包，不是 ZIP。`whale-linux-desktop-V.tar.gz` 用于桌面，
`whale-linux-server-V.tar.gz` 用于原生服务器；基础名带 `-slim` 的是精简包（如
`whale-linux-server-V-slim.tar.gz`），使用系统 Node.js（要求 ≥22）而不携带包内 Node.js。
完整包内置 Node.js 24.24.0，所有 Linux 归档都
携带 `runtime/ffmpeg/bin/ffmpeg`（FFmpeg 9.1）。下载后先用 `SHA256SUMS.txt` 或同名的
`.sha256` 文件核对完整性，再解压到保持可写的目录。

桌面归档保留完整目录结构，入口是
`launcher_flutter/build/linux/x64/release/bundle/whale_launcher`。启动器通过包内
`linux/bin/whale-linux` 启动并连接 Supervisor，因此仍需满足上面的图形会话、微信与系统
Python 依赖。首次运行先在同一目录执行 `./linux/bin/whale-linux doctor`，按输出修复缺项；
随后从启动器或 `./linux/bin/whale-linux start` 启动。

服务器归档的使用方法见第 4 节；命名、校验和与发布门禁见仓库 `docs/打包与签名.md`。

`host-x11 + attached` 只附着用户已启动的微信：

- Supervisor 不重启、不终止用户微信。
- 桥接退出只停止鲸鲸自身。
- 人工接管、草稿、焦点或标题不一致时暂停自动写入。

需要随图形登录自启动时：

```bash
installer/linux/desktop/install-user-service.sh
systemctl --user start whale-girl.service
```

关闭 Flutter 时读取 `linux.desktop.closeAction`：

- `keep-running`：runtime 留在后台。
- `stop-runtime`：通过控制 socket 停止 runtime。
- `ask`：关闭时选择继续后台运行或停止 runtime；取消确认则保留窗口。

Linux Flutter 的 data 目录由 `WHALE_DATA_HOME`、`XDG_DATA_HOME` 或
`$HOME/.local/share/whale-girl` 决定；内核端口从同一份 `config.json` 的
`linux.ports.kernel` 读取，不再固定使用 8787。

本地 desktop 配置可让 Supervisor 和 Flutter 同时设置 `WHALE_DESKTOP_IPC=1`，重启两者后试用[本地套接字](架构总览.md#本地连接)。此模式要求关闭 Web、远程访问并取消指定 `WHALE_BOT_URL`。服务端和容器继续使用原有 HTTP 配置。恢复时取消该变量并重启两者。

## 4. 原生服务器

从服务器版归档解压后的根目录，或仓库源码根目录执行安装：

```bash
sudo WHALE_SERVICE_USER=whale-girl \
  installer/linux/server/install.sh
```

安装器创建专用服务用户、`/opt/whale-girl`、`/etc/whale-girl`、
`/var/lib/whale-girl` 和 systemd unit，并通过 `apt` 安装 Python、AT-SPI、Xvfb、Openbox、
PulseAudio、ffmpeg 等运行依赖（需要能访问 Ubuntu 软件源）。它只设置新建的配置/数据目录
属主，不会递归重写授权的微信账号数据。完整归档自带 Node.js 24.24.0，精简归档要求系统已装
Node.js ≥22。

安装后的管理命令使用 `sudo whale-linux ...`，由包装脚本切换为服务用户，
继承与 systemd 相同的配置、数据和 socket 路径。网页停止业务保留管理通道，
CLI `stop` 和关闭窗口时的 `stop-runtime` 才关闭整个 runtime。

默认备份用于迁移；`whale-linux backup --same-machine` 额外包含本机桥接游标、
发送队列和核对记录。恢复及进程重启后自动发送保持暂停，需通过
`control-recover` 的实际状态检查；网页「微信与登录」也提供接管、释放和恢复入口。
网页恢复对归档内 Linux 运行配置的核对规则见第 7 节。

首次运行前：

1. 确认服务用户能只读访问授权的微信账号目录。
2. 运行 `sudo whale-linux doctor`。
3. 启动 `systemctl enable --now whale-girl.service`。
4. 用 `sudo whale-linux pairing` 取得临时控制台配对 Key。
5. 打开 `http://127.0.0.1:8788/`；远程访问必须放在 HTTPS 或可信反向代理后。

服务使用 `NoNewPrivileges`、`PrivateTmp`、`ProtectSystem=strict` 和显式
`ReadWritePaths`。systemd 只管理 Supervisor，内核、桥、Web 和串流仍由
Supervisor 管理，避免双重重启。

## 5. Docker

### 首次安装

准备 `linux/amd64` 的 Docker 引擎和支持 `up --wait --wait-timeout` 的 Compose 插件。Windows 使用 Docker Desktop 的 Linux 容器模式。下载源代码并解压，在能看到 `compose.yaml` 的目录操作。首次构建需联网访问镜像仓库、Ubuntu 软件源和微信官方下载站。宿主无需安装微信、Node、Python 或图形桌面。

**已有旧版容器的用户请先[核对项目名和数据卷](#docker-upgrade)。** 全新安装默认使用可视化版，支持在管理页操作微信。只需要网页配置和扫码时，可以在首次启动前于根目录创建 `.env`，写一行 `WHALE_EDITION=headless` 选择轻量版。两版都通过 Xvfb 运行微信。

- Windows 双击 `docker-start.cmd`。
- Linux 运行 `sh docker-start.sh`。
- 也可以直接运行以下命令。第一条等待服务健康，第二条生成配对密钥。使用脚本并已按 `Y` 生成密钥时无需重复执行。

```bash
docker compose up -d --build --wait --wait-timeout 240
docker compose exec whale-girl whale-linux pairing
```

### 连接控制台

1. 打开脚本显示的地址，默认 `http://127.0.0.1:8788/`。复制终端中 `pairingKey` 的值，去掉引号，粘贴到网页并连接。重新生成会让旧密钥失效，容器重建后如需配对，请再运行上面的第二条命令。不要把密钥发到聊天、截图或日志中。
2. 配对后进入「微信与登录」。如果显示「等待点击登录」，点击「登录当前账号」，
   再在手机微信确认；也可点击「切换为扫码登录」后显示二维码。
   显示「等待扫码」时点击「显示登录二维码」，使用手机微信扫码并确认。
   二维码只裁取微信窗口中的码区，不缓存完整桌面截图。手机确认后刷新登录状态。
3. 可视化版点击「打开微信画面」，自动申请独占控制并暂停自动操作；在同一页面
   点击微信按钮或处理弹窗。轻量版不显示此入口，也不启动串流组件。
4. 操作结束点击「关闭并释放控制」，再点击「检查并恢复自动操作」。关闭页面、
   连接中断或配对失效后，画面会话最多保留 90 秒；服务每 2 秒检查控制权。
   释放后必须通过恢复检查，避免直接与自动发送同时操作。

<a id="docker-upgrade"></a>

### 保留数据、切换版本与更新

- **旧安装迁移**。运行 `docker compose ls -a` 核对原项目名。以前直接用 `-f installer/linux/docker/docker-compose.*.yml` 启动时，默认项目名通常是 `docker`。新入口默认项目名为 `whale-girl`。先备份，再用旧命令正常停止服务，在根目录 `.env` 中设置 `COMPOSE_PROJECT_NAME=原项目名`，同时沿用原版型、端口和 PUID/PGID，再运行启动脚本。切勿让两个容器同时写入同一份微信数据。若看起来像全新安装，请先检查项目名和卷，保留原卷。
- **切换版型**。将根目录 `.env` 中的 `WHALE_EDITION` 改为 `headless` 或 `browser`，重新运行启动脚本。保持同一项目名，两版共用 `/config` 与 `/data` 命名卷。切换会中断当前会话，建议先结束人工操作。
- **停用与更新**。用 `docker compose stop` 正常停止，用 `docker compose start` 恢复。更新源码后重新运行启动脚本即可。`docker compose down` 保留命名卷，**不要加 `-v`**。下载新版源码后记得保留原 `.env`。
- **自定义设置**。按需复制[配置示例](../installer/linux/docker/release.env.example)到源码根目录并命名为 `.env`。端口冲突或 Windows 提示禁止访问套接字时，可设置 `WHALE_CONSOLE_PORT=18788`，再重新启动。用 `docker compose port whale-girl 8788` 查看实际地址。
- **构建报错**。若提示微信包校验失败，官方可能已更新同名文件。请更新源码获取已验证的新版本，或用 `WECHAT_DEB_URL` 指向自备的同版本缓存，并用 `WECHAT_DEB_SHA256` 提供与之匹配的校验值，保留校验。当前目标版本为 `4.1.13.29`；仓库 Compose 默认值登记的官方安装包 SHA-256 是 `d5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b`，ELF 的 SHA-256 与只读布局见仓库 `docs/linux-wcdb-layout.md`。若等待超时，先执行 `docker compose ps` 和 `docker compose logs --tail 60` 排查。若不识别 `--wait`，请升级 Compose 插件。

### 发行压缩包

发布流水线还会生成 `whale-docker-V.tar.gz`（完整部署包）和 `whale-docker-V-slim.tar.gz`
（仅含 `docker-update.*` 升级脚本与 `docker-images.json` 的升级包），校验值见 `SHA256SUMS.txt`。完整包解压后按包内
`README.md` 运行 `docker-start.cmd` 或 `sh docker-start.sh`；精简包解压到单独目录，在原部署
目录调用新版 `docker-update.cmd` 或 `sh <解压目录>/docker-update.sh`。升级只切换并回退镜像，
不替代数据备份；镜像摘要和候选/正式包的规则见仓库 `docs/打包与签名.md`。

### 远程访问与运行约束

远程服务器可用 SSH 转发访问管理端口：

```bash
ssh -L 8788:127.0.0.1:8788 user@server
```

约束：

- 目前只承诺 `linux/amd64`。
- Compose 已内置微信 deb 的 SHA-256。browser 默认固定 Selkies Ubuntu 26.04 基础镜像
  digest，自定义时也应指定已核对的 digest。headless 基于 Ubuntu 24.04。
- Docker 默认只公布绑定 `127.0.0.1` 的管理端口；串流端口不映射到宿主。
- 不挂载宿主 X11 socket、Docker 控制 socket 或个人桌面。
- `PUID/PGID` 只修正 `/config`、`/data` 挂载根目录，不递归 chown。
- browser 模式复用 Supervisor 创建的同一个 Xvfb；Selkies 不新开显示服务。
- 原生与 Docker browser 都设置 `WHALE_STREAM_MANAGER=supervisor`，让同一个
  Supervisor 管理 Selkies，复用私有 Xvfb、D-Bus 和临时目录。
- Xvfb 会话同时管理私有 PulseAudio，微信、桥接和 Selkies 继承同一音频 socket；
  宿主桌面的音频服务不受影响。

原生服务器先安装与目标系统兼容的 Selkies 二进制及其依赖，再运行
`installer/linux/selkies/install.sh`。该脚本为主服务安装 browser 模式的 systemd
drop-in；重启主服务后从已配对的管理页面打开微信画面。
不再额外启动一个脱离主服务私有显示会话的串流服务。

两种 Docker 和原生 Linux 共用同一验收脚本，不触发消息发送：

```bash
python3 -B installer/linux/verify-runtime.py --expect-profile server-headless --require-qr
```

Docker 内通过 `docker compose exec whale-girl`
执行同一命令；browser 的预期 profile 换为 `server-browser`。二维码已被扫码或
已经登录时不要加 `--require-qr`，登录后可使用 `--require-login`。通过这些检查
仅证明部署和登录界面链路，真实收发、数据库回读和七天稳定性仍需单独验收。

## 6. 控制权与发送

Unix socket 只接受白名单动作。人工接管使用带 owner、epoch 和过期时间的租约：

```bash
whale-linux control-claim --owner web
whale-linux control-release --owner web
whale-linux control-recover --owner cli
```

释放、超时、桥崩溃或服务重启都会进入恢复检查。账号、目标、焦点、草稿、
队列和控制权全部重新核对前，自动发送保持暂停。

发送状态：

- `pending`：允许在人工确认目标后继续。
- `sending`：提交边界已写入，禁止第二个写者。
- `confirmed`：数据库新增本人消息与发送前游标、正文/气泡匹配。
- `uncertain`：没有唯一回读证据，永不自动重发。

输入框清空、AT-SPI 返回成功或窗口状态变化都不能单独产生 `confirmed`。

## 7. 备份、恢复与迁移

```bash
whale-linux backup -o /secure/whale-linux.tar.gz
whale-linux restore /secure/whale-linux.tar.gz --preflight
whale-linux restore /secure/whale-linux.tar.gz --confirm
whale-linux migrate /secure/source.tar.gz \
  --source windows --target docker
```

默认备份包含配置、人设、记忆、插件、用户资产和运行时恢复记录，不包含：

- API Key、配对令牌、微信登录凭据
- 二维码
- socket、PID、运行锁和人工控制租约
- 日志和递归备份

恢复先校验归档版本、路径、符号链接、条目列表和 SHA-256，再写入目标。
成功恢复后 `restore-state.json` 要求重新做账号、授权和队列核对，不自动发送。

`migrate` 当前**只做预检**，返回目标 profile、兼容性、警告和阻断项，不写出目标实例，
也不替代备份与恢复。预检通过后，在目标端用 `restore` 或网页「系统与备份」恢复，并重新确认
模型、账号、插件和权限。支持的有向路径：`windows → ubuntu-desktop`、`windows → docker`、
`ubuntu-desktop → docker`、`docker → native-server`、`native-server → docker`，以及
`docker-headless ⇄ docker-browser`（两个方向）。

网页端的备份预检、恢复和迁移预检只接受位于 `WHALE_DATA_HOME` 内的归档路径；CLI 的
`backup -o` / `restore` 可处理任意本机路径。网页恢复会先核对归档中的 `linux` 运行配置，
与当前实例不一致时返回冲突，要求先单独调整运行配置并重启，再恢复业务数据。

## 8. Web 控制台

Linux 复用 `tools/remote-console/` 页面的鉴权、Origin、CSRF 和设置白名单，
只把平台适配层替换为 `linux-adapter.js`：

```bash
WHALE_LINUX_RUNTIME=1 \
WHALE_CONSOLE_PORT=8788 \
node tools/remote-console/server.js --linux
```

新增页面包括：

- 微信与登录：区分点击登录、扫码和手机确认；继续受管账号登录、切换二维码、重启受管微信。
- 系统与备份：查看 profile、组件状态、创建脱敏备份、预检归档和 systemd 自启动。
  保存 Linux 运行配置后会显示“应用 runtime 配置”，确认后调用同一 `reload` 流程。
- 插件市场：Linux Web 可枚举、启停和卸载已安装插件；在线市场下载和需要完整系统
  权限的插件授权仍由本地启动器/CLI 流程完成。

二维码只从当前微信窗口裁剪二维码区域，在内存中返回；不缓存、不写日志。
若 OpenCV、NumPy 或 GDK 不可用，接口明确返回 `qr_detector_unavailable`。

## 9. 验证命令

Windows 开发机可运行：

```powershell
python -B -m unittest discover -s tests -p 'test_bridge_linux*.py' -v
node tests/linux-runtime-supervisor.test.js
node tests/linux-runtime-control.test.js
node tests/linux-profile-contract.test.js
node tests/linux-web-console.test.js
node tests/linux-deployment.test.js
node tests/linux-certification.test.js
node tests/linux-inbound-contract.test.js
node tests/remote-console-loopback.test.js
cd launcher_flutter
flutter analyze
flutter test test/linux_runtime_client_test.dart test/launcher_api_loopback_test.dart
```

Linux 实机还需要：

```bash
dbus-run-session -- xvfb-run -a \
  python3 -B -c "from bridge_linux.session import probe_environment; print(probe_environment().as_dict())"
```

以及真实微信登录、授权私聊、群聊 @、图片、表情、语音、网页桌面双客户端互斥、
系统重启、Docker 卷迁移和七天稳定性验收。

在 Windows 上运行 `test_bridge_linux*.py` 会跳过 Linux 专用用例（涉及 AT-SPI、真实 X11 等），
因此那部分通过数不能当作 Linux 实机结果；须在 Ubuntu 24.04 x86_64 上复跑。

## 10. 发布认证

发布前在冻结的候选提交上生成 `linux/bridge-certification.json`，至少记录：

- 40 位候选 commit
- 微信版本 `4.1.13.29`
- deb 和运行 ELF SHA-256
- 不少于 168 小时的连续运行时间窗
- Ubuntu X11、Wayland/XWayland、Ubuntu Xvfb、原生服务器、两种 Docker
- 故障恢复、六条迁移和环境证据
- 每个 required 功能的脱敏证据文件 SHA-256

仓库当前**不包含** `linux/bridge-certification.json`，`linux/feature-parity.json` 中仍有
`backend-only` 和 `certification-required` 的必需功能。因此下面的门禁当前预期失败，
`.github/workflows/linux.yml` 的 `package-server` 也会被 `certification` 任务挡住；
这是有意设置的发布门禁。不要手写占位认证绕过它，应先在目标实机收集证据。

门禁：

```bash
node linux/scripts/check-bridge-certification.js \
  --binary /usr/bin/wechat \
  --package /secure/wechat-4.1.13.29.deb
```

以下任一情况都失败：

- 功能清单仍是 `backend-only`、`certification-required` 或 `not-implemented`
- 运行二进制或安装包哈希不一致
- 时间窗不足七天
- 环境、迁移或恢复证据缺失
- 认证 commit 与 HEAD 不一致

仓库没有占位认证文件；Linux 正式支持状态必须在实机证据齐备后再标记。
