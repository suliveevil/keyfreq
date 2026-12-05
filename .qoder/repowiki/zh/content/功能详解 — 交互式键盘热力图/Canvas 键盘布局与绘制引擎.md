# Canvas 键盘布局与绘制引擎

<cite>
**本文档引用的文件**
- [script.js](file://script.js)
- [style.css](file://style.css)
- [keyfreq.el](file://keyfreq.el)
- [README.md](file://README.md)
</cite>

## 目录
1. [简介](#简介)
2. [项目结构](#项目结构)
3. [核心组件](#核心组件)
4. [架构总览](#架构总览)
5. [详细组件分析](#详细组件分析)
6. [依赖关系分析](#依赖关系分析)
7. [性能考量](#性能考量)
8. [故障排查指南](#故障排查指南)
9. [结论](#结论)

## 简介
本文件系统性地梳理前端渲染层中基于 HTMLCanvasElement 的键盘热图实现：Apple 物理键盘布局的「单位矩阵」表示法、逻辑键名到打印字符的映射表、缩放与着色模型、设备像素比适配流程，以及 `draw` 主绘制管线的完整步骤。文档同时给出布局常量（U、GAP、RADIUS）、颜色插值函数 `heatRGB`、缩放函数 `applyScale`、字体自适应 `fitFont`、双图例键标签 `drawKeyLabel`、命中矩形收集与 hit-test 等关键子流程的交互关系，并提供可操作的排错清单。

## 项目结构
渲染逻辑集中在脚本文件中，样式由内联样式表提供，HTML 骨架由 Emacs Lisp 模板生成后嵌入报告。脚本以立即执行闭包加载，从 DOM 读取模式数据并驱动唯一的全局 Canvas。

```mermaid
graph TB
    subgraph "DOM 层"
        C1["canvas#heatmap"]
        C2["table 行 data-count / data-keys"]
        C3["控制区 select/mode/period/scale"]
    end
    subgraph "渲染引擎 (script.js)"
        D1["LAYOUT / KEY_LABEL"]
        D2["readTable / bagFrom / bagFor"]
        D3["draw: geometry + colour + label"]
        D4["keyBoxes hit-test"]
        D5["boot 事件绑定 & render 循环"]
    end
    subgraph "样式 (style.css)"
        S1["canvas 响应式尺寸"]
        S2["暗色主题配色"]
        S3[".key-tip 悬浮提示"]
    end
    subgraph "生成器 (keyfreq.el)"
        G1["插入 canvas + section[data-mode]"]
        G2["表格列 times/%/command/shortcut"]
    end

    G1 --> C1
    G2 --> C2
    C1 --> D3
    C2 --> D2
    C3 --> D5
    D3 --> D4
    D4 --> C1
    D5 --> D2
    D2 --> D1
    C1 -.-> S1
    D3 -.-> S2
    C1 -.-> S3
```

**图表来源**
- [script.js:1-100](file://script.js#L1-L100)
- [script.js:260-470](file://script.js#L260-L470)
- [script.js:880-1145](file://script.js#L880-L1145)
- [style.css:120-180](file://style.css#L120-L180)
- [keyfreq.el:1546-1581](file://keyfreq.el#L1546-L1581)

**章节来源**
- [README.md:1-40](file://README.md#L1-L40)
- [keyfreq.el:1546-1581](file://keyfreq.el#L1546-L1581)

## 核心组件
- **布局定义**：`LAYOUT` 数组以「单位矩阵」描述整块 Apple 键盘；每个元素以 `name`、`x`、`y`、`width`、`height` 五个字段刻画一个键帽的物理尺寸和网格坐标。`name` 是「逻辑键名列表」，允许一个元素携带多个名称来表达同一物理键的两面字符。
- **标签映射**：`KEY_LABEL` 把逻辑名（如 `RET`、`TAB`、`CMD`、`left/up/down/right`）转换为实际要打印的符号或单词；对纯小写字母则回退为大写打印。
- **几何常量**：`U=34`（单位键宽，单位 px）、`GAP=2`（键帽间隙）、`RADIUS=6`（圆角半径）。
- **着色与缩放**：`heatRGB(t)` 把归一化热度 t ∈ [0,1] 映射为「中性白 → 红」渐变 RGB；`applyScale(value,max,mode)` 支持 `linear`/`sqrt`/`log` 三种映射。
- **主绘制入口**：`draw(canvas, bag, scaleMode, focus, related)` 完成单位矩阵→像素坐标转换、四类状态控制、阴影/描边/填充/标签绘制，并收集 `keyBoxes` 用于命中检测与悬浮提示。
- **辅助绘制**：`roundRect` 画圆角矩形；`fitFont` 自动缩小字号使文字不溢出键宽；`drawKeyLabel` 处理双图例键（如 `:`/`;`）的文字排版。
- **点击/悬浮焦点**：`keycapFor` 与 `NAMED_KEYCAP` 把 `<return>`、`<left>` 等命名键转为布局中的实际键名；`buildKeyGraph` 构建键之间关联图；鼠标移动与点击触发 `render()` 重绘。

**章节来源**
- [script.js:25-180](file://script.js#L25-L180)
- [script.js:201-330](file://script.js#L201-L330)
- [script.js:420-700](file://script.js#L420-L700)

## 架构总览
下图展示 `draw` 的整体管线：从遍历 LAYOUT 累加计数，到按缩放模式计算热度 t，再到三色值生成与状态分支，最后输出统计元组并返回。

```mermaid
flowchart TD
    Start([draw 入口]) --> ReadDPR["读取 devicePixelRatio"]
    ReadDPR --> SizeCanvas["设定 canvas.width/height × dpr<br/>同步 CSS 宽高不变"]
    SizeCanvas --> SetTransform["setTransform(dpr,0,0,dpr,0,0)"]
    SetTransform --> ClearCtx["clearRect 清除画布"]
    ClearCtx --> PickTheme["读取 prefers-color-scheme 确定表面/墨色"]
    PickTheme --> LoopKeys["遍历 LAYOUT"]
    LoopKeys --> AccValue["key.name 累加 bag[name]"]
    AccValue --> ScaleT["applyScale(value,max,scaleMode) → t"]
    ScaleT --> ColorRGB["heatRGB(t) 生成三色值"]
    ColorRGB --> StateCheck{"isFocus / relatedHere / muted / hot"}
    StateCheck --> DrawCap["fill: surface 或 rgb(,)"]
    DrawCap --> Stroke["stroke: 聚焦深红 / 相关或热点 / 边缘"]
    Stroke --> Shadow["非 muted 绘制阴影"]
    Shadow --> Label["drawKeyLabel: 双图例或居中文字"]
    Label --> RecordBox["push keyBoxes{ x,y,w,h,names,value,share }"]
    RecordBox --> MoreKeys{"还有键?"}
    MoreKeys -->|是| LoopKeys
    MoreKeys -->|否| Legend["legend 条: 120 段 heatRGB + max/0/total 标注"]
    Legend --> ReturnStats["返回 {max,total}"]
    ReturnStats --> End([结束])
```

**图表来源**
- [script.js:260-340](file://script.js#L260-L340)
- [script.js:360-470](file://script.js#L360-L470)

## 详细组件分析

### 布局常量与单位矩阵：LAYOUT
LAYOUT 是一个静态常量数组，每项代表一个键位区域，使用「单位矩阵」描述物理位置与相对尺寸，从而让不同屏幕上的整体比例保持一致。关键字段含义如下：

| 字段 | 类型 | 含义 |
| --- | --- | --- |
| name | string[] | 该物理键的所有逻辑名集合；多元素即一个物理键对应两个图形标签，例如 `['~', '`]` 或 `['!', '1']` |
| x | number | 网格起点横坐标（单位 = U） |
| y | number | 网格起点纵坐标（单位 = U） |
| width | number | 宽度，单位为 U |
| height | number | 高度，单位为 U |

各行的语义：
- 顶行：ESC / F1–F12 / ⏏，其中 ESC 稍宽（1.04），F 键为等宽的 1.0357。
- 第一行：`~/`、`!1` … `+=` 与 backspace（1.5 宽）。
- 第二行：TAB（1.5 宽）+ q ~ \|，以及花括号与反斜杠键。
- 第三行：CAPSLOCK（1.75 宽）+ a ~ l + `:/;`、`"`/`'` + RET（1.75 宽）。
- 第四行：左 Shift（2.25 宽）+ z ~ m + `,./` 与 `?/`、右 Shift（2.25 宽）。
- 第五行：G / C / M / CMD（1.25 宽）+ 空格（5 宽）+ R_CMD（1.25 宽）+ R_OPT + 方向键四枚（半高，0.5 高）。

注意左右箭头为 0.5 高，并且位于不同的 y 上，形成紧凑的倒三角排列。

**章节来源**
- [script.js:25-180](file://script.js#L25-L180)

### 逻辑名到打印字符：KEY_LABEL 映射表
`KEY_LABEL` 仅负责把「数据所使用的键名」变成屏幕上实际可见的标记，不参与数据键合。其作用包括：

- 把控制键打印为苹果官方 Glyph：`C` → `\u2303`、`M` → `\u2325`、`CMD` → `\u2318`、`R_OPT` → `\u2325`。
- 把功能键打印为专用符号：`TAB` → `\u21e5`、`CAPSLOCK` → `\u21ea`、`backspace` → `\u232b`、`RET` → `\u21a9`。
- 把 Shift 统一打印为 `⇧`：`S` 与 `RSHIFT` 都映射为 `\u21e7`。
- 把方向键打印为箭头：`left/up/down/right` → `\u2190/\u2191/\u2193/\u2192`。
- 空格打印单词 `space`；`esc` 打印单词 `esc`；`\u23cf`（⌫）映射为 `\u23fb`（Backspace）。
- 字母键若没有映射，则由 `drawKeyLabel` 中的正则 `^[a-z]$` 决定，直接大写打印。

这种「先查表，再退化为规则」的设计，使新增键只需要补充映射即可。

**章节来源**
- [script.js:15-40](file://script.js#L15-L40)
- [script.js:330-375](file://script.js#L330-L375)

### 几何与圆角：U、GAP、RADIUS 与 roundRect
- `U = 34`：一个网格单位的基准宽度（CSS 像素）。所有行列间距、字号、阴影偏移都以 U 的倍数表达，保证任意缩放下比例一致。
- `GAP = 2`：键帽之间的固定间距（px），在像素换算时使用固定值而非百分比。
- `RADIUS = 6`：键帽圆角半径。

`roundRect(ctx, x, y, w, h, r)` 通过 `arcTo` 连续绘制四段圆弧，并做 `Math.min(r, w/2, h/2)` 保护，避免过大的半径导致路径自交。注意调用方在描边时会传入 `w - 1` 与 `RADIUS - 0.5`，以保证在高分辨率 Canvas 上边框不模糊且内外轮廓对齐。

**章节来源**
- [script.js:260-275](file://script.js#L260-L275)

### 缩放模型：applyScale
`applyScale(value, max, mode)` 把原始次数转化为 0~1 的热度：

| 模式 | 公式 | 适用场景 |
| --- | --- | --- |
| `linear` | `value / max` | 数据跨度小；命令使用频率差异不大时表现自然 |
| `sqrt` | `Math.sqrt(value / max)` | 默认值；命令使用跨四个数量级，平方根能让低频键也有可见色阶 |
| `log` | `Math.log1p(value) / Math.log1p(max)` | 极端长尾数据，用对数压缩极大值 |

当 `max` 为 0 时直接返回 0，避免除零异常。这三种模式共同解决「线性尺度会让绝大多数键全白」的问题。

**章节来源**
- [script.js:280-295](file://script.js#L280-L295)

### 颜色插值：heatRGB
`heatRGB(t)` 先在 [0,1] 上做钳制，再从「中性白 → 红」三个通道分别线性插值：

- 红色分量 ≈ 236 → 0
- 绿色分量 ≈ 236 → 0
- 蓝色分量 ≈ 239 → 0

返回值是 `[r,g,b]` 三元组。这样得到的颜色是一条暖调的强调色带，而不是引入不存在分层的彩虹色阶。边界钳制保证了即使未来 t 被外部误传也能安全渲染。

**章节来源**
- [script.js:276-280](file://script.js#L276-L280)

### 文本自适应：fitFont
`fitFont(ctx, text, maxWidth, size)` 采用从 `size` 开始逐步减 1 直到测量宽度不超过 `maxWidth` 的回退策略，下限为 6px。它只关心最终返回的字号，调用方负责设置 ctx 字体属性。这种简单而鲁棒的二分式回退避免了复杂的布局算法，也适合键帽这种需要稳定居中的场景。

**章节来源**
- [script.js:300-310](file://script.js#L300-L310)

### 双图例键标签：drawKeyLabel
`drawKeyLabel` 的核心分支取决于 `key.name.length > 1`：

- 若为双图例键（如 `:` 在上、`;` 在下），则：
  - 上标签取 `unit * 0.29` 大小，左对齐、顶部基线；
  - 下标签取 `unit * 0.40` 大小，底部基线；
  - 左侧留出 `pad = max(2, unit*0.09)`，保持视觉均衡。
- 否则为单标签：
  - 先从 `KEY_LABEL` 查找，若是单字母小写则大写打印；
  - 水平垂直居中（`textAlign="center"`、`textBaseline="middle"`，y 略下移 1px 获得视觉居中补偿）；
  - 字号取 `unit * 0.30`。
- 末尾一律复位 `textAlign` 与 `textBaseline`，避免污染后续绘制。

该函数的存在，使得 `:`/`;`、`<`/`,` 这类键能够像真实 Mac 键盘一样上下叠排。

**章节来源**
- [script.js:330-375](file://script.js#L330-L375)

### 命名键解析：keycapFor 与 NAMED_KEYCAP
- `NAMED_KEYCAP` 把常见命名键转成布局名：`return/ret/newline/linefeed → RET`、`space → SPC`、`tab/backtab → TAB`、`delete/deletechar → backspace`、`escape/esc → ESC`；`prior/next/home/end` 因无等价键而返回 null。
- `keycapFor(base)` 先剥离尖括号，再查命名表；接着用正则 `/^f([1-9]|1[0-2])$/` 匹配 F1–F12；其余原样返回。

配合 `parseChord` 与 `MODIFIER_KEYCAP`，`C-<left>`、`s-q` 这类字符串都能正确拆解出 modifier 列表与基键。`mapsToKey(name)` 则确保不在 LAYOUT 里的名字不会进入热图 bag。

**章节来源**
- [script.js:40-120](file://script.js#L40-L120)
- [script.js:120-200](file://script.js#L120-L200)

### 设备像素比适配流程
`draw` 开头执行以下顺序，这是 Retina 清晰度的关键：

1. 读取 `window.devicePixelRatio`（缺省 1）。
2. 根据 LAYOUT 外扩计算 `maxX`、`maxY`，加上图例宽度得出 CSS 尺寸 `cssW`、`cssH`。
3. 把 `canvas.width/height` 设置为 `cssW×dpr` / `cssH×dpr`。
4. 同步 `canvas.style.width/height` 为 `cssW/cssH` px，保证布局盒尺寸不变。
5. 调用 `ctx.setTransform(dpr,0,0,dpr,0,0)`，告诉绘图上下文「你的 1 个逻辑单位 = dpr 个物理像素」。
6. 以逻辑尺寸 `clearRect(0,0,cssW,cssH)` 清屏。

为什么 1px 线条在 Retina 上不模糊？因为此时 Canvas 内部缓冲区已经是物理分辨率（例如 2×），而绘图上下文又被放大到物理坐标系。任何 1 的逻辑像素线段，实际落在 2 个物理像素上；同样，`roundRect(..., RADIUS)` 中的 RADIUS 逻辑值也被乘以 dpr，所以圆角与描边的曲率在高分屏上依然精确而不产生亚像素模糊。命中检测侧 `canvasCapAt` 则以 `canvas.width/dpr/rect.width` 的比例因子把鼠标坐标反向映射回逻辑坐标，与 `setTransform` 严格对称。

```mermaid
flowchart LR
    A["devicePixelRatio = dpr"] --> B["canvas.width/height = cssW×dpr / cssH×dpr"]
    B --> C["canvas.style.width/height = cssW / cssH"]
    C --> D["ctx.setTransform(dpr,0,0,dpr,0,0)"]
    D --> E["clearRect 以逻辑尺寸"]
    E --> F["之后绘制: 1 逻辑单位 = dpr 物理像素"]
```

**图表来源**
- [script.js:340-370](file://script.js#L340-L370)
- [script.js:880-920](file://script.js#L880-L920)

### 绘制主管线：draw 的状态四象限
`draw` 在循环体中对每个键计算四种状态标志：

| 标志 | 条件 | 影响 |
| --- | --- | --- |
| muted | 处于聚焦模式但非目标键，且不与目标相关 | 填充 surface，取消阴影，改用灰边与灰字 |
| hot | `t > 0.02` | 决定是否用热力色覆盖 surface |
| isFocus | 键的 name 包含 `focus` | 描边改为深红 `#cb0000`，线宽 2 |
| relatedHere | 任一 name 在 `related` 中为真 | 保留热力与形状，不被 muted |

填充颜色决策顺序为：muted → surface；否则 hot → `rgb(...)`；否则 surface。描边顺序为：isFocus 深红；muted → 半透明灰边；hot → 较深边缘；否则轻边。阴影仅在非 muted 时启用，亮度根据 `prefers-color-scheme: dark` 切换。标签色同理：muted → mutedInk；hot 且 `t > 0.55` → 白色，否则 ink。

循环结束后把 `{x,y,w,h,names,value,share}` 压入全局 `keyBoxes`，供 hover 与 click 命中检测复用。

```mermaid
flowchart TD
    F(["键循环"]) --> V["value = Σ bag[name]"]
    V --> T["t = applyScale(value,max,mode)"]
    T --> H{"hot = t > 0.02 ?"}
    H -->|否| MF["mutedSurface + 灰边"]
    H -->|是| COL["rgb(...) 热力色"]
    COL --> STK{"isFocus ?"}
    MF --> STK
    STK -->|是| RED["#cb0000 描边, w=2"]
    STK -->|否| EDGE{"relatedHere or hot ?"}
    EDGE -->|是| SHADOW["加阴影"]
    EDGE -->|否| FLAT["平坦边缘"]
    RED --> LABEL["drawKeyLabel"]
    SHADOW --> LABEL
    FLAT --> LABEL
    LABEL --> BOX["记录 keyBoxes"]
    BOX --> END2([下一键])
```

**图表来源**
- [script.js:340-470](file://script.js#L340-L470)

**章节来源**
- [script.js:340-470](file://script.js#L340-L470)

### 图例条绘制逻辑
当 `max === 0` 时，`draw` 直接返回 `{max:0,total:0}`，跳过图例绘制。否则：

- 竖条宽度 `barW = U * 0.55`，顶部 `barTop = U * 0.7`，总高 `barH = maxY * U - U * 1.4`。
- 循环 i 从 0 到 119，共 120 段；每段高度 `barH / 120`，颜色用 `heatRGB(1 - i/120)`，从而顶部为最冷（i=0）、底部为最热（i=119）。
- 随后用 `edge` 描边整个竖条外框。
- 文本标签：顶部为 `max.toLocaleString()`，底部为 `0`，并在 `0` 上方 10px 处画出总次数 `total.toLocaleString()`，再在其下方约两倍字号处标注 `"presses"`。

图例的颜色反转（1 - i/120）使它与键盘热力直观对应：越往下越热。

**章节来源**
- [script.js:420-470](file://script.js#L420-L470)

### 命中检测与悬浮/点击交互
- `keycapFor` 把 `<return>` 之类的输入转换成布局中存在的键名，使「点击 `<down>`」能正确选中方向键。
- `buildKeyGraph(section)` 遍历当前模式的每一行，抽取它的快捷键链（优先取 `data-keys` 记录的按键，否则回退 `textContent`），并为同一链内任意两键建立双向关联，从而得到「修饰键 ↔ 被修饰键」「多键序列中相邻键」的关系图。
- `applyFocusToTable` 根据是否匹配 `focusNames` 隐藏/显示行。
- `canvasCapAt(event)` 在 mousemove/click 事件中，先用 `getBoundingClientRect` 得到视口矩形，再用 `sx = canvas.width / dpr / rect.width` 换算，逐一对比 `keyBoxes` 的 `x/y/w/h` 得到命中标签。
- 悬浮时在 `.key-tip` 里显示键名、按下次数及占比；点击后更新 `focusKey` / `focusNames` / `focusRelated` 并重绘，Escape 或再次点击同一键可清除。

**章节来源**
- [script.js:100-200](file://script.js#L100-L200)
- [script.js:860-1145](file://script.js#L860-L1145)

## 依赖关系分析

```mermaid
graph LR
    L["LAYOUT"] --> D["draw"]
    K["KEY_LABEL"] --> LBL["drawKeyLabel"]
    N["NAMED_KEYCAP"] --> KC["keycapFor"]
    KC --> L
    P["parseChord / firstBinding"] --> SK["shortcutKeys"]
    SK --> BG["bagFrom / bagFor"]
    BG --> D
    HS["history / periodKeyStore"] --> BG
    CT["count / catalog"] --> BG
    D --> HB["keyBoxes"]
    HC["canvasCapAt / mousemove / click"] --> HB
```

**图表来源**
- [script.js:25-180](file://script.js#L25-L180)
- [script.js:201-340](file://script.js#L201-L340)
- [script.js:360-520](file://script.js#L360-L520)
- [script.js:880-1145](file://script.js#L880-L1145)

**章节来源**
- [script.js:201-520](file://script.js#L201-L520)

## 性能考量
- `LAYOUT` 声明为模块级常量，避免每次绘制重复创建，减少 GC 压力。
- `keyBoxes` 一次性重建并在 hover 阶段线性扫描；键帽数量固定（约 60 个），复杂度 O(n)，代价很低。
- `applyScale` 是常数时间算术运算；`heatRGB` 亦为常数时间，没有内存分配。
- `fitFont` 采用线性递减试探，最多约 30 次迭代（从 34px 降到 6px），每次一次 `measureText`；由于 `drawKeyLabel` 只在绘制路径上被调用，实际开销可以接受。若要进一步优化，可采用缓存已测 `(font,text)` 的结果，或改为对数搜索。
- `bagFrom` 在 recorded keys 场景会先做一次总量求和再做比例缩放，以避免直接按全部历史累计造成重复放大。
- `unionOf` 对 all 模式做了结果缓存（带 stamp 比较），避免重复聚合。
- `periodKeyCache` 按 periodIndex 缓存 per-period 的键统计。

[本节为通用性能建议，不直接分析具体文件]

## 故障排查指南

### 热图空白（bag 全为 0）
现象：Canvas 完全不渲染键，只显示「no keyboard shortcuts」提示。
原因：`bag` 为空或全 0 时，`draw` 开头计算出的 `max = 0`，循环仍可执行但因 `hot = false` 所有键都是 surface 色，随后在图例前遇到 `if (!max) return {max:0,total:0}` 提前返回，因此没有图例。
排查要点：
- 检查 `bagFor(modeId, period)` 是否正确装配了 counts 与 catalog；
- 确认 `periodKeyPairs` 与 `data-keys` JSON 可用；
- 确认 `counts` 与 `catalog` 已由 `readTables` 载入。

**章节来源**
- [script.js:360-470](file://script.js#L360-L470)
- [script.js:470-520](file://script.js#L470-L520)

### 颜色异常（整图偏灰 / 全白 / 色彩断层）
可能原因与修复：
- `heatRGB` 已经做 `Math.max(0, Math.min(1, t))` 钳制；如果仍然全白，说明所有 t 都被钳制到了 0 附近——即 `applyScale` 返回值极小。
- 检查 `scaleMode`：只有 `log` 与 `sqrt` 有分支，其他取值（含空值、未选）均走 `value / max` 线性分支。如果传入非预期字符串，就会退回线性，导致低频键看不见。请确认下拉菜单的值就是 `linear`、`sqrt` 或 `log`。
- 检查 `max` 是否为 0（见上一条），此时 `applyScale` 恒返回 0。
- 若出现断点/色差，检查 `heatRGB` 的三个分量插值是否被修改过；正常情况下为连续渐变色，不应出现彩虹条带。

**章节来源**
- [script.js:280-295](file://script.js#L280-L295)
- [script.js:340-470](file://script.js#L340-L470)

### 移动端缩放错位（模糊、点击偏移、线条粗细变化）
症状：Canvas 内容在手机上显得模糊，或者点击/悬浮时高亮区域与实际按键不一致。
原因：`draw` 内部使用 `window.devicePixelRatio || 1` 并同时设置了 `canvas.width/height`、`canvas.style.width/height` 与 `ctx.setTransform(dpr,0,0,dpr,0,0)`。如果 `dpr` 未读取（例如遗漏这行），就会出现“CSS 尺寸不变，但 Canvas 内部仍是默认 300×150”，导致：
- 绘图超出可视区域或留黑边；
- 1px 线条在低倍模式下占据半个物理像素而发虚；
- hit-test 的 `canvasCapAt` 使用相同的 dpr 反算，若 `draw` 侧用了 1 而测试侧用 dpr，二者就会不一致，出现点击错位。

修复：
- 确保 `draw` 始终读取最新的 `dpr`（窗口缩放、DPR 改变时重新 `render()`）；
- 保持 `canvas.width = cssW * dpr`、`canvas.height = cssH * dpr` 与 `style.width/height = cssW/cssH` 三者成对出现；
- 保持 `setTransform(dpr,0,0,dpr,0,0)` 紧随其后；
- 命中检测 `canvasCapAt` 与 hover 中的 `sx`/`sy` 必须与 `draw` 的 `dpr` 一致。

**章节来源**
- [script.js:340-370](file://script.js#L340-L370)
- [script.js:880-920](file://script.js#L880-L920)

### 标签错位 / 双图例键重叠
- 检查 `drawKeyLabel` 中 `key.name.length > 1` 分支的 `pad` 与 `room` 计算，确保 `fitFont` 测量的文字确实小于 `room`。
- 若双图例键的两个字符重叠，说明 `fitFont` 返回的字号过大；可以适当降低 0.29/0.40 的系数。
- 单标签若未居中，检查 `ctx.textBaseline = "middle"` 后的 y 增量（`+ 1`）是否与字体度量匹配。

**章节来源**
- [script.js:330-375](file://script.js#L330-L375)

### 命名键（<return> / <left> 等）无法高亮
- 确认输入字符串经过 `keycapFor` 去除尖括号并查 `NAMED_KEYCAP`。
- 若 `NAMED_KEYCAP` 中没有对应项会返回 null，`shortcutKeys` 将跳过该部分，导致不进入 bag。
- 对 `C-<left>` 这类组合，`parseChord` 只识别前缀 `[CMSsHA]-`，因此必须保证字符串格式与约定一致。

**章节来源**
- [script.js:100-200](file://script.js#L100-L200)

## 结论
本系统以一份静态的「单位矩阵」布局常量驱动整块 Apple 键盘的像素排布，配合逻辑名到打印字符的映射表、稳健的字体自适应以及三类缩放模型，完成了从原始计数到可视化热图的完整闭环。`draw` 中的四态（muted/hot/isFocus/relatedHere）在保证可读性的同时保留键盘的拓扑形状，图例条以 120 段渐变为用户提供直观的密度读数。设备像素比的三段式处理（设置宽高、同步 CSS、setTransform）确保了 Retina 设备上 1px 线条与圆角的清晰度。遇到问题时，优先检查 `bag` 是否为空、`scaleMode` 取值是否合法、以及 DPR 三件套是否同步。

[本节为总结性内容，不直接分析具体文件]