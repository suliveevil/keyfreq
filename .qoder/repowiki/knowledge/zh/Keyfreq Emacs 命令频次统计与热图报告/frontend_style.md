## 概述

Keyfreq 的前端由两个纯静态文件 `style.css` 与 `script.js` 组成，两者被内联进每次生成的 HTML 报告中。它们不是独立的 Web 应用或组件库，而是一套自包含的键盘热图可视化输出：CSS 提供排版、主题色、卡片、表格、排除面板等视觉规则；JS 在浏览器中读取每个 `<section data-mode="...">` 内的 `<canvas>`、`.table` 以及 Top Keys 列表，渲染交互式热力图和未绑定命令图。

无 Tailwind、SCSS、CSS-in-JS、设计 token 文件或组件框架——整体采用传统扁平 CSS + 原生 IIFE，无任何打包/构建依赖（项目根没有 `package.json`、`tailwind.config.*`、`.scss` 入口）。

## 关键文件

- `style.css` — 全部视觉规则（字体、颜色、卡片、表格、热力图 canvas、Top Keys 标签、排除面板 `.exclude-panel`、排序列按钮、暗色主题媒体查询、打印媒体查询）
- `script.js` — Apple 键盘布局常量 `LAYOUT` / `KEY_LABEL`、命令绑定解析器、按 mode 过滤 + Top Keys 渲染、热力图绘制、未绑定命令图表、排除面板联动、可排序表格

## 架构与设计约定

1. **CSS 组织方式**：按文档语义分区块注释分组——`content`、`tables`、`top keys`、`heat map`、`narrow screens`、`print`、`heat map card`、`exclusion checklist`、`sortable columns`、`focused key`、`unbound graph`；使用普通类名而非 BEM 工具类，无变量集中管理，颜色以散落的字面量形式出现。
2. **排版系统**：全局 `box-sizing: border-box`；正文 font-family 回退链 `"Fira Sans", -apple-system, "Helvetica Neue", Arial, sans-serif`；正文色 `#1d1d1f`，背景 `#fff`；数字列用 `font-variant-numeric: tabular-nums; white-space: nowrap` 保持对齐；命令、快捷键列用 `ui-monospace, SFMono-Regular, Menlo, monospace`；`h1` 强调色 `#b00000`，表头深灰 `#3c433c`，斑马纹浅灰 `#f7f7f7`。
3. **布局约束**：`.content` 固定最大宽度 `1180px; margin: 0 auto`；顶部导航（`.skipbar`，非本文档新增内容）通过 `position: fixed` 常驻；各 section 标题带 `scroll-margin-top` 避开固定条；新的卡片容器 `.card` 使用 `border-radius: 16px` + 柔和阴影。
4. **主题色与暗色模式**：默认亮色主题下主色为 `#b00000`；通过 `@media (prefers-color-scheme: dark)` 覆盖 `body`（`#151517`）、`h1`（`#ff6b6b`）、卡片边框/背景、表格交替行、`focus-chip`、排除面板及所有 legend 色块，形成完整的暗色对偶。
5. **响应式策略**：不再仅有「单列 max-width」流式布局，当前 `style.css` 实际提供了三类断点——`@media (max-width: 900px)` 缩小字号/内边距并调整 h2 `scroll-margin-top`；`@media print` 隐藏 `.controls`、`.exclude-panel`、`.filter-status` 并把页面边距清零；同时保留 `@media (prefers-color-scheme: dark)` 主题切换。
6. **新版 UI 区域样式**：
   - `.summary` 使用 `font-variant-numeric: tabular-nums` 保证统计数字齐列；
   - `.top-keys` 用 `display: flex; flex-wrap: wrap; gap` 包裹圆角胶囊标签；
   - `.card` / `.card-title` / `.status` / `.controls` 构成热力图卡片的统一外观；
   - `.exclude-panel` 基于 `<details>` + `<summary>` 的可折叠面板，内部 `.exclude-list` 使用 `grid-template-columns: repeat(auto-fill, minmax(230px, 1fr))` 多列网格；
   - `.graph-wrap` + `.graph-canvas` 承载未绑定命令折线图的独立绘图区；
   - 可排序列通过 `th button.sort` + `th[aria-sort]` 伪元素显示升/降三角。
7. **热图渲染模型**：`script.js` 常量数组 `LAYOUT` 声明 Apple 键盘键位坐标（x/y 键单位 + width/height），并通过 `KEY_LABEL` 映射 Unicode 符号；修饰符处理支持 `C-`, `M-`, `S-`, `s-`(Super), `A-`, `H-`；`PSEUDO` 正则过滤 `<menu-bar|tool-bar|tab-bar|mode-line|scroll-bar|divider|vertical-line>` 及 `mouse|wheel` 等非按键绑定。
8. **DOM 契约**：报告每 major mode 一个 `<section data-mode="...">`，内含 `<canvas id="heatmap">` 和 `<table>`；快捷键值以 `<code data-count="N">...</code>` 存储，避免从 mode 名构造 CSS 选择器（mode 名可能含 `/`）。这是脚本与生成 markup 之间的重要运行时常量契约。
9. **无障碍与交互反馈**：`.exclude-panel input[type="search"]`、`.controls select`、排序按钮均设置可见 focus 轮廓；`canvas[hidden]` 隐藏未激活热力图；`.empty` 空状态以左侧 3px 色条标识；`focus-chip` 以 `#cb0000` 高亮当前选中的 mode。
10. **新图表与“已键入字符”表样式**：`
.char-table tbody td:nth-child(3)\n` 针对仅含单个字符的第三列放大到 `font-size: 18px` 便于 CJK 识别；当快捷键列全为空时，通过附加 class `no-shortcuts`/`sparse-shortcuts` 让 `table-layout` 切回 `auto` 并缩减第 4 列到 `width: 20%`。

## 约定与约束

- 主题色统一使用 `#b00000`（强调色）、`#cb0000`（hover/focus 态）与 `#3c433c`（表头），新增界面元素应沿用该色调以保持生成报告一致性。
- 所有样式必须放在 `style.css`，不得在 Elisp 中内嵌散落 style 字符串；`script.js` 是唯一的前端脚本。
- 生成的 HTML 结构需遵守 `script.js` 对 DOM 的约定：每个 mode 对应带 `data-mode` 的 section、内含 `<canvas>` 与 `<table>`，快捷键数值写入 `<code data-count>`。
- 不引入第三方 UI 库、CSS 框架或编译步骤；保持“纯浏览器原生 + 两文件”的最小形态。
- 新增暗色主题支持时，须在对应的 `@media (prefers-color-scheme: dark)` 块中给出成对配色，禁止只改亮色分支。
- 响应式适配优先使用现有的 `900px` 窄屏断点与 `max-width: 100%; overflow-wrap: anywhere` 流式策略，不要新增不必要的网格/flex 重排断点。
