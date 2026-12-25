# 开发和打包 HTML 主题

当前工具适用于 Schema 1 纯配色、局部 HTML 和完整 HTML 主题。先复制 [完整示例](../examples/html-full-theme)，修改 plugin.json 与 theme.json 的 id、名称和版本，保持两个 id 一致。布局入口是 ui/index.html，样式和图片通过相对路径加载，ui.script 由宿主加载后执行，HTML 不要再重复引用该脚本。

在仓库根目录运行以下命令，只需要 Node 22 或更新版本，无需安装 npm 依赖。

```sh
node scripts/theme-dev.js validate launcher_flutter/examples/html-full-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-full-theme artifacts/my-theme.zip
node scripts/theme-dev.js serve launcher_flutter/examples/html-full-theme 4173
```

输出目录需要预先存在。为避免覆盖已有主题包，打包工具拒绝覆盖已有文件。工具只打包声明的文件，README、浏览器预览文件和其他源码不会进入 ZIP。它检查资源路径、链接、文件存在性、重复声明、类型、UTF-8 和体积限制。宿主的导入校验仍是安装兼容性的最终判断，当前工具不代替完整 Flutter 协议校验。

## 浏览器预览

开发时可创建独立 preview.html，复制入口 HTML 的结构，在 body 末尾按顺序加载 [mock-sdk.js](../examples/theme-dev/mock-sdk.js) 和主题 app.js。模拟 SDK 提供应用与运行状态读取、事件模拟、首屏就绪、原生导航，以及内存版的运行控制、设置读写、人设选择、提醒列表与创建/取消和主题存储操作。运行控制、人设选择和设置更新会派发 `whale-preview:operation` 事件，主题可用 `whalePreview.onOperation()` 观察；模拟环境不会执行真实内核操作，也不模拟宿主权限确认、拒绝或写入失败。不要将预览脚本加入发布清单。

完成首屏初始化后调用 `await whale.theme.ready()` 通知宿主。浏览器模拟环境会立即确认该通知。

```html
<script src="../theme-dev/mock-sdk.js"></script>
<script src="ui/app.js"></script>
```

路径按 preview.html 所在位置调整。打开浏览器控制台可以模拟运行状态变化和观察原生页面请求。

```js
whalePreview.setRuntime({running: true, ready: true});
window.addEventListener('whale-preview:navigate', event => console.log(event.detail.page));
```

`serve` 只监听本机 127.0.0.1，自动注入模拟 SDK 和清单脚本，每秒检查声明文件内容变化并重新加载页面。源码不会被修改，停止服务器使用 Ctrl+C。开发服务器只提供声明的文件，README 不对外提供。当前使用整页刷新，组件状态不会保留。文件校验暂时失败时继续编辑修正，版本轮询恢复后会重新加载。

模拟环境不会启动内核、连接微信或编辑真实配置，桌面资源加载和平台行为仍需在鲸鲸内测试。

## 安装及发布

在鲸鲸的「插件市场」页选择「从本地安装…」导入主题 ZIP，检查主题信息并安装；随后在「外观与主题」页选择并应用该主题。初次应用前确认来源可信。用原生恢复入口验证发生错误后仍可管理主题。只有 HTML、CSS 和 JavaScript 的变更无需编译 Flutter。

鲸鲸仅使用 Schema 1。完整主题清单应声明 `minAppVersion: "4.9.0"`，省略功能插件专用的 `provides` 和 `calls`。清单、资源、HTML 布局、SDK 权限与打包校验以本目录的 [主题包协议](theme-packages.md)、[主题 SDK](theme-sdk.md) 和 [SDK 操作说明](theme-sdk-operations.md) 为准；主题制作与投稿流程另见 WG-plugins 的 [主题作者指南](https://github.com/Muzi0336/WG-plugins/blob/main/scripts/skills/whale-plugin-author/references/authoring.md) 与 [投稿指南](https://github.com/Muzi0336/WG-plugins/blob/main/docs/submission.md)。

同一 ID 的更新需要提高主题版本号，保留 ZIP 与测试记录。本地目录下载、校验失败保留旧版、成功升级和恢复上一版由自动化回归覆盖；本地模拟目录测试不等于正式在线市场安装或更新验收。

## 生成可独立开发的主题工程

在仓库内只运行一次：

```sh
node scripts/theme-dev.js init ../my-html-theme full
```

目标目录名就是主题 ID，必须使用小写字母、数字和连字符，目录已存在时拒绝覆盖。可选择以下模板，全部使用 `schema: 1`：

| 参数 | 内容 | 最低宿主 |
|---|---|---|
| `minimal` | 最简完整 HTML 界面与 SDK 就绪流程 | 4.9.0 |
| `color` | 纯颜色令牌，不含 HTML 或 JavaScript | 4.5.0 |
| `partial` | 状态页替换、设置页叠加，其余保留原生 | 4.5.0 |
| `full` | 潮汐工作台完整界面 | 4.9.0 |
| `light` | 极简白完整界面，名称表示视觉风格 | 4.9.0 |

工程包含声明资源、清单和 `.whale-dev` 本地工具，生成后不依赖鲸鲸仓库、Flutter 或 npm 安装：

```sh
cd ../my-html-theme
node .whale-dev/theme-dev.js serve . 4173
node .whale-dev/theme-dev.js validate .
node .whale-dev/theme-dev.js pack . ../my-html-theme.zip
```

工具目录不会进入主题 ZIP。独立工程的生成、预览 HTTP、校验及打包由 `theme-project-init.test.js` 覆盖；这证明工具可脱离仓库运行，不等于真实第三方作者或桌面客户端已验收。
