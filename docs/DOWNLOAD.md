# 下载鲸鲸（Download）

## 官方下载

**官方安装包渠道 [GitHub Releases](https://github.com/whalegirl12/whale_girl/releases)**

迁移前安装的启动器仍会从旧仓库检查更新。请从上面的新仓库手动下载已发布的 Windows 安装包并覆盖安装一次。覆盖前请备份配置和数据。若安装的是临时预览版 4.99.99，改用正式版也需要手动下载。

| 文件 | 说明 |
| --- | --- |
| `whale-girl-<版本>-setup.exe` | Windows 安装包；当前源码的打包流程内置 Node、CPython 3.12 与 Flutter 运行库，无需另装运行环境 |
| `whale-girl-<版本>-slim.exe` | Windows 精简升级包。复用原安装目录的 Node 和 Python，保留新版启动器及配套 Flutter 文件。首次安装、切换目录或修复运行库请用完整包 |
| `SHA256SUMS.txt` | 安装包的 SHA-256 校验值 |

## 本地源码与覆盖安装

源码当前开发版本以根目录 `package.json` 为准，不等于同版本安装包已经公开发布；已公开发布版本以 [GitHub Releases](https://github.com/whalegirl12/whale_girl/releases) 和根目录 `release-manifest.json` 为准。Windows 主线更新记录见 [docs/CHANGELOG.md](CHANGELOG.md)，Linux 与 Docker 使用独立版本线（[Linux](linux/CHANGELOG.md) / [Docker](docker/CHANGELOG.md)）。请核对 Release 标签、附件版本和校验值，不按源码版本猜测下载地址。

当前源码中的安装向导支持再次运行安装包：默认沿用原目录，也允许选择新目录。覆盖前备份 `data/` 和 `config.json`；更换位置后需自行迁移配置与数据。启动器需要同级 DLL 和 `launcher_runtime/`，不要单独移动 `WhaleLauncher.exe`。

Linux 提供 Flutter Linux 工程、统一 Runtime Supervisor、`bridge_linux/`、systemd 与 headless / browser Docker；正式支持仍要求在 Ubuntu 24.04 和目标微信版本上完成实机认证。macOS 微信桥接当前不可用，不把源码支持等同于已验证的发行包。部署与验收见 [Linux 部署说明](linux-deployment.md)。

## 分平台检查更新

Windows 启动器会先检查运行库标识和关键文件。旧版本缺少标识、运行库不匹配或没有精简包校验值时，自动选择完整包。下载后校验失败会停止安装。

Linux 桌面端只提示有桌面文件的版本。服务端运行 `whale-linux check-update`，Docker 在部署目录运行 `docker compose exec whale-girl whale-linux check-update`。两者显示当前版本、最新正式版及对应下载地址，不自动重启服务。Docker 完整包用于在线部署，解压后运行 docker-start.cmd 或 docker-start.sh。升级时在原部署目录调用精简包中的 docker-update.cmd 或 docker-update.sh，保留 .env 和原有数据卷。请先核对 SHA256SUMS.txt 并备份数据。升级失败会尝试恢复旧镜像，镜像回退无法撤销应用已经写入的数据。源码开发者可以使用 docker compose up -d --build。

## 代码签名

当前发行包**尚未签名**，Windows 会提示「未知发布者」。签名申请与策略见 [docs/CODE_SIGNING_POLICY.md](CODE_SIGNING_POLICY.md)。

### 校验下载

```powershell
Get-FileHash .\whale-girl-<版本>-setup.exe -Algorithm SHA256   # 将 <版本> 替换为下载文件版本，对照 SHA256SUMS.txt
```

## 其它安装方式

想自己跑源码（macOS / Linux / 想改代码）见 [CONTRIBUTING.md](../CONTRIBUTING.md)，
需要 Node.js 22+（推荐 24.24.0）；接微信还需要 Python 3.12。
