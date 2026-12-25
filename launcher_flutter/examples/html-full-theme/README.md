# HTML 完整主题示例

此目录是 schema 1 完整主题的可读源文件。它使用相对链接加载 CSS 和 SVG，通过 `window.whale` 读取版本与运行状态，显示微信桥接与微信连接状态，并在 HTML 内读取和选择人设预设、切换共用深浅色设置。侧栏在 HTML 内切换概览、人设、提醒、桥接和外观面板，选中页与宿主导航状态同步；其余功能和完整设置打开原生页面。业务写入需要声明权限并由宿主逐次确认，拒绝或失败会显示结果并允许重试。

`theme.json` 的 `ui.script` 指定 `ui/app.js`，由宿主在页面加载完成后执行。HTML 不再重复引用这个脚本，避免重复初始化及变量重复声明。直接在浏览器打开 HTML 只能预览外观；SDK 交互需要鲸鲸宿主。

目录不是可直接安装的 ZIP。打包时，ZIP 根目录必须按原样包含 `plugin.json`、`theme.json` 和 `ui/` 目录。不要加入此 README 或额外未声明的文件，否则当前包校验器会拒绝它。

主题 SDK 与 schema 的准确接口及限制见 [`../../docs/theme-sdk.md`](../../docs/theme-sdk.md) 和 [`../../docs/theme-packages.md`](../../docs/theme-packages.md)。

提醒面板在主题激活完成后再读取列表，创建与取消需要 reminders.write 和宿主逐次确认。操作失败保留输入，可刷新后重试。提醒内容、会话 ID 按 reminders.read 权限读取，不包含额外聊天记录或凭据。

资源与诊断面板在主题激活后展示表情目录、诊断脱敏计数和已安装插件列表，并经原生确认重扫表情。读取失败按业务独立显示，不阻止其他面板；完整资源管理、日志维护和插件安装仍有原生入口。需要声明 stickers.read/write、diagnostics.read、plugins.read。
