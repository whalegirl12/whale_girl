# HTML 主题 SDK

当前 SDK 为 1.0.0。宿主在页面脚本执行前注入 `window.whale`，主题包不需要携带 SDK 文件。主题可读取固定应用和运行状态、订阅状态变化、导航到原生页面；声明相应权限后，可调用主题独立存储、有限外观设置、运行控制、人设预设、提醒和桌面窗口接口。schema 1 包格式、权限和切换握手见 [主题包协议](theme-packages.md) 与 [异步接口说明](theme-sdk-operations.md)。

```javascript
async function main() {
  const app = await whale.ready();
  const status = await whale.runtime.getStatus();
  document.querySelector('#version').textContent = app.version;
  document.querySelector('#status').textContent = status.running ? '运行中' : '已停止';
  document.querySelector('#settings').onclick = () =>
    whale.navigation.openNative('settings');
}
main().catch(error => console.error(error.code));
```

| 接口 | 权限与返回/行为 |
| --- | --- |
| `whale.ready()` | 等待平台通信就绪，返回应用信息 |
| `whale.app.getInfo()` | `version`、`sdkVersion`、`platform` |
| `whale.theme.ready()` | 首屏初始化完成后确认候选主题可显示 |
| `whale.capabilities.get()` | 当前已实现能力的布尔值，字段以 [`whale.d.ts`](whale.d.ts) 为准 |
| `whale.runtime.getStatus()` | `running`、`ready`、`bridgeConnected`、`wechatConnected`、`uptimeSeconds`、`busy` |
| `whale.runtime.start/stop/restart()` | 需 `runtime.control`；逐次原生确认后控制运行状态，等待上限 60 秒 |
| `whale.navigation.getCurrent()` | 返回 `{page}` 宿主当前选中页 |
| `whale.navigation.navigate(page)` | 切换主题页面，保留主题呈现方式 |
| `whale.navigation.openNative(page)` | 打开指定的原生业务页面 |
| `whale.persona.list()` / `select(id)` | 需 `persona.read` / `persona.write`；读取预设 id/name 并经原生确认选择预设 |
| `whale.persona.presets.list()` / `create(name, expectedSourcePreset)` / `rename(id, name)` / `delete(id)` | 需 `persona.presets.read` / `persona.presets.write`；写入逐次原生确认，另存会切换来源，来源冲突返回 `PERSONA_CONFLICT` |
| `whale.persona.get()` / `update(patch, expectedSourcePreset)` | 需独立 `persona.content.read` / `persona.content.write`；有限正文参数，写入原生确认并核对来源预设 |
| `whale.settings.get()` / `update(patch)` | 需 `settings.read` / `settings.write`；只涉及 `theme`、`monet`、`textHalo`、`backdropOpacity`、`surfaceOpacity`，写入逐次原生确认 |
| `whale.storage.get/set/remove/clear` | 需 `storage`；读写当前主题隔离的 JSON 偏好，整文件上限 64 KiB |
| `whale.reminders.list({limit?})` | 需 `reminders.read`；最多 100 条精简提醒（含会话标识、正文、到期时间、状态） |
| `whale.reminders.create({chatId, text, dueAt, chatType?})` / `cancel(id)` | 需 `reminders.write`；逐次原生确认后创建或取消提醒 |
| `whale.reminders.getSettings()` / `updateSettings(patch)` | 需 `reminders.settings.read` / `reminders.settings.write`；仅 enabled、maxPerDay、quietAfterMinutes，写入原生确认 |
| `whale.voice.providers()` / `models(provider)` / `voices(provider, model)` | 需 `voice.read`；服务商、模型、音色逻辑选项，不返回密钥、设备路径或 Profile |
| `whale.voice.getStatus()` / `getSettings()` / `update(patch)` | 读取需 `voice.read`，更新需 `voice.write` 并逐次原生确认；有限开关、概率、超时、语速与经核验的服务商/模型/音色 |
| `whale.moments.getSettings()` / `update(patch)` | 需 `moments.read` / `moments.write`；有限发表设置，写入原生确认，不直接发表 |
| `whale.moments.list({limit?})` | 需独立 `moments.content.read`；已有快照中的 id/text/time/author，limit 1–100，不触发读取任务、不返回图片路径 |
| `whale.bridge.getStatus()` / `restart()` | 需 `bridge.read` / `bridge.control`；固定连接状态，重启逐次原生确认，不返回账号、窗口标题或 PID |
| `whale.stickers.getStatus()` / `list({limit?, category?})` | 需 `stickers.read`；返回分类、逻辑条目及有限标签 |
| `whale.stickers.rescan()` | 需 `stickers.write`；原生确认后重扫已配置目录，不发送图片 |
| `whale.diagnostics.summary()` | 需 `diagnostics.read`；返回固定状态、计数与有限桥接状态 |
| `whale.plugins.list({limit?})` | 需 `plugins.read`；返回已安装插件和主题的精简信息 |
| `whale.window.minimize/maximize/restore()` | 需 `window`；执行受限窗口操作 |
| `whale.events.on/off(name, callback)` | 支持 `runtime.changed`、`settings.changed`、`storage.changed`、`navigation.changed`；`on` 返回取消订阅函数 |

```javascript
const unsubscribe = whale.events.on('runtime.changed', status => {
  document.querySelector('#status').textContent = status.running ? '运行中' : '已停止';
});
// 页面组件卸载时调用，避免在同一文档内重复注册。
// unsubscribe();
```

宿主在文档完成加载后发送首次运行状态和有权限读取的外观设置，之后只推送变化。较晚注册的订阅者可以分别调用 `runtime.getStatus()` 与 `settings.get()` 获取当前快照。运行状态事件不携带配置及日志正文。`storage.changed` 只包含递增序号、操作类型和可选键名，不包含值；主题可在事件后调用 `storage.get(key)` 读取自己的最新值。重复注册同一函数仅保留一份，回调拿到只读快照。回调抛错不会中断其他回调。重载、加载失败和销毁时宿主解除监听，主题失效时停止推送。

页面名沿用 `status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、`bridge`、`diagnostics`、`plugins`、`themes`、`settings`。打开原生页面后，该页面在本次主题会话内使用原生实现，切换主题后清除这个覆盖。宿主导航仍然保留。`navigation.navigate(page)` 只改变宿主选中页，并保持目标页使用主题；局部主题会移除该页已有的原生覆盖。完整主题保持同一 HTML 文档，由主题监听 `navigation.changed` 后自行切换面板。`getCurrent()` 可在候选初始化期间读取，`navigate()` 必须在激活后调用；接口不维护 HTML 路由历史，也不恢复任意 DOM 草稿。

```js
const renderPage = ({page}) => showPanel(page);
renderPage(await whale.navigation.getCurrent());
const stopNavigation = whale.events.on('navigation.changed', renderPage);
remindersTab.onclick = () => whale.navigation.navigate('reminders');
// 组件卸载后 stopNavigation();
```

完整主题示例位于 [`examples/html-full-theme`](../examples/html-full-theme)。HTML 用普通相对路径加载 CSS 和 SVG，清单中的 `ui.script` 由宿主加载完成后执行，不应在 HTML 中重复引用同一脚本。点击“打开设置”通过 SDK 显示 Flutter 原生设置页，宿主顶栏的恢复入口始终可用。候选完整主题先预加载，待 `whale.theme.ready()` 后再保存并激活；主题入口、脚本、主文档或就绪超时失败时保留旧主题并回到原生恢复界面。启动时若上次主题未能完成就绪握手，宿主进入原生安全模式。

每次调用返回 Promise；默认等待上限为 5 秒；运行控制、设置/人设/提醒规则写入、人设选择与预设管理、提醒创建/取消、表情重扫及语音目录查询为 60 秒。超时后不会补发请求。常见错误码包括 `INVALID_REQUEST`、`INVALID_PARAMS`、`METHOD_NOT_ALLOWED`、`THEME_INACTIVE`、`PERMISSION_DENIED`、`BUSY`、`THEME_TIMEOUT`、`UNSUPPORTED_PLATFORM`、`PERSONA_CONFLICT`，以及 `BUSINESS_OPERATION_FAILED`、`PERSONA_OPERATION_FAILED`、`VOICE_OPERATION_FAILED`、`MOMENTS_OPERATION_FAILED`、`REMINDERS_OPERATION_FAILED`、`BRIDGE_OPERATION_FAILED`、`STICKERS_OPERATION_FAILED`、`DIAGNOSTICS_OPERATION_FAILED`、`PLUGINS_OPERATION_FAILED`、`STORAGE_FAILED` 等领域错误。过期主题不能调用宿主。

SDK 不返回凭据、聊天记录或窗口标题；人设与朋友圈正文分别需要独立内容读取权限，默认接口不开放。默认运行状态不包含微信账号；声明 `reminders.read` 后可读取精简提醒中的会话标识、提醒正文、时间和状态。外观设置只允许固定字段，主题存储仅访问自身命名空间；所有可变更业务操作都需声明能力，写操作按接口要求由原生宿主确认。HTML 动态壁纸继续不注入宿主通信通道。网络及文件隔离策略保持生效。

HTML 入口位于 `ui/index.html` 时，`style.css`、`js/app.js` 等相对资源按 `ui/` 解析。资源仍必须位于已安装主题目录中。

当前验证包括 Dart 通信契约测试、JavaScript SDK 执行测试、路径测试、schema 1 主题安装/重启读取及壳层恢复组件测试。Windows、Linux、macOS 原生 WebView 的通信时序、输入法、资源加载和安装环境仍需实机验收。
