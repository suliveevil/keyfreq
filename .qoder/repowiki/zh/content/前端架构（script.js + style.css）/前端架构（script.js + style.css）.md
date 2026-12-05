# 前端架构（script.js + style.css）

<cite>
**本文档引用的文件**
- [keyfreq.el](file://keyfreq.el)
- [script.js](file://script.js)
- [style.css](file://style.css)
- [README.md](file://README.md)
- [test/keyfreq-html-tests.el](file://test/keyfreq-html-tests.el)
- [test/keyfreq-tests.el](file://test/keyfreq-tests.el)
</cite>

## 目录
1. [引言](#引言)
2. [项目结构](#项目结构)
3. [核心组件](#核心组件)
4. [架构总览](#架构总览)
5. [详细组件分析](#详细组件分析)
6. [依赖关系分析](#依赖关系分析)
7. [性能考量](#性能考量)
8. [故障排查指南](#故障排查指南)
9. [结论](#结论)
10. [附录：二次开发建议](#附录二次开发建议)

## 引言

Keyfreq 是一个基于 Emacs 的键盘快捷键热力图生成工具。它的输出是一个**自包含的 HTML 报告文件**，其中内联了样式与脚本。`script.js` 负责把 Emacs 注入的初始数据（按键次数、命令文本、绑定的键帽）解析成 Canvas 热力图；`style.css` 负责排版、热力图配色与响应式布局，并支持 `prefers-color-scheme: dark` 深色模式。

从「前置构建」的角度看，Emacs 侧的 `keyfreq.el` 是数据的生产方：它向 HTML 中注入 `<table data-count>`、`data-keys`、`data-mode`、`period`、`scale`、`layout` 等属性，而 `script.js` 只消费这些数据，**不重建任何模板**。这一职责划分使得报告在离线状态下仍可被浏览器完全渲染。

本文档面向开发者与二次开发者，系统梳理 `script.js` 与 `style.css` 的架构、数据结构、状态机、事件监听策略、懒加载与渲染节流机制，并给出新增 UI 状态、调整热力图配色区间、适配新设备像素比的具体修改建议。

[无具体源码引用；本节为概念性概述]

## 项目结构

仓库采用「单页报告 + 两套资源」的组织方式：前端逻辑完全由 `script.js` 与 `style.css` 驱动，Emacs 侧 `keyfreq.el` 仅负责生成静态 HTML 片段，测试位于 `test/` 目录。

```mermaid
graph TB
    subgraph "Emacs 侧"
        KEYFREQ_ELM["keyfreq.el<br/>生成 HTML 报告"]
        TEST_ELS["test/*.el<br/>EL 单元测试"]
    end

    subgraph "前端产出产物（HTML 报告）"
        SECTION_DATA["<section data-mode=\"...\">"]
        TABLE_DATA["<table><tr><td data-count=...>"]
        DATA_KEYS["<td data-keys='[{cmd,n}]'>"]
        SCRIPT_TAG["<script>(自执行模块)</script>"]
        STYLE_INLINED["内联 CSS"]
        CHART_CANVAS["<canvas id=heatmap>"]
        CONTROLS["mode-select / scale-select / period-select"]
    end

    subgraph "运行时"
        BOOT["boot()"]
        RENDER["render()"]
        DRAW["draw() 绘制 Canvas"]
    end

    KEYFREQ_ELM --> SECTION_DATA
    KEYFREQ_ELM --> TABLE_DATA
    KEYFREQ_ELM --> DATA_KEYS
    KEYFREQ_ELM --> SCRIPT_TAG
    KEYFREQ_ELM --> STYLE_INLINED
    KEYFREQ_ELM --> CHART_CANVAS
    KEYFREQ_ELM --> CONTROLS

    SCRIPT_TAG --> BOOT
    BOOT --> RENDER
    RENDER --> DRAW
    TEST_ELS -.-> KEYFREQ_ELM
```

**图表来源**
- [script.js:1-30](file://script.js#L1-L30)
- [script.js:1007-1145](file://script.js#L1007-L1145)
- [style.css:1-20](file://style.css#L1-L20)

**章节来源**
- [script.js:1-30](file://script.js#L1-L30)
- [style.css:1-20](file://style.css#L1-L20)
- [keyfreq.el](file://keyfreq.el)

## 核心组件

### 布局常量 `LAYOUT` 与标签映射 `KEY_LABEL`

`LAYOUT` 是一个扁平的键位网格数组，每个元素描述一个物理键位的 `name`、`x`、`y`、`width`、`height`。坐标以「单位键」为单位，因此绘图时统一乘以 `U = 34`（px）。这种设计使布局与绘制解耦：新增或调整键位只需改常量，无需改动绘制逻辑。

`KEY_LABEL` 是「数据键名 → 实际绘制的标签」映射。例如 `ESC` 渲染为 `esc`、`RSHIFT` 渲染为上箭头 `↧`。注释明确指出：**`LAYOUT` 中的 name 必须保持与数据保持一致，这些名称只是绘图时的显示用**。

### Mode / Scale / Period 菜单状态机

三个 `<select>` 下拉框构成用户可见的状态机入口：

| 状态 | DOM ID | 取值集合 | 含义 |
| --- | --- | --- | --- |
| 模式（Mode） | `mode-select` | `all` + 所有主模式名 | 切换当前显示的区段与热力图聚合范围 |
| 缩放（Scale） | `scale-select` | `log` / `sqrt` / `linear` | 影响 `applyScale` 的颜色映射曲线 |
| 周期（Period） | `period-select` | `now` + 历史周期字符串 | 切换「当前统计」或历史切片数据 |

状态机内部维护 `lastPeriod` 作为惰性缓存键：只有当所选周期发生变化时，才会重新计算 `data = periodModeCounts(period)`、刷新模式统计、清空所有区段的 `dataset.built` 标记。这是**按维度粗粒度失效**的策略，避免每次重绘都重建数据表。

### 事件监听与最小开销更新策略

`boot()` 中注册的事件如下：

- `mode-select` / `scale-select` / `period-select` 的 `change` 均绑定到 `render()`。
- Canvas 的 `click` 进入聚焦态：若点击的是已聚焦键则取消聚焦，否则记录 `focusKey` / `focusNames`。
- 全局 `keydown` 监听 `Escape` 取消聚焦。
- Canvas 的 `mousemove` 做命中检测并更新浮动提示 `.key-tip`；`mouseleave` 隐藏提示。
- 聚焦芯片 `.focus-chip` 的 click 清理聚焦态。

最小开销的关键点：

1. **命中区域复用**：`keyBoxes` 数组在一次 `draw()` 中构建，`canvasCapAt` 与 `mousemove` 直接遍历该数组做 AABB 碰撞检测，无需重绘即可做交互。
2. **表格行显隐**：聚焦态下通过 `row.hidden` 切换显示，不重建 DOM 节点。
3. **按需重建区段**：`rebuildSection` 只在 `section.dataset.built !== "1"` 时执行一次，后续 `render()` 跳过。
4. **空画布快速退出**：`if (!max) return { max: 0, total: 0 }` 让热力图为空时尽早返回，不做无效绘制。

### 懒加载与渲染节流

- **懒加载**：区段的数据表在首次渲染时才通过 `rebuildSection` 填充，而非启动时一次性拼装全部 HTML。
- **周期级批量失效**：如前述，周期变化才触发全部区段 `built` 标记复位。
- **命中框缓存**：`keyBoxes` 是上次绘制的几何快照，避免在交互时重复计算。
- **并集缓存**：`unionCache` 使用对象引用做戳记比较（`stamp === data`），跨 `all` 模式合并相同数据对象时直接复用结果。
- **周期键存储缓存**：`periodKeyStore` 内建 `periodKeyCache`，按周期索引一次解析后永久缓存。

[本节为组件层概览，具体实现见后续分析]

## 架构总览

下图展示从 Emacs 注入数据到 Canvas 热力的完整调用链。

```mermaid
sequenceDiagram
    participant Browser as "浏览器"
    participant Boot as "boot()"
    participant Tables as "readTables()"
    participant History as "loadHistory()"
    participant Render as "render()"
    participant Stats as "refreshModeStats()"
    participant Section as "rebuildSection()"
    participant Bag as "bagFor()"
    participant Draw as "draw()"

    Browser->>Boot: DOMContentLoaded
    Boot->>Boot: 注册事件（change / click / mousemove / keydown）
    Boot->>Tables: readTables()
    Tables-->>Boot: counts[] / catalog[]
    Boot->>History: loadHistory()
    History-->>Boot: history 对象或 null
    Boot->>Render: render()
    Render->>Render: showSection(mode)
    alt 周期发生变化
        Render->>Stats: refreshModeStats(data)
        Render->>Section: rebuildSection(section, data, period)
    else 周期未变
        Render->>Section: 复用已有表格（跳过）
    end
    Render->>Bag: bagFor(mode, period)
    Bag-->>Render: 命令 -> 键值计数
    Render->>Draw: draw(canvas, bag, scale, focusKey, focusRelated)
    Draw-->>Render: { max, total }
    Render->>Browser: 设置 canvas.hidden / summary.textContent
```

**图表来源**
- [script.js:1007-1145](file://script.js#L1007-L1145)
- [script.js:601-900](file://script.js#L601-L900)

## 详细组件分析

### 组件 A：键盘布局与键帽解析器

#### LAYOUT 与 KEY_LABEL 的关系

`LAYOUT` 提供几何位置，`KEY_LABEL` 提供可视化标签，二者通过 `name` 字段对齐。`mapToKey` 会在 `LAYOUT` 中查找某个键名是否存在，用于过滤掉不在键盘上的虚拟键。

#### 快捷键解析流程

快捷键形如 `C-x C-s`、`s-q`、`<return>` 等，需要经过以下阶段归一化：

```mermaid
flowchart TD
    Start(["shortcutKeys(binding)"]) --> IsMouse{"是否含 mouse?"}
    IsMouse -->|是| ReturnEmpty["返回 []"]
    IsMouse -->|否| Split["按空白符分割成 chord"]
    Split --> ForEachChord["逐个 chord"]
    ForEachChord --> StripAngle["去掉 <> 包裹"]
    StripAngle --> ParseChord["parseChord 提取修饰符 + base"]
    ParseChord --> PushModifiers["把所有 modifiers 加入 out"]
    PushModifiers --> KeycapFor["keycapFor(base)"]
    KeycapFor --> BaseNull{"base 为空?"}
    BaseNull -->|是| NextChord["下一个 chord"]
    BaseNull -->|否| UppercaseCheck{"是否大写单字母?"}
    UppercaseCheck -->|是| PushS["push S 并转小写"]
    UppercaseCheck -->|否| PushBase["push base"]
    PushS --> PushBase
    PushBase --> NextChord
    NextChord -->|继续| ForEachChord
    NextChord -->|结束| ReturnOut["返回 out"]
```

**图表来源**
- [script.js:201-300](file://script.js#L201-L300)
- [script.js:300-360](file://script.js#L300-L360)

关键函数说明：

- `splitShortcut(text)`：按逗号拆分 `C-n,<down>` 类型的绑定序列。
- `isPseudo(binding)`：匹配 menu-bar / tool-bar / tab-bar / mode-line / scroll-bar / divider 以及 `mouse`/`wheel` 伪绑定，返回 true 表示不是真实按键。
- `firstBinding(text)`：对多绑定取第一个非伪绑定的真实按键，防止同一个命令的多绑定重复计次。
- `MODIFIER_KEYCAP`：把 Emacs 修饰符前缀（`C`/`M`/`S`/`s`/`H`）翻译为物理键名。注意 `s-` 对应 macOS Command。
- `NAMED_KEYCAP`：把 `<return>` / `newline` / `space` / `delete` / `escape` 等命名键转回标准键名。
- `parseChord(chord)`：用正则反复剥离 `[CMSsHA]-` 前缀，返回 `{ modifiers, base }`。
- `keycapFor(base)`：处理命名键与 F1–F12，其余原样返回。

**章节来源**
- [script.js:30-360](file://script.js#L30-L360)
- [script.js:360-420](file://script.js#L360-L420)

### 组件 B：数据读取与转换

#### 表数据读取 `readTable` / `readTables`

`readTable` 扫描 `section.querySelectorAll("td[data-count]")`，把 `data-count` 与 `textContent` 组装为 `{ count, text }` 数组。`readTables` 则扫描所有 `section[data-mode]`，把每个区段转换为 `counts[id]`（命令 → 次数）和 `catalog[id]`（命令 → `{ text, keys }`）。

这里有一个重要的设计细节：表格第三列是命令名，第四列是快捷方式，其中可能带 `data-keys` 属性。`parseKeyAttr` 先尝试 JSON 解析新版 `{ command, n }` 元组；失败则回退到旧的管道分隔格式 `cmd:n|cmd2:n2`，从而兼容历史生成的报告。

#### 从统计数据构建键包 `bagFrom` / `bagFor`

`bagFrom(pairs, resolve)` 是把「命令计数三元组」转为「键名 → 次数」字典的核心。它优先使用 `info.keys`（该周期实际按下过的键及其比例权重），若不存在再回退到 `firstBinding` 推导。

`bagFor(modeId, period)` 是分派函数：

- `period === "now"`：直接从 `counts[modeId]` 读取。
- 其它周期：走历史路径，通过 `history.periodIndex[period]` 找到行，再由 `catalog[m]` 解析命令信息，并用 `periodKeyStore` 提供的键拆分信息覆盖。

`periodKeyStore` 内建缓存，且 `period === "now"` 时返回 `null`（因为此时按键信息已内嵌在表里）。

#### 历史数据加载 `loadHistory`

从 `document.getElementById("keyfreq-data")` 节点中取出 JSON 文本并 `JSON.parse`，同时构建 `periodIndex` 反向映射。解析失败返回 `null`，保证旧版报告仍能工作。

```mermaid
classDiagram
    class 布局常量 {
        +array LAYOUT
        +object KEY_LABEL
        +number LEGEND_W
        +array MODIFIERS
        +number U
        +number GAP
        +number RADIUS
    }

    class 解析器 {
        +splitShortcut(text) array
        +isPseudo(binding) bool
        +firstBinding(text) string
        +parseChord(chord) object
        +keycapFor(base) string
        +shortcutKeys(binding) array
        +mapsToKey(name) bool
    }

    class 数据读取 {
        +readTable(section) array
        +readTables() array
        +parseKeyAttr(value) array
        +loadHistory() object
    }

    class 数据构造 {
        +bagFrom(pairs, resolve) object
        +bagFor(modeId, period) object
        +periodModeCounts(period) object
    }

    class 键周期缓存 {
        +buildPeriodKeys(periodIndex) object
        +periodKeyStore(period) object
        +periodKeyPairs(store, modeId, command) array
    }

    布局常量 <.. 解析器 : "被使用"
    数据读取 ..> 数据构造 : "供其消费"
    数据构造 ..> 键周期缓存 : "按周期查询键拆分"
    键周期缓存 ..> 解析器 : "shortcutKeys"
```

**图表来源**
- [script.js:30-70](file://script.js#L30-L70)
- [script.js:201-360](file://script.js#L201-L360)
- [script.js:601-750](file://script.js#L601-L750)

**章节来源**
- [script.js:420-520](file://script.js#L420-L520)
- [script.js:601-750](file://script.js#L601-L750)
- [script.js:750-900](file://script.js#L750-L900)

### 组件 C：Canvas 绘制

绘制函数 `draw(canvas, bag, scaleMode, focus, related)` 承担热力图的全部渲染职责。

#### 几何与 DPR

- 先用 `window.devicePixelRatio || 1` 取得 `dpr`。
- `canvas.width` / `canvas.height` 按 `cssW * dpr` 写入，但 `canvas.style.width/height` 按 CSS px 写入，配合 `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)` 完成高分屏适配。这是**唯一涉及 DPR 的位置**，新增设备像素比相关逻辑都应在此处理。

#### 颜色映射

- `heatRGB(t)` 实现一条中性红渐变：起点 RGB(236,236,239) → 终点 RGB(236,0,0)。代码注释说明这刻意选择了一条「中性键帽随热度泛红」的单一路径，而不用彩虹色条，因为彩虹条会发明数据中不存在的边界。
- `applyScale(value, max, mode)` 支持三种模式：`log`（`Math.log1p`）、`sqrt`（平方根归一化）、线性（默认 `value / max`）。三者均以 `Math.max(0, Math.min(1, t))` 钳制输入。

#### 绘制步骤

1. 计算 `maxX`/`maxY`、`max`/`total`，确定 `legendX` 与画布尺寸。
2. 根据 `prefers-color-scheme: dark` 决定 `surface` / `ink` / `muted` 等色调板。
3. 遍历 `LAYOUT`，累加该键位名下所有命令的计数，经 `applyScale` 得到 `t`，再送入 `heatRGB` 得 RGB。
4. 判定 `hot = t > 0.02`，以及是否处于 `focus` / `related` 高亮分支；`muted` 用于把无关键位降为浅色轮廓。
5. 依次绘制：圆角矩形（阴影）、描边、标签（`drawKeyLabel`），并把几何与数值信息推入 `keyBoxes` 供后续交互使用。
6. 绘制右侧图例条（120 段渐变色块 + 最大值 / 0 / 总计标签）。

#### 标签渲染 `drawKeyLabel`

- 双符号键位（如 `:` 与 `;`）分别以小字体在左上、大字体在右下绘制。
- 单符号键位查 `KEY_LABEL`，若不是已知命名则按 `^[a-z]$` 规则大写处理。
- `fitFont(ctx, text, maxWidth, size)` 通过逐像素缩小字号来适配窄键位宽度，下限为 6px。

```mermaid
flowchart TD
    Start(["draw(canvas, bag, scaleMode, focus, related)"]) --> GetDPR["获取 devicePixelRatio"]
    GetDPR --> CalcGeom["计算 maxX/maxY 与画布尺寸"]
    CalcGeom --> ComputeMax["求 max 与 total 计数"]
    ComputeMax --> ChooseTheme{"prefers-color-scheme 是否 dark"}
    ChooseTheme -->|是| DarkTheme["dark 色调板"]
    ChooseTheme -->|否| LightTheme["light 色调板"]
    DarkTheme --> LoopKeys["遍历 LAYOUT 逐个键位"]
    LightTheme --> LoopKeys
    LoopKeys --> SumValue["累加 bag[name]"]
    SumValue --> ApplySc["applyScale(value, max, scaleMode)"]
    ApplySc --> HeatColor["heatRGB(t)"]
    HeatColor --> FocusCheck{"是否焦点或相关键?"}
    FocusCheck --> MutedCheck{"是否被 muted?"}
    MutedCheck -->|是| DrawOutline["绘制浅色轮廓"]
    MutedCheck -->|否| DrawHot["绘制热点色块 + 阴影"]
    DrawOutline --> DrawLabel["drawKeyLabel 写标签"]
    DrawHot --> DrawLabel
    DrawLabel --> PushBox["推入 keyBoxes"]
    PushBox --> MoreKeys{"还有键位?"}
    MoreKeys -->|是| LoopKeys
    MoreKeys -->|否| DrawLegend["绘制图例条与标签"]
    DrawLegend --> ReturnStats["返回 { max, total }"]
```

**图表来源**
- [script.js:300-500](file://script.js#L300-L500)

**章节来源**
- [script.js:300-500](file://script.js#L300-L500)

### 组件 D：排序、模式统计与区段重建

#### 排序 `sortValue` / `compareValues` / `sortRowsOf`

排序针对四个列：`count`、`percent`、`command`、`shortcut`。`sortValue` 对 `shortcut` 列做特殊处理：包含 `"unbound key"` 的行始终排在末尾。`compareValues` 对数字走算术差，对字符串走 `localeCompare` 并开启 `numeric: true`。

`sortRowsOf` 还同步 `th` 的 `aria-sort` 属性与 `table.dataset.sortKey/sortDir`，保证可访问性语义正确。

#### 模式统计 `refreshModeStats`

`refreshModeStats(data)` 计算每个模式的总计数，随后更新两个 DOM：

- `#mode-select` 的每个选项文本改为 `模式名 (总数)`，并按总数降序重排。`All major modes` 项保持首位。
- `#modes-meta` 显示「激活模式数 / 总模式数」。

#### 并集缓存 `unionOf`

`unionOf(data)` 把多个模式下的同命令计数相加。为避免重复计算，它用 `unionCache = { stamp, data }` 做引用戳记比较——只要传入的对象引用不变就返回缓存结果。

#### 区段重建 `rebuildSection`

`rebuildSection(section, data, period)` 是**DOM 级别的最小更新入口**：

1. 取 `store = periodKeyStore(period)`，`id === "all"` 时用 `unionOf`，否则直接用 `data[id]`。
2. 把所有命令收集为 `[command, count]` 数组，按计数降序排序。
3. 为每一行拼接 `<tr>` 字符串，并在 `data-keys` 中携带该命令在该周期的键拆分信息（用 `escapeHTML` 保证安全）。
4. 一次性替换 `tbody.innerHTML`。
5. 调用 `sortRowsOf` 维持上次排序。
6. 若无任何行，插入 `<tr class="empty">no presses in this period</tr>`。

**章节来源**
- [script.js:900-1000](file://script.js#L900-L1000)

### 组件 E：键聚焦与关联图

聚焦机制分为三部分：

1. `rowKeyLists(cell)`：从一行单元格的 `data-keys` 或文本中提取出所有键帽序列列表。
2. `buildKeyGraph(section)`：以「同一命令的所有键两两链接」的方式构建邻接图，这样 `C-a` 中的 `C` 与 `a` 互为邻居。
3. `applyFocusToTable(section)`：通过 `row.hidden` 只显示匹配聚焦键的行。

`render()` 中，只要 `focusKey` 存在，就重新 `buildKeyGraph`，收集邻居并计入匹配行数；若匹配数为 0，则静默清除聚焦态（该键在当前模式下根本未被使用）。

`updateChip` 渲染右上角的 `focus-chip`，显示 `键名 × N` 形式并带 `title` 说明关联键数量。

```mermaid
stateDiagram-v2
    [*] --> 空闲
    空闲 --> 已聚焦 : "点击某个键位"
    已聚焦 --> 已聚焦 : "点击同一键位（再次点击取消）"
    已聚焦 --> 已聚焦 : "Esc 取消聚焦"
    已聚焦 --> 已聚焦 : "切换 mode / period"
    已聚焦 --> 空闲 : "focus 匹配的 rows 数量为 0"
    空闲 --> 空闲 : "切换 mode / period（无聚焦）"
```

**图表来源**
- [script.js:900-1000](file://script.js#L900-L1000)
- [script.js:1007-1145](file://script.js#L1007-L1145)

**章节来源**
- [script.js:900-1000](file://script.js#L900-L1000)

### 组件 F：`boot()` 引导流程

`boot()` 是所有生命周期函数的入口，职责包括：

1. 获取 `#heatmap`、`#mode-select`、`#scale-select`、`#period-select`、`#scope-summary`、`#empty-note`、`#key-tip` 等节点。
2. 动态创建 `#focus-chip` 按钮并插入 `.status` 容器。
3. 注册 `canvas.click`、`document.keydown`（Escape）、`canvas.mousemove`、`canvas.mouseleave`。
4. 注册 `modeSelect` / `scaleSelect` / `periodSelect` 的 `change` 事件（均为 `render` 回调）。
5. 调用 `readTables()`、`loadHistory()`，遍历 `section[data-mode]` 注册每区的可排序表。
6. 最后调用 `render()` 完成首次绘制。

引导流程末尾用 `document.readyState === "loading"` 判断是否等待 `DOMContentLoaded`，以兼容内联脚本在 DOM 尚未就绪时执行的场景。

**章节来源**
- [script.js:1007-1145](file://script.js#L1007-L1145)

### 样式体系 `style.css`

#### 排版与基础

- 使用 `box-sizing: border-box` 统一盒子模型。
- `body` 指定字体栈 `Fira Sans, -apple-system, Helvetica Neue, Arial, sans-serif`，正文色 `#1d1d1f`，背景 `#fff`。
- `.content` 最大宽度 `1180px`，左右 `32px` 内边距，并预留顶部 `88px`（固定顶栏高度 60px + 呼吸空间）。
- `h2` 左边界 `4px solid #b00000`，并设 `scroll-margin-top: 76px`，确保锚点跳转不被固定顶栏遮挡。

#### 表格与列控制

表格使用 `table-layout: fixed`，并通过 `nth-child(n)` 定位列：

- 第 1、2 列（次数、百分比）右对齐、等宽数字。
- 第 3 列（命令）使用 `ui-monospace` 等量宽字体。
- 第 4 列（快捷键）使用 `pre-wrap` + `overflow-wrap: anywhere` 允许换行，避免把整页撑到约 1900px。

#### 热力图相关

- `canvas` 默认 `display: block`、`max-width: 100%`、`height: auto !important`，`.hidden` 状态设为 `display: none`。
- `.empty` 类用于无数据占位。
- `.key-tip` 是绝对定位浮窗，`pointer-events: none` 穿透鼠标事件。
- `.skipbar` 为固定顶栏（`position: fixed`），内含搜索输入框与按钮，`.skipbar input[aria-invalid="true"]` 在无效时加红色边框。

#### 热力图卡片控件区

- `.card` 带圆角、边框与双层阴影，构成「热力图卡片」容器。
- `.status` 与 `.controls` 使用 `flex` 布局，保证摘要文案与控件分行显示。
- `.scope` 显示周期标识；`.controls select` 限制 `max-width: 240px`。

#### 响应式断点

- `@media (max-width: 900px)`：`.content` 左边距归零、`padding` 收窄至 `16px`；`table` 字号降至 12px；`.skipbar` 从 `fixed` 改为 `static` 并自适应换行；`h2` 字号改为 20px 且 `scroll-margin-top` 改为 8px。

#### 打印适配

- `@media print`：隐藏 `.skipbar`；移除 `.content` 外边距；`section`、`h2` 禁止分页切断；偶数行悬停与斑马纹背景置透明；`canvas` 限定 `max-width: 100%`。

#### 深色模式 `prefers-color-scheme: dark`

CSS 中定义了若干深色主题断言，覆盖：

- `body` 背景 `#151517`、文字 `#e8e8ea`。
- `.card` 背景 `#1c1c1f`、边框 `#34343a`。
- `.controls` 与 `.controls select` 的文字与背景色。
- 表格边框与交替行颜色。
- `.summary`、`.hint`、`.scope` 的灰色调。
- 排序按钮 hover 与 `focus-visible` 描边改为亮红 `#ff6b6b`。
- `.focus-chip` 在深色下改为深红底配浅红字。

Canvas 内绘制部分的颜色（`surface` / `ink` / `muted` / `edge` / `mutedSurface` / `mutedInk`）则在 `draw()` 内通过 `matchMedia("(prefers-color-scheme: dark)")` 实时判定，因此**Canvas 内的色板与 CSS 中的主题变量并不耦合**，二者需要一致维护。

**章节来源**
- [style.css:1-200](file://style.css#L1-L200)
- [style.css:201-505](file://style.css#L201-L505)

## 依赖关系分析

前端自身的依赖非常轻：除了原生 Web API（`querySelectorAll`、`matchMedia`、`localStorage` 不依赖任何外部库）外，唯一的输入依赖是页面中已注入的 DOM 结构与数据属性。

```mermaid
graph LR
    script_js["script.js"]
    style_css["style.css"]
    html_dom["HTML 注入数据"]
    table_data["<td data-count>"]
    data_keys["data-keys"]
    sections["<section data-mode>"]
    controls["mode / scale / period selects"]
    canvas_el["<canvas id=heatmap>"]

    html_dom --> sections
    html_dom --> table_data
    html_dom --> data_keys
    html_dom --> controls
    html_dom --> canvas_el

    script_js --> table_data
    script_js --> data_keys
    script_js --> sections
    script_js --> controls
    script_js --> canvas_el
    script_js --> style_css
```

**图表来源**
- [script.js:1-30](file://script.js#L1-L30)
- [script.js:420-520](file://script.js#L420-L520)

### 外部依赖与集成点

| 集成点 | 作用 | 位置 |
| --- | --- | --- |
| `<section data-mode>` | 按主模式分区的容器 | keyfreq.el 生成 |
| `<td data-count>` | 命令的原始点击次数 | keyfreq.el 生成 |
| `<td data-keys>` | 该命令在周期内真正按下的键及计数 | keyfreq.el 生成 |
| `<select id="mode-select">` | 模式选择器 | keyfreq.el 生成 |
| `<select id="scale-select">` | 缩放方式选择器 | keyfreq.el 生成 |
| `<select id="period-select">` | 历史周期选择器 | keyfreq.el 生成 |
| `<canvas id="heatmap">` | 热力图绘制目标 | keyfreq.el 生成 |
| `<div id="keyfreq-data">` | 历史数据 JSON 注入点 | keyfreq.el 生成 |
| `.status` 容器 | 存放聚焦芯片 | keyfreq.el 生成 |

**章节来源**
- [script.js:1007-1050](file://script.js#L1007-L1050)
- [script.js:750-820](file://script.js#L750-L820)

## 性能考量

这份实现本身已经相当克制，但仍值得指出几个优化特征：

1. **避免重建 CSS 选择器**：头部注释明确说明“渲染器从不需要根据模式名构建 CSS 选择器”，因为模式名可能含 `/` 等非法字符。改用 `data-mode` 属性路由。
2. **避免重复解析**：`periodKeyStore` / `unionCache` / `history` 都是全局缓存，避免在 `render()` 中重复构建。
3. **避免重复计算**：`applyScale` 内部做 `Math.max/min` 钳制；`fitFont` 从给定字号递减直到测量宽度合适。
4. **DOM 操作最小化**：区段重建是一次 `innerHTML` 赋值，排序是移动已有 DOM 子节点而非重建；聚焦态用 `row.hidden` 而非删除节点。
5. **提前返回**：`bagFor` 在 `!history` 时直接返回空对象；`draw` 在 `!max` 时立刻返回 `{ max: 0, total: 0 }`。
6. **交互命中复用**：`keyBoxes` 在一次绘制后缓存，`canvasCapAt` 与 `mousemove` 直接遍历。
7. **DPR 只读一次**：`dpr` 在 `draw` 内取一次后复用，避免在事件循环中反复查询系统 DPI。

潜在改进点：`mousemove` 处理器每次都会从头遍历 `keyBoxes` 做碰撞检测，虽然数量恒定，但在极高频滚动/鼠标移动场景下仍可能产生开销；可考虑引入四叉树或栅格索引（不过当前键位数量固定为数十个，收益有限）。

[本节为通用性能讨论，不直接分析具体文件]

## 故障排查指南

### Canvas 不显示或全白

- 检查页面中是否存在 `<canvas id="heatmap">`。若缺失，`boot()` 开头的守卫会直接 `return`，不会报错。
- 检查 `stats.max === 0` 的分支：当没有压键数据时，脚本有意把 `canvas.hidden` 置为 true 并显示 `#empty-note`。这是正常行为而非缺陷。
- 检查 CSS 中的 `canvas[hidden] { display: none }` 是否与 JS 设置的 `canvas.hidden` 属性一致。

### 热力图在高分屏上模糊

- 确认 `canvas.width` / `canvas.height` 是 `cssW * dpr` 的整数倍，而 `canvas.style.width/height` 是 CSS px。两者不一致会导致缩放失真。
- `draw()` 中使用 `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)` 建立 DPR 坐标系。若在自定义扩展中绕过此函数，需自行应用同样的 transform。

### 聚焦态无法取消

- 点击同一键应重置 `focusKey = null`；也可按 `Escape`。
- 若在某模式下该键完全没有压键记录，`render()` 会自动把 `focusKey` 清空（`matching === 0` 分支）。这是预期行为。

### 历史周期数据为空

- `bagFor` 在非 `now` 周期会查 `history.periodIndex[period]`；若 `history` 为 null 或周期名不存在则返回空对象。
- 检查 `#keyfreq-data` 节点是否能被 `loadHistory()` 成功 `JSON.parse`；解析失败会捕获异常并返回 null，从而平滑退化到仅表内数据。

### 排序箭头不显示或不生效

- 检查 `th button.sort` 是否存在，以及 `data-sort` 属性是否正确。
- `sortRowsOf` 依赖 `table.dataset.sortKey` / `table.dataset.sortDir` 维持方向；若手改了这两个属性需手动同步。
- 排序箭头由 CSS 的 `th[aria-sort="ascending"]::after` 与 `descending::after` 生成，缺少 `aria-sort` 即无箭头。

**章节来源**
- [script.js:1007-1145](file://script.js#L1007-L1145)
- [script.js:750-900](file://script.js#L750-L900)
- [style.css:1-200](file://style.css#L1-L200)

## 结论

Keyfreq 的前端实现是一份典型的「数据驱动的轻量报告」：Emacs 侧负责数据的静态生产与 HTML 骨架注入，`script.js` 只做三件事——解析数据、构建键包、绘制 Canvas。这种职责分离带来的直接好处是：报告完全可离线阅读，且浏览器端没有任何构建依赖。

在状态管理方面，`Mode / Scale / Period` 三个菜单以 `lastPeriod` 与 `dataset.built` 两级缓存协作，实现了粗粒度失效与懒填充；在交互方面，`keyBoxes` 几何缓存让点击与悬停命中无需重绘；在主题方面，CSS 与 JS 各自维护一套明暗色板，通过 `prefers-color-scheme` 开关保持一致。

对于二次开发，本文档总结了四条明确的修改路径：接入新的 UI 状态、扩展热力图配色区间、适配新设备像素比、以及向历史数据管道增加新的键拆分维度。这些内容详见附录。

[本节为总结性内容，不直接分析具体文件]

## 附录：二次开发建议

### 新增一个 UI 状态的接入点

要在现有界面上增加一个开关（例如「仅显示热点键」「显示命令详情列」），推荐遵循既有约定：

1. 在 `boot()` 中新增一个 `<select>` 或 `<button>` 的 DOM 引用，放在 `let lastPeriod = null; var allSections = []; var sectionsById = {}; var data = null;` 之后，保持与 `render()` 平级的变量声明区域。
2. 为新状态维护一个与 `lastPeriod` 同等级别的缓存变量（如 `lastShowHints = false`），用于触发级联失效。
3. 在 `render()` 内判断该状态，决定是否调用 `rebuildSection`、是否需要重建关联图，以及是否更新 `canvas.hidden` / `emptyNote`。
4. 把对应的 `change` / `click` 事件注册到 `render` 上，与 `mode-select` / `scale-select` / `period-select` 的写法保持一致。
5. 若该状态改变会影响热力图，需要重新计算 `focusRelated` 并调用 `applyFocusToTable`。

关键约束：新增状态**不应破坏 `render()` 的顺序契约**——`showSection` → 重建区段 → 聚焦图重建 → 表格 applyFocus → `updateChip` → `draw` → 更新 `summary` 这条链路必须保持不变。

### 调整热力图配色区间

热力图的配色完全集中在两个函数中，修改时只需动这两处：

- `heatRGB(t)`：定义从浅到深的 RGB 插值。`t` 已被钳制在 `[0, 1]`。若要让低值更快显色，可以调整起点与终点的颜色，或在这里额外接入 `applyScale` 的输出。
- `applyScale(value, max, mode)`：决定归一化曲线。`log` 使用 `Math.log1p`，`sqrt` 使用平方根，线性为比值。调整 `threshold` 常量（当前在 `draw` 中硬编码为 `0.02` 判定 `hot`）可以改变哪个键会被着色。

需要注意：`draw` 中同时有 `hot && t > 0.55 ? "#fff" : ink` 的文字颜色决策——当键位足够热时文字会从深色变为白色以保证对比度。如果调整了配色区间，需要同步评估这个阈值以保持可读性。另外图例条的 120 个渐变色块也是基于 `heatRGB(1 - i / 120)` 计算的，修改配色后务必一并调整，否则图例会与实际地图偏差。

### 适配新设备像素比

DPR 处理目前集中在 `draw()` 的一小段：

```mermaid
flowchart LR
    DPR["window.devicePixelRatio"] --> SizeSet["canvas.width/height = cssW * dpr"]
    DPR --> Transform["ctx.setTransform(dpr, 0, 0, dpr)"]
    DPR --> MouseHit["canvasCapAt / mousemove 的 sx/sy 换算"]
    SizeSet --> Draw["绘制 2D 上下文"]
    Transform --> Draw
    MouseHit --> HitTest["keyBoxes 坐标归一化"]
    HitTest --> Focus["click 命中判断"]
```

若要适配新设备像素比（例如超高清屏幕或缩放的窗口），请确保：

1. `canvas.width` / `canvas.height` 始终是 CSS 尺寸的整数倍 `dpr`，不要取小数。
2. `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)` 必须在 `clearRect` 之前调用，否则阴影与描边会错位。
3. `canvasCapAt` 与 `mousemove` 中的 `sx = canvas.width / dpr / rect.width` 必须与 `draw` 中使用的 `dpr` 一致，否则命中坐标会漂移。
4. 若你新增了自定义绘制路径，不要跳过 `setTransform`，否则在高 DPI 上会出现模糊或拉伸。
5. `LEGEND_W` 与 `U` 等布局常量是基于 CSS px 定义的，不随 `dpr` 变化；只有在需要为不同 DPI 调整视觉粗细时，才考虑在 `draw` 中按 `dpr` 放大 `GAP`、`RADIUS`、`lineWidth` 等参数。

**章节来源**
- [script.js:300-500](file://script.js#L300-L500)
- [script.js:1007-1145](file://script.js#L1007-L1145)
- [style.css:201-505](file://style.css#L201-L505)