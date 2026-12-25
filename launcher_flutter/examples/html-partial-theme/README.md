# 设置卡片局部主题

局部主题只替换声明的页面。此模板替换 `status`，并以覆盖模式提供 `settings`；其余页面仍由原生宿主渲染。

```sh
node scripts/theme-dev.js validate launcher_flutter/examples/html-partial-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-partial-theme artifacts/html-partial-theme.zip
```
