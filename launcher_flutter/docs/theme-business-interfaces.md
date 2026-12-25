# 业务页面与主题接口映射

此表按 Flutter 十个业务页面盘点，既有入口以 `lib/ui/pages/`、`LauncherAppController`、`LauncherApi` 和平台宿主为依据。标为建议的接口名及权限尚未实现，不能据此向真实宿主调用。所有页面已可通过 `whale.navigation.openNative(page)` 打开原生实现。

| 页面 | 现有主要操作与宿主入口 | 已实现的主题能力 | 待实现 SDK 与权限建议 |
|---|---|---|---|
| status 首页 | `snapshot`、`refreshStatus()`、`startAll/stopAll/restartAll()`，`api.recent()`，`GET /api/care/due` | `runtime.getStatus/start/stop/restart`、`runtime.changed`，控制需 `runtime.control` 和逐次原生确认 | 最近活动的脱敏汇总 `activity.summary`，应另立读取权限，避免返回聊天正文 |
| persona 人设 | `personPresets()`、`GET/POST /api/persona`、`POST /api/persona/preset`，预设 save/rename/delete、导入导出、`/api/memory/chats`、知识库 `GET /api/knowledge` 与 `/api/knowledge/*`（「上下文与记忆」内） | `persona.list/select`、`persona.get/update`、`persona.presets.list/create/rename/delete` 已实现；正文只投影允许字段，写入由宿主串行协调并比较 `expectedSourcePreset` | 导入导出、记忆管理和知识库仍通过原生页（知识库面板位于人设页「上下文与记忆」）；知识库管理 API 仅允许本机；人设正文与联系人信息继续采用最小字段设计 |
| stickers 表情包 | `stickersStatus()`、`savePatch()`、`/api/stickers/rescan`、`test` 及页面的资源管理 endpoint | `stickers.getStatus/list/rescan`，需 `stickers.read/write`；分类、逻辑条目和有限标签，重扫逐次原生确认 | 缩略图、完整资源管理和发送测试待实现；不返回任意本地路径 |
| voice 语音 | `VoiceHost.call(load/save/action)`，`handlePhoneAction('voice-install-driver')`，平台声音与驱动能力 | `voice.getStatus/getSettings/update/providers/models/voices` 已实现，配置写入逐次原生确认，隐藏待保存密钥；驱动安装和设备控制仍在原生页 | 驱动安装、设备控制与发送测试仍需原生页；主题不接触密钥、设备路径或 Profile |
| moments 朋友圈 | `/api/moments/settings`、`publish-settings`、`latest`、`read/result`、`action`、`publish-test/folder`、comments 管理 | `moments.getSettings/update/list` 已实现；宿主页面保留发表、主动评论、自动点赞/读取策略、按账号评论助手和手动交互草稿 | 发表、互动和自动策略执行不开放主题 SDK，保留原生页；快照读取需独立 `moments.content.read`，不返回图片路径 |
| reminders 提醒 | `api.reminders()`、`savePatch()`、`/api/reminders/cancel`、`/api/diary`、`/api/diary/generate`、联系人选择 | `reminders.list/create/cancel` 与 `reminders.getSettings/updateSettings` 已实现，创建/取消和规则保存逐次原生确认；主动与提醒的原生设置表单已接宿主草稿 | 联系人选取与日记仍通过原生页；不复用原始 config |
| bridge 微信桥接 | `snapshot`，配置读取与 `savePatch()`，账号扫描、桥接及微信进程相关控制由宿主执行 | `bridge.getStatus/restart` 已实现；状态只投影连接和就绪布尔值，重启逐次原生确认 | 账号扫描、切换和窗口控制继续保留原生页 |
| diagnostics 诊断 | `refreshStatus()`、`GET /api/status`、日志、`clearLogs()`、停内核后执行维护与重启 | `diagnostics.summary` 需 `diagnostics.read`，仅固定状态、计数和有限桥接状态 | 日志、导出、清理和维护仍走原生授权，不向主题暴露正文 |
| plugins 插件与主题 | `PluginMarketService` 目录、安装、启停、卸载，`applyThemePackage/clearThemePackage`，`api.patchConfig` 总开关 | 通过“插件市场”原生页管理市场，通过独立“外观与主题”页管理主题；`plugins.list` 需 `plugins.read`，只读 id/name/version/kind/enabled | 安装、启用执行代码、卸载和权限变更仍保留原生流程，尚未开放管理写接口 |
| settings 设置 | `api.settings/config/saveSettings/patchConfig`、模型测试、视觉测试、密钥清理、配置重置、`updateConfig()` | 有限宿主共用外观 settings.get/update，分别需 `settings.read/write`，每次写入原生确认；设置页外观草稿由宿主在页面重建间保留 | 主题管理页已支持布尔和数值偏好的编辑与隔离保存，保存后通过 `storage.changed` 通知活动主题。其他业务设置仍未开放。按字段分批制定接口，禁止通用 config 透传 |

## 跨页面能力

| 能力 | 当前接口 | 权限及约束 |
|---|---|---|
| 应用和平台信息 | `app.getInfo`、`whale.ready` | 基础读取，只包含 version/sdkVersion/platform |
| 候选主题首屏确认 | `theme.ready` | 确认当前文档首屏初始化完成，不替代宿主通信就绪 |
| 状态订阅 | `events.on/off` 支持 `runtime.changed`、`settings.changed`、`storage.changed`、`navigation.changed` | 固定快照或变更元数据，按主题权限过滤，退出或失败后解除订阅 |
| 宿主页面导航 | `navigation.getCurrent/navigate/openNative` | 返回或订阅 `{page}`；主题切页保持 HTML，原生导航明确覆盖目标页，不包含浏览历史 |
| 独立偏好 | `storage.get/set/remove/clear` | `storage`，当前主题 ID 隔离，64 KiB，不是配置写接口 |
| 窗口控制 | `window.minimize/maximize/restore` | `window`，仅活动主题，复用宿主窗口管理 |
| 能力查询 | `capabilities.get` | 根据声明、已实现接口和平台宿主决定控件可用性 |

## 状态与写入边界

内核进程和微信桥接由宿主控制器持有，主题不得把业务生命周期放进 HTML 卸载回调。页面销毁也不能主动停止它们。设置草稿管理器已接入 SettingsPage 外观字段、RemindersPage 的主动/提醒/日记设置、PersonaPage 编辑、BridgePage 兼容表单和 VoicePage 主要设置。页面销毁重建、列表刷新保留脏输入，保存过程中新增输入不会被旧请求覆盖；朋友圈发布和主动评论设置也已迁移；账号绑定评论助手、自动点赞/读取策略、手动交互输入及其余设置子模块仍需迁移。语音待保存密钥仅存于宿主内存，切换服务商清理跨服务商输入，成功保存后清除。人设预设切换与旧表单写入由宿主协调，不能把上一份草稿覆盖到新预设。草稿只跨页面重建保留，不跨进程重启。主题切换和 SDK 设置写入仍通过宿主保存保护流程处理未保存编辑。

SDK 扩展应复用既有 `LauncherApi`、服务和平台能力，继续使用现有 IPC、CSRF、Origin 和 token 检查。表中的既有 API 路径是维护者定位依据，主题不应自行 fetch 这些路径。权限名称标为建议时，需要先加入正式 schema 校验、bridge 和测试，再写入公开类型声明。

当前映射完成了十个业务页面的主要操作盘点；设置子模块及辅助页面仍需逐项细化。完整业务状态迁移、全部 HTML 页面实现及真实微信连接保持仍需单独验收，不能将原生导航等同于业务 SDK 完整覆盖。

## 完整页面与设置表面清单

本节按 `lib/ui/pages` 的全部 16 个文件及设置页嵌入组件核对。status、persona、stickers、voice、moments、reminders、bridge、diagnostics、plugins、settings 十个业务页与 themes 管理页以正文映射表为基础；其余五个文件是操作编排、外观编辑器或模态辅助，不是额外长期业务页。

| 表面 | 业务与状态所有者 | 草稿/页面销毁约定 |
|---|---|---|
| status_page | 宿主 snapshot、运行控制，内核 API 最近活动/关怀任务 | 无持久设置表单；页面消失不停止进程 |
| persona_page | 人设服务、宿主 PersonaOperations 写入队列 | 14 原始文本、颜文字比例和主人列表；成功预设切换淘汰旧草稿 |
| bridge_page | 宿主运行状态、账号扫描/切换、配置写入 | 兼容设置原始输入/开关/下拉；账号绑定和切换等待使用实时业务状态 |
| reminders_page | 内核提醒/日记/关怀，宿主保存编排 | 全部设置原始输入和开关；列表、任务进度不作草稿 |
| voice_page | VoiceHost load/save/action、平台设备/驱动 | 主要设置、原始输入与服务商配置；待保存密钥仅宿主内存，成功后清理 |
| moments_page | 内核发表、读取、点赞/评论任务及状态轮询 | 发布/主动评论、自动策略、按账号隔离评论助手、手动交互未提交输入；不恢复帖子、轮询任务和已执行动作 |
| stickers_page | 图库状态、标注、资源包市场、重扫/测试 | 启用、模式、回退、兜底、接收收集、概率、原始目录；图库条目、任务/选中批操作不当设置草稿 |
| diagnostics_page | 宿主状态、日志、维护/重启 | 无待保存配置；诊断读取/筛选是临时视图，不恢复维护任务 |
| plugins_page | PluginMarketService 安装/更新/回滚、内核插件启停 | 插件运行状态由宿主/内核持有；插件配置表单按插件身份管理，执行前原生确认 |
| themes_page | PluginMarketService、统一主题应用流程 | 主题编辑器按 ID/包摘要保留与刷新；声明偏好由主题隔离存储管理 |
| built_in_appearance_editor（themes_page「自定义内置外观」内，仅内置外观时显示） | 宿主 `themeSettingsDrafts`（scope `launcher/settings/appearance`）与内置外观字段 | 仅保留内置外观的颜色文本编辑；不持有进程、主题包安装任务或业务运行快照 |
| settings_page | SettingsSchema、宿主配置与 API、串行保存 | 外观独立草稿；聊天、管理员和所有动态 schema 组分别保留原始文本与选项；保存只提交对应组基线，保留飞行中新编辑 |
| KnowledgePanel（人设页「上下文与记忆」内） | knowledge API、目标联系人选择 | 只保留编辑正文、作用域、目标和编辑条目身份；不缓存知识列表，不进入主题 SDK；管理沿用仅限本机（loopback）的 API |
| theme_application_flow | 确认、flushAll、主题应用/恢复编排 | 无独立表单与运行任务 |
| sticker_dialogs / sticker_pack_dialogs | 标注与资源包临时操作对话框 | 对话框明确取消即丢弃编辑；不跨取消恢复任务或执行意图 |
| sticker_pack_market | 市场显示/安装辅助 | 不持有进程或未提交长期设置，安装数据归市场服务 |

SettingsSchema 的所有分组已盘点：api.chat（聊天）、api.vision（看图）、api.voice（语音识别）、api.search（搜索）、admin、advanced.group、advanced.wechat、advanced.web-links、advanced.conversation、advanced.runtime、appearance。动态组按组保存，非文本值与原始文本分别保留。密钥/管理员魔咒仅在宿主内存保留未提交输入，成功保存后清理；重置配置会清除对应旧草稿，不自动复活已重置值。

当前生命周期边界：页面只解除自身监听、控制器和轮询；内核进程、微信桥接、插件安装及运行快照由宿主或内核管理。页面销毁不会调用运行控制或桥接重启接口，自动化回归覆盖页面重建和销毁后的请求边界。它不能证明三端真实进程 PID、微信连接或 WebView 资源释放，后者仍属于客户端验收。
