# 最简 HTML 主题

这是最小的完整 HTML 主题模板，包含一个页面、一个 CSS 文件和一个 JavaScript 文件。页面通过 `whale.theme.ready()` 握手，并读取运行状态；没有 Dart 页面。

```sh
node scripts/theme-dev.js validate launcher_flutter/examples/html-minimal-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-minimal-theme artifacts/html-minimal-theme.zip
```
