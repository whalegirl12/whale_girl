# Windows x64 便携运行库

本目录随 Git 仓库提交，启动器、桥接和 Windows 安装包直接使用：

- `node.exe`：Node.js 24.24.0，许可见 `NODE-LICENSE.txt`。
- `python/`：CPython 3.12.10 embeddable 与桥接依赖，许可见 `python/LICENSE.txt` 和各包的 `dist-info`。
- `ffmpeg/bin/ffmpeg.exe`：FFmpeg 9.1，仅用于微信图片转换；构建信息见 `ffmpeg/build-info.json`，来源和许可见 `docs/NOTICE.md` 及 `docs/licenses/FFmpeg-LGPL-2.1.txt`。
- `manifest.json`、`runtime-id.txt`：组件版本、指纹及精简升级包匹配标识。
- `files.sha256.json`：所有随仓库分发文件的 SHA-256，用于发现缺文件和意外修改。

在仓库根目录运行 `runtime/node.exe scripts/runtime-integrity.js` 可离线核对。旧的 `scripts/setup-runtime.ps1` 入口也只核对并使用本目录，不再下载或覆盖运行库。

只有更新运行库时才运行 `scripts/build-runtime.ps1`；默认复用本目录 FFmpeg，也可通过 `-FFmpegExe` 指定已验证的新产物。脚本结束时重新生成文件清单。准备完成后提交本目录及相关脚本，CI 不再构建、下载或缓存 Node、Python、FFmpeg。

`wheelhouse/`、`dotnet/`、`vb-cable/`、Python 字节码与 `python/Scripts/` 不纳入本运行库。Scripts 中 pip 生成的命令入口可能包含准备机器路径，桥接使用 `python/python.exe` 直接导入依赖。VB-CABLE 仍由安装包流程单独准备。

本目录是 Windows x64 二进制；Linux、Docker 的运行库继续由各自的平台流程准备。

运行库使用 `scripts/prune-runtime.js` 的保守裁剪规则，移除 PyWin32 帮助和示例、NumPy f2py/头文件/开发链接文件，以及已卸载构建工具的元数据；许可证保留。`pythonwin` 中的 `win32ui`、NumPy 数学库和运行时模块继续保留。准备脚本自动执行相同规则，避免下一次更新重新带回开发文件。
