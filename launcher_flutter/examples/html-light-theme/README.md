# 极简白 HTML 主题

此示例使用顶部导航、白色背景和紧凑状态表格，与潮汐工作台采用不同布局。除了真实宿主运行快照、状态事件、版本信息和十个原生业务页面入口，它还演示已声明 SDK 的运行启停、宿主外观更新、人设预设选择、桌面窗口与主题独立存储。提醒管理提供 HTML 列表、创建和取消；创建与取消逐次交由宿主确认，拒绝后保留输入。提醒列表会读取会话 ID 与正文，须声明 reminders.read；写入须声明 reminders.write。业务写操作由鲸鲸原生宿主逐次确认；没有声明的能力和拒绝授权仍需在主题中处理错误。

清单脚本完成首屏初始化后调用 `whale.theme.ready()`，供宿主确认候选界面可显示。HTML 不直接引用该脚本。

从仓库根目录启动浏览器模拟预览，或校验打包。

```sh
node scripts/theme-dev.js serve launcher_flutter/examples/html-light-theme 4174
node scripts/theme-dev.js validate launcher_flutter/examples/html-light-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-light-theme artifacts/html-light-theme.zip
```

打包工具仅打包清单声明的五个文件，不包含 README。浏览器预览中的状态和写入操作均为模拟，不会调用真实内核、修改启动器设置或连接微信；实际平台兼容、安装和持续切换仍需客户端验收。

资源与诊断面板在主题激活后展示表情目录、诊断脱敏计数和已安装插件列表，并经原生确认重扫表情。读取失败按业务独立显示，不阻止其他面板；完整资源管理、日志维护和插件安装仍有原生入口。需要声明 stickers.read/write、diagnostics.read、plugins.read。
