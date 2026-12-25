# 主题就绪、运行控制与独立存储

本文对应 4.9.0 已实现的接口。基础读取、事件和导航见 [SDK 文档](theme-sdk.md)，主题源码和打包见 [开发指南](theme-development.md)。客户端验收结果应另外记录，接口测试不代表三端实机通过。

## 首屏就绪

`await whale.ready()` 等待宿主通信并取得应用信息。完成首屏渲染、取得必要初始数据和安装事件监听后，再调用 `await whale.theme.ready()`。这两个调用具有不同职责。就绪通知不需要运行控制或存储权限。

```js
async function initialize() {
  const app = await whale.ready();
  const initialStatus = await whale.runtime.getStatus();
  renderVersion(app);
  renderStatus(initialStatus);
  whale.events.on('runtime.changed', renderStatus);
  await whale.theme.ready();
}
initialize().catch(showInitializationError);
```

宿主收到通知后可以完成候选主题切换。主题不要在初始化之前立即报告就绪。未知或失效主题会被宿主拒绝。

## 权限声明及能力检查

以下字段位于 theme.json 顶层，与 ui 同级。plugin.json 仍使用 whale-plugin/1 主题清单，不将主题权限写成插件 calls。

```json
{
  "schema": 1,
  "id": "my-theme",
  "name": "我的主题",
  "permissions": ["runtime.control", "storage", "reminders.read", "reminders.write"],
  "ui": {
    "layout": "full",
    "engine": "html",
    "entry": "ui/index.html",
    "script": "ui/app.js",
    "fallback": "native"
  }
}
```

声明只提供接口申请依据。运行控制和提醒创建/取消每次仍需用户在宿主原生确认窗口同意，主题不能自行代替用户确认。`reminders.read` 会向主题开放本机提醒列表中的对象、正文、时间和状态；只在界面确实需要时声明。存储接口仅访问当前主题 ID 对应的独立数据，不开放其他主题、启动器配置或任意文件。

```js
const capabilities = await whale.capabilities.get();
startButton.hidden = !capabilities.runtimeControl;
preferencesButton.hidden = !capabilities.storage;
```

应使用能力查询决定是否展示相关控件，仍需处理调用期间主题失效或用户拒绝。

## 运行控制

`whale.runtime.start()`、`stop()` 和 `restart()` 返回 Promise，成功结果为 null。没有参数。宿主会显示原生确认并执行现有运行控制逻辑。

```js
startButton.addEventListener('click', async () => {
  startButton.disabled = true;
  try {
    await whale.runtime.start();
  } catch (error) {
    showOperationError(error.code);
  } finally {
    startButton.disabled = false;
  }
});
```

运行控制请求等待上限为 60 秒。超时表示调用方不再等待，已经开始的宿主操作可能继续完成。通过后续运行状态查询或订阅了解实际结果，避免自动重复发出启停请求。取消授权返回 PERMISSION_DENIED，同一通信桥已有控制请求时返回 BUSY，宿主执行失败返回 RUNTIME_OPERATION_FAILED。

## 提醒

| 接口 | 权限 | 行为 |
|---|---|---|
| `whale.reminders.list({limit?})` | `reminders.read` | 返回最多 100 条精简提醒，含 id、chatId、text、dueAt（Unix 毫秒）和 status |
| `whale.reminders.create({chatId, text, dueAt, chatType?})` | `reminders.write` | 创建提醒；dueAt 必须是未来 Unix 毫秒，chatType 可为 `private` 或 `group` |
| `whale.reminders.cancel(id)` | `reminders.write` | 取消指定提醒 |

创建和取消都会先弹出宿主原生确认框；用户拒绝时返回 `PERMISSION_DENIED`，确认后再调用内核现有提醒能力。拒绝、网络错误或提醒规则校验失败都不会被主题包装成成功。提醒操作等待上限为 60 秒，主题切换后结果会以 `THEME_INACTIVE` 返回。初始化期间只能调用 `app.getInfo`、`runtime.getStatus`、`capabilities.get`、`navigation.getCurrent`、`settings.get`、`persona.list` 与 `storage.get`；提醒列表、人设正文等其余读取也要等主题激活后再调用。

```js
const capabilities = await whale.capabilities.get();
if (capabilities.remindersRead) {
  const reminders = await whale.reminders.list({limit: 20});
  renderReminders(reminders);
}

if (capabilities.remindersWrite) {
  await whale.reminders.create({
    chatId: 'wxid_example', text: '提醒我开会',
    dueAt: Date.now() + 60 * 60 * 1000, chatType: 'private'
  });
}
```

提醒列表包含本地会话标识和提醒正文，不应记录到日志或发送到启动器之外。

## 表情包、诊断与已安装插件

以下接口在 4.9.0 中已实现，仍需真实客户端验收。候选预加载阶段不开放这些接口，等待 `whale.theme.ready()` 完成后再读取。能力查询提供 `stickersRead`、`stickersWrite`、`diagnosticsRead`、`pluginsRead`。

| 接口 | 权限 | 返回及约束 |
|---|---|---|
| `stickers.getStatus()` | `stickers.read` | `{enabled,total,categories:[{id,label,count}]}`，计数由有效逻辑条目计算 |
| `stickers.list({limit?,category?})` | `stickers.read` | `[{id,category,label,tags}]`；limit 为 1～100，默认 100；category 支持内置、自定义 `x:` 和包分类 `pack:` |
| `stickers.rescan()` | `stickers.write` | 逐次原生确认后重扫现有目录，成功返回 null；等待上限 60 秒，不发送图片 |
| `diagnostics.summary()` | `diagnostics.read` | 运行/就绪/桥接/微信布尔状态、运行时长、hasError、四项计数和有限桥接状态 |
| `plugins.list({limit?})` | `plugins.read` | 只返回 `{id,name,version,kind,enabled}`，按 ID 排序，limit 为 1～100，默认 100 |

表情标签只来自 emotion、intent、tone、keywords，去重最多 32 项，不返回本地绝对路径、图片或标注正文、任意元数据。逻辑 ID 可能包含相对条目名，不能把它当作可直接访问的文件路径。分类和列表失败返回 `STICKERS_OPERATION_FAILED`；诊断与插件读取分别返回 `DIAGNOSTICS_OPERATION_FAILED`、`PLUGINS_OPERATION_FAILED`。

诊断摘要的 `counters` 只有 received、replied、sent、failed；`bridge` 只有 uiaReady、listenerReady、lastSeenSeconds（未知时为 -1）。不返回错误正文、账号、窗口标题、PID、端口、日志、模型或凭据。插件列表也不返回完整 manifest、权限配置和安装目录；`kind: "theme"` 的 enabled 字段不代表当前主题选择，主题启用状态仍由宿主主题管理页管理。

```js
await whale.theme.ready();
const capabilities = await whale.capabilities.get();
if (capabilities.stickersRead) {
  renderStickers(await whale.stickers.list({limit: 20}));
}
if (capabilities.stickersWrite) {
  rescanButton.onclick = () => whale.stickers.rescan();
}
```

两套官方示例在激活后读取这些摘要，使用文本节点显示结果。某项读取失败不会丢弃其他业务摘要，拒绝重扫后可重试。完整设置、发送测试、日志维护和插件安装/启停仍可打开原生页面处理。

## 独立存储

| 接口 | 行为 |
|---|---|
| `whale.storage.get(key)` | 取得 JSON 值，键不存在时返回 null |
| `whale.storage.set(key, value)` | 保存 JSON 值，成功返回 null |
| `whale.storage.remove(key)` | 删除指定键，成功返回 null |
| `whale.storage.clear()` | 清除此主题的全部键，成功返回 null |

```js
await whale.storage.set('appearance', {compact: true});
const appearance = await whale.storage.get('appearance');
document.body.classList.toggle('compact', appearance?.compact === true);
```

键长为 1～128 个字符，不能包含斜线、反斜线，不能等于两个点。值必须可表示为 JSON，整个主题数据文件序列化后最多 64 KiB。不要存储密码或访问令牌。存储使用主题 ID 隔离，同一主题的读改写操作按顺序执行。配额或参数不合法返回 INVALID_PARAMS，文件读写异常返回 STORAGE_FAILED。

当前没有声明过的主题读取数据时返回 PERMISSION_DENIED。主题切换后原主题的后续调用返回 THEME_INACTIVE。切换主题不应使用 clear()，这样用户以后返回该主题时仍可恢复偏好。

## 外观设置与窗口

`whale.settings.get()` 需要 `settings.read`，只返回 theme、monet、textHalo、backdropOpacity 和 surfaceOpacity。`whale.settings.update(patch)` 需要 `settings.write` 并由宿主逐次原生确认，修改的是鲸鲸宿主共用的外观设置，不是主题包 `settings` 字段声明的主题专属偏好。更新不能传入密钥、路径或任意业务配置。`capabilities.get()` 提供 `settingsRead` 和 `settingsWrite` 标志；主题应结合能力查询安排界面，并处理 `PERMISSION_DENIED`。

`whale.window.minimize()`、`maximize()` 和 `restore()` 均无参数，需要 `window` 声明和当前活动身份。它们复用桌面窗口宿主，不提供任意进程操作。请先查询能力并保留宿主恢复入口。

## 人设预设

独立服务 `ThemePersonaService.list()` 需要 `persona.read`，只返回预设 id/name。`select(id)` 需要 `persona.write`，核对当前列表后复用原生预设选择 API。它不会返回人设正文、主人账号或配置。

主题包 `settings` 元数据会在原生“外观与主题”页生成布尔和数字设置控件，值存于当前主题命名空间。HTML 主题可用同一 `key` 调用 `whale.storage.get/set` 读回或修改。主题管理页保存的是用户对当前主题的设置；清除主题包不会清除此命名空间，卸载也保留它，便于重新安装后恢复偏好。原生管理页可保存声明过的设置；HTML 调用 `storage.*` 仍需声明 `storage` 权限，只能存取当前主题自己的隔离空间。

公开 JavaScript 接口以随版本提供的 whale.d.ts 为准。通信桥必须在切换前进行原生确认和未保存编辑保护，异步确认后复查活动主题。全部页面操作映射见 [业务接口映射](theme-business-interfaces.md)。

## 验证范围

`whale.events.on/off` 支持 `runtime.changed`、`settings.changed`、`storage.changed` 和 `navigation.changed`。`settings.changed` 传入外观设置只读快照，`navigation.changed` 传入 `{page}`，存储变更事件只带修订号、操作类型与可选键名而不带存储值；收到存储事件后可按需要重新读取本主题的 key。

上述契约由 SDK、通信桥、存储和主题切换回归测试覆盖。浏览器模拟 SDK 为预览提供内存版的运行控制、设置读写、人设、提醒和主题存储操作，并派发 `whale-preview:operation`；它不模拟宿主原生确认、拒绝、权限失败，也不跨进程持久化。本文只承诺已列出的接口；完整配置、界面未开放的业务与插件执行管理仍需通过原生页面完成。

## 扩展业务接口（4.9.0）

| 接口 | 权限与范围 |
|---|---|
| `voice.getStatus/getSettings/providers/models(provider)/voices(provider,model)` | `voice.read`；有限语音设置和逻辑选项，无密钥、设备路径和 Profiles |
| `voice.update(patch)` | `voice.write` + 原生确认；有限开关、概率、超时、语速及经真实目录验证的服务商/模型/音色 |
| `moments.getSettings/update(patch)` | `moments.read/write`；有限发表设置，写入原生确认，不直接发表 |
| `moments.list({limit?})` | 独立 `moments.content.read`；已有快照中的 id/text/time/author，1～100条，不触发读取任务、不返回图片路径 |
| `persona.get/update(patch,expectedSourcePreset)` | 独立 `persona.content.read/write`；固定人设正文与有限响应参数，写入原生确认，并比较当前预设来源；冲突返回 PERSONA_CONFLICT |
| `persona.presets.list/create(name,expectedSourcePreset)/rename(id,name)/delete(id)` | `persona.presets.read/write`；管理写入原生确认，另存会切换来源并淘汰旧草稿，不开放任意文件导入导出路径 |
| `bridge.getStatus/restart()` | `bridge.read/control`；固定连接状态，重启原生确认，不返回账号、窗口标题或 PID |
| `reminders.getSettings/updateSettings(patch)` | `reminders.settings.read/write`；仅 enabled/maxPerDay/quietAfterMinutes，原生确认后写入固定配置键 |

这些接口均在候选阶段被拒绝，必须等待激活。设置写入和管理操作等待上限 60 秒，语音选项目录查询也使用 60 秒；实际写入前再次核对期限、活动身份和权限，排队超时不开始晚写入。语音不支持的平台返回 supported:false，修改返回 UNSUPPORTED_PLATFORM。

人设正文与朋友圈正文只在独立内容权限下开放，不能据默认运行状态权限读取。公开字段和方法以 `whale.d.ts` 为准。正式发送、发布、点赞评论、完整日志维护与插件执行管理尚未通过这些接口开放，仍可调用 openNative 使用原生页面。
