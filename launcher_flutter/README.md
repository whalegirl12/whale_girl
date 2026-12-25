# 鲸鲸 Flutter 启动器

当前源码版本为 `4.9.0`（`package.json` 与 `launcher_flutter/pubspec.yaml` 一致）。
Windows 安装包入口已切换到 Flutter；仓库根的旧 WPF 源码停止功能维护，仅保留作历史参考。
Linux 平台工程继续保留，macOS 只保留应用壳（当前没有 macOS 微信桥接，界面会明确显示不可用）。

Windows 运行包保留 `WhaleLauncher.exe` 名称，DLL 放在 EXE 同级，Flutter 资源放在
`launcher_runtime/`，用户数据仍只在 `data/`。语音设置与发送使用包内 Python/WinRT，
不需要 .NET 桌面运行时。

## 当前功能

- 11 个页面入口（状态、人设、表情包、语音发送、朋友圈、主动与提醒、微信桥接、诊断、
  插件市场、外观与主题、设置），支持完整侧栏与紧凑侧栏；窗口初始大小按屏幕可见区域自适应，
  最小 `880x508`。顶栏、底栏和侧栏尺寸使用 `lib/ui/tokens/launcher_tokens.dart` 的 token。
- 内核与桥接控制：Windows 由启动器管理内核与 Python 桥接；Linux 通过 Runtime Supervisor
  的 Unix 控制套接字启动/停止；macOS 不提供微信桥接。普通停止只清理启动器自有进程，
  检测到外部内核时只连接。
- 在线配置与离线配置：离线配置复用宿主 `launcherSnapshot.js`，串行保存并保留宿主校验与
  配置优先级；内核不可用时限制探测等待并短暂复用状态缓存。设置字段由
  `assets/config/windows-settings.json` 定义，改动时需同步核对内核默认值、读取路径和保存接口。
- 人设、记忆与知识库：知识库管理在**人设页的「上下文与记忆」分区**（`KnowledgePanel`），
  支持按聊天教学、全局/个人/群聊作用域和 UTF-8 TXT/Markdown 导入；后端 `/api/knowledge*`
  仍只允许本机回环。设置页不再渲染知识库面板。自动记忆只读取当前聊天中当前说话人的内容，
  不存在跨会话共享池。
- 表情包：单图标注、按含义选图、整类或多选制包、本地 ZIP 导入和表情包市场（独立
  `index-stickers.json`）。说明见 [表情包制作与分享](../docs/表情包制作与分享.md)。
- 插件与主题：插件市场读取真实 `index-v5.json`，支持镜像下载、大小与 SHA-256 校验、本地 ZIP
  安装、设置、启停、卸载和可回滚快照。“从本地安装…”在插件市场页；已安装主题在「外观与主题」
  页切换与恢复。主题是独立的 `kind: "theme"` 包，支持全局颜色/字体/尺寸 token、HTML/动态壁纸、
  声明式 Flutter Widget、Dart Flutter Widget、HTML 页面、包内脚本与主题 SDK 权限。
- 状态、提醒、朋友圈、诊断与更新检查均已接线；更新检查优先读取正式 Release 清单并短暂复用
  成功结果，应用版本读取安装目录 `package.json`。具体平台能力以 `lib/platform/` 的实现为准。
- 系统拒绝写入原 `data/plugins` 时自动回退到用户可写目录，原配置目录仍优先读取。

## 主题开发文档

- [统一主题包协议](docs/theme-packages.md)：清单、资源限制、HTML 布局、顶栏与预览图。
- [开发和打包 HTML 主题](docs/theme-development.md)：校验、打包、浏览器预览与主题工程模板。
- [HTML 主题 SDK](docs/theme-sdk.md) 与 [SDK 操作说明](docs/theme-sdk-operations.md)：接口、事件、
  权限、原生确认、错误与验证边界；编辑器类型声明见 [`docs/whale.d.ts`](docs/whale.d.ts)。
- [业务页面与主题接口映射](docs/theme-business-interfaces.md)：各原生页面已实现的主题能力与限制。
- 示例：`examples/html-full-theme`、`html-light-theme`、`html-minimal-theme`、
  `html-partial-theme`、`color-theme`。校验与打包命令见开发文档。

## 验证

在 `launcher_flutter/` 目录运行静态检查和测试：

```powershell
flutter analyze
flutter test
node scripts/test-local-configuration.cjs
```

在仓库根目录还需要运行：

```powershell
node tests/flutter-settings-contract.test.js
node scripts/check-layers.js
```

在本目录运行 `node scripts/test-local-configuration.cjs` 不需要 Flutter，验证离线配置的读取与
串行保存。

## Windows 构建

从仓库根目录构建 Windows 启动器，版本读取本地 `package.json`：

```powershell
$launcherVersion = (Get-Content package.json -Raw | ConvertFrom-Json).version
pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version $launcherVersion
# Flutter 不在 PATH 时，另传 -Flutter 'C:\path\to\flutter.bat'
```

需要 Flutter SDK、Visual Studio C++ 桌面构建工具、Windows SDK 和 PATH 中的 `nuget.exe`。
脚本临时设置 `pubspec.yaml` 的构建版本，结束后恢复原文件，并检查产物版本与运行资源。
发布构建使用 `flutter build windows --release --no-tree-shake-icons`（动态 Flutter Widget 主题
需要 `--no-tree-shake-icons`；WebView 依赖需要 `nuget.exe`）。

产物目录为 `build/windows/x64/runner/Release/`。运行或分发时保留完整目录，包括 EXE、同级 DLL
与 `launcher_runtime/`，不要只把 EXE 复制到别处。安装包、签名与烟测由
[GitHub Actions 工作流](../docs/打包与签名.md)构建，不在本机构建。

## 验证边界

Flutter 单元/组件测试、JavaScript SDK 契约测试和 Windows release 构建只证明对应的自动化路径。
它们不能替代桌面端真实启动、人工点击冒烟、安装包安装、真实微信 UIA/收发联调，也不能证明
Linux/macOS 原生 WebView、输入法、音频与安装环境已经验收；假 API 与隔离数据目录的测试不等同
真实微信发送验证。Linux 的账号、真实收发与长期稳定性认证要求见
[Linux 部署与验收](../docs/linux-deployment.md)。

历史 WPF 参考截图保存在 `.preview/wpf/`，仅用于历史视觉对照。
