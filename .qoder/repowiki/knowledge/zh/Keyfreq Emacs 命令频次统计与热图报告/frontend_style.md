## 概述

本仓库是一个 Emacs Lisp 包（`keyfreq.el`），其前端部分由 `style.css` 与 `script.js` 两个文件组成。它们**不是独立的 Web 应用**，而是被内联到每次生成的 HTML 报告中作为自包含的可视化输出：CSS 提供样式，JS 在浏览器中读取 `section[data-mode]` 内的 `<canvas>` 和表格，渲染交互式键盘热图。

不存在 Tailwind、SCSS、CSS-in-JS、组件库或设计 token 文件；样式采用传统扁平 CSS，JS 为原生 IIFE，无任何打包/构建依赖。

## 关键文件

- `style.css` — 全部视觉规则（字体、颜色、表格、热力图 canvas、顶部 fixed `skipbar` 等）
- `script.js` — 键盘布局数据 + 解析命令绑定并绘制热力图的渲染器

## 架构与设计约定

1. **CSS 组织方式**：按文档语义分区块注释分组——`content`、`tables`、`heat map`、`skip bar`；无 BEM 类名命名、无前缀工具类、无变量集中管理。主题色集中在 `#b00000`（标题、按钮、无效边框）、深灰表头 `#3c433c`、浅灰斑马纹 `#f7f7f7`、正文 `#1d1d1f` / `#666`。
2. **排版系统**：全局使用 `box-sizing: border-box`；正文 font-family 回退链为 `"Fira Sans", -apple-system, "Helvetica Neue", Arial, sans-serif`；数字列使用 `font-variant-numeric: tabular-nums; white-space: nowrap` 保持对齐；monospace 列（命令、快捷键）使用 `ui-monospace, SFMono-Regular, Menlo, monospace`。
3. **布局约束**：`.content` 固定最大宽度 `max-width: 1180px; margin: 0 auto`；顶部 `.skipbar` 通过 `position: fixed; top: 0` 常驻，高度 60px，页面 padding 因此预留 88px；各 section 标题带 `scroll-margin-top: 76px` 以避开固定导航条。
4. **热图渲染模型**：`script.js` 用常量数组 `LAYOUT` 声明 Apple 键盘的键位布局（行/列坐标 + 宽/高），并通过 `KEY_LABEL` 把特殊按键映射为 Unicode 符号；修饰符处理支持 `C-`, `M-`, `S-`, `s-`(Super), `A-`, `H-`，并用 `PSEUDO` 正则排除 menu-bar/tool-bar/mouse 等非按键绑定。
5. **DOM 约定**：报告每 major mode 一个 `<section data-mode="...">`，内部有 `<canvas>` 和 `<table>`；快捷键值以 `<code data-count="N">...</code>` 存储，避免从 mode 名构造 CSS 选择器（mode 名可能含 `/`）。这是 JS 侧与生成的 markup 之间的重要契约，见 `script.js` 头部注释。
6. **无障碍与交互**：`.skipbar input[aria-invalid="true"]` 加红边框 + 浅色背景；`canvas[hidden]` 隐藏未激活的热力图；`.empty` 空状态区域用左侧 3px 色条标识；输入框宽度受 `width: 260px; max-width: 40vw` 双约束。
7. **移动端响应式策略**：整体采用「单列、固定 max-width」的流式布局；没有媒体查询，也没有网格/flex 切换断点；主要通过 `max-width: 100%`、`overflow-wrap: anywhere` 让内容在窄屏上折行，表格列靠 `text-align` 而非 flex 重排。
8. **无构建环节**：`style.css` 与 `script.js` 不被任何预处理器处理（项目根无 `package.json`、`tailwind.config.*`、`.scss` 入口），`keyfreq.el` 直接把它们内联进生成的 HTML。

## 约定与约束

- 主题色统一使用 `#b00000`（强调色）和 `#3c433c`（表头），新增界面元素应沿用该色调，以保持生成报告的一致性。
- 所有样式必须放在 `style.css`，不得在 Elisp 中内嵌散落的 style 字符串；`script.js` 是唯一的前端脚本。
- 生成的 HTML 结构需遵守 `script.js` 对 DOM 的约定：每个 mode 对应一个带 `data-mode` 的 section，内含 `<canvas>` 与 `<table>`，快捷键数值写入 `<code data-count>` —— 这些是运行时强耦合契约（见 `script.js` 注释说明为何不用选择器匹配 mode 名）。
- 不引入第三方 UI 库、CSS 框架或编译步骤；若将来扩展前端能力，应保持“纯浏览器原生 + 两文件”的最小形态。
