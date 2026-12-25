# 统一主题包协议

鲸鲸 Flutter 启动器使用 `whale-plugin/1` 清单分发主题。主题清单声明 `kind: "theme"`、`runtime: "theme-runtime"` 和 `entry: "theme.json"`，不写数字 `level`。ZIP 只能包含 `plugin.json`、`theme.json` 与主题入口声明的资源；未声明文件、路径越界、符号链接及缺失文件都会被拒绝。

## 统一结构

启动器在「外观与主题」统一选择内置外观或一个已安装的主题包。应用主题包时不继承内置背景、透明度、文字光晕和自定义颜色。恢复内置后原设置仍在。原生界面仅从侧栏进入「外观与主题」。完整主题下可先点顶栏原有的「设置」显示原生侧栏。

HTML 入口引用的样式、字体、图标等资源必须列入 `ui.assets`，清单路径相对于包根目录，HTML 的相对链接从入口文件所在目录解析。Windows 通过 WebView2 请求拦截在内存中返回受限入口和声明的文件，不需要启动 HTTP 服务。入口脚本交给 `ui.script` 加载一次即可。

所有主题使用 `schema: 1`。通过 `type` 和 `ui.layout` 声明轻量、局部或完整 HTML 布局。协议不会分成不同代际，主题自己的 `version` 用于发布更新。

轻量和局部主题支持颜色、字体、布局 token、壁纸和页面 surface。surface 可替换一个或多个原生页面，未覆盖的页面继续由 Flutter 绘制。HTML 页面入口可加载同一包内的 CSS、脚本和图片，并可使用主题 SDK 提供的接口。

```json
{
  "schema": 1,
  "id": "my-theme",
  "name": "我的主题",
  "ui": {
    "surfaces": [
      { "pages": ["status"], "engine": "html", "entry": "ui/status.html", "mode": "replace" }
    ]
  }
}
```

## 完整 HTML 界面

完整主题用一个 HTML 文档绘制启动器内容区。Flutter 仍提供系统窗口顶栏，主题可通过 SDK 请求切换到原生业务页。候选主题先预加载，在脚本完成首屏数据和事件初始化后调用 `whale.theme.ready()`，宿主才保存并激活它；加载或初始化失败时保留旧主题。主题入口、脚本或 WebView 主文档加载失败时自动切回原生设置页；插件市场仅管理主题包插件的启用和停用，仅主题页提供“返回主题界面”入口。完整布局不能同时声明局部页面 surfaces，且要求显式声明 HTML 引擎与原生回退。

```json
{
  "schema": 1,
  "id": "my-full-theme",
  "name": "我的完整主题",
  "ui": {
    "layout": "full",
    "engine": "html",
    "entry": "ui/index.html",
    "script": "ui/app.js",
    "fallback": "native",
    "assets": ["ui/style.css", "ui/logo.svg"]
  }
}
```

Schema 1 可选字段：`type` 可为 `light`、`partial` 或 `full`；`compatibility` 可声明 SDK 版本范围及 `windows`、`linux`、`macos` 平台；`permissions` 使用宿主白名单；`settings` 可提供最多 50 项布尔或数字设置定义。桌面启动器的“外观与主题”页会按定义生成控件，保存到当前主题隔离存储；HTML 主题从相同 key 调用 `whale.storage.get/set`。设置不会写入鲸鲸业务配置或其它主题空间。打包校验会拒绝未知权限、不支持的平台声明、重复或非法设置项。主题作者仍需在三端运行环境实测声明的平台。

`entry` 必须是 HTML 文件；可选的 `script` 必须是 JS 文件。`assets` 是最多 50 个额外资源的显式清单，支持 CSS、JS、常见图片和字体文件。所有资源单项不超过 2 MiB，ZIP 不超过 16 MiB 且最多 62 个条目。CSS、JS、SVG 以 UTF-8 校验。资源路径相对主题安装目录，禁止绝对路径、反斜线、`..`、重复声明、链接和未声明文件。WebView CSP 与包目录限制仍然生效；HTML/JS 由主题作者提供，用户应用前需确认信任该主题。

SDK 接口、事件和状态字段见 [主题 SDK](theme-sdk.md)。HTML 完整布局仍由 Flutter 宿主保留系统窗口操作和异常自动恢复能力。主题包详情显示兼容范围、权限和调色板信息；安装更新保留前一版本资源并提供恢复操作。实际 WebView 文件占用和跨平台安装环境仍需客户端验收。

## 验证范围

Flutter 单元/组件测试覆盖协议校验、主题包安装与重启读取、壳层自动恢复与切换入口范围及 JS SDK 契约。当前 Windows 源码验证不能替代 Linux/macOS 原生 WebView、输入法与安装包实测；完整跨平台发布验收仍待完成。

## 已安装主题的预览图

可在 `theme.json` 顶层填写 `"preview": "ui/cover.png"`。完整 HTML 主题需同时把该文件加入 `ui.assets` 并放入 ZIP。也可以引用已声明的 `background.image`。仅填写路径不会自动打包图片。可用格式为 PNG、JPEG、WebP 和 GIF。

安装后，「外观与主题」和插件详情页读取本地包中的图片。未声明图片时仍展示配色、平台和权限。

## HTML 顶栏

在入口 HTML 的 body 中加入一个静态模板。完整主题和局部主题共用同一条顶栏。局部主题按 surfaces 声明顺序使用第一个含模板的 HTML 页面，切换页面不会移动按钮。

```html
<template id="whale-topbar" style="background:#081410;color:#EFFBF6">
  <span data-slot="brand">潮汐工作台</span>
  <button data-slot="power" style="background:#75E0C1;color:#081410;border-radius:16px">启动</button>
  <button data-slot="stop" style="background:#AC3041;color:#FFFFFF">停止</button>
</template>
```

宿主加载时读取模板直接子元素的 data-slot 和行内 style，由 Flutter 在固定位置绘制。模板顺序、遗漏和多余元素不改变组件清单。外部 CSS、脚本、事件属性和布局声明不控制顶栏。修改后重新加载主题。

- 从左到右为 `logo`、`brand`、`version`、`status`、`announcement`、`settings`、`restart` 和电源键。电源键根据运行状态使用 `power` 或 `stop`，两者共用一个位置。
- 支持不透明的六位十六进制 `background`、`background-color`、`color`，组件圆角 `border-radius` 为 0–18px。对比度不足时宿主自动选择黑色或白色前景。
- `brand`、`restart`、`power`、`stop` 可填不超过 30 个 UTF-16 码元的纯文字，过长显示省略号。窄窗口的重启和电源键沿用图标模式。版本、状态、操作图标和提示由宿主提供。
- 旧版 ui.chrome.topBar 的 style、height、showStatus、showVersion、actions 仍接受合法配置，但不再改变布局。未提供模板时沿用宿主配色和品牌配置。
