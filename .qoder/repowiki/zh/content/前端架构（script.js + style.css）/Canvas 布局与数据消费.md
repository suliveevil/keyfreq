# Canvas 布局与数据消费

<cite>
**本文引用的文件 **
- [script.js](file://script.js)
- [keyfreq.el](file://keyfreq.el)
- [README.md](file://README.md)
</cite>

## 目录

1. [引言](#引言)
2. [项目结构](#项目结构)
3. [核心数据模型](#核心数据模型)
4. [架构概览](#架构概览)
5. [详细组件分析](#详细组件分析)
6. [依赖关系分析](#依赖关系分析)
7. [性能要点](#性能要点)
8. [故障排查指南](#故障排查指南)
9. [二次开发与修改清单](#二次开发与修改清单)
10. [结论](#结论)

## 引言

`script.js` 是 Keyfreq HTML 报告的核心前端程序。Emacs 侧只负责统计命令调用次数、记录真实按键，并把一份自包含 HTML 写入磁盘；浏览器中的这个脚本负责把 `data-mode` 分区里的表格行解析为键帽热图，并把“命令 → 点击次数”的数据重新分配到物理键盘位置上。

理解这份脚本的关键，是把“键位布局常量”和“Emacs 注入的 DOM 数据”区分开：前者描述键盘长什么样，后者描述这次用了哪些命令。二者的桥梁是 `bagFrom()` 返回的扁平键名对象；真正渲染时只有 `name` 字段能与 `LAYOUT` 匹配。

## 项目结构

整个前端逻辑集中在单一立即执行函数中，通过全局变量组织状态，没有使用模块加载器或构建工具：

```mermaid
graph TB
    subgraph "初始化入口"
        Boot["boot()<br/>DOMContentLoaded"]
        ReadTables["readTables()<br/>扫描 section[data-mode]"]
        LoadHistory["loadHistory()<br/>读取 #keyfreq-data"]
    end

    subgraph "配置常量"
        KeyLabel["KEY_LABEL<br/>显示符号映射"]
        Layout["LAYOUT<br/>键位相对坐标"]
        UnitScale["U / GAP / RADIUS<br/>单位尺寸参数"]
    end

    subgraph "数据消费链路"
        ParseKeyAttr["parseKeyAttr()<br/>JSON 或管道文本"]
        BagFrom["bagFrom()<br/>command 聚合到键帽"]
        ShortCutKeys["shortcutKeys()<br/>解析 C-x C-s 类序列"]
        MapsToKey["mapsToKey()<br/>LAYOUT 命中测试"]
        FirstBinding["firstBinding()<br/>第一个真实绑定"]
    end

    subgraph "周期缓存"
        BagFor["bagFor()<br/>now 与历史分派"]
        BuildPeriodKeys["buildPeriodKeys()"]
        PeriodKeyStore["periodKeyStore()"]
        PeriodKeyPairs["periodKeyPairs()"]
    end

    subgraph "渲染管线"
        Draw["draw(canvas, bag, scaleMode, focus, related)"]
        ApplyScale["applyScale()<br/>linear/sqrt/log"]
        HeatRgb["heatRGB()<br/>白底到红"]
        FitFont["fitFont()<br/>字号自适应"]
    end

    Boot --> ReadTables
    Boot --> LoadHistory
    ReadTables --> BagFor
    LoadHistory --> BagFor
    BagFor --> BagFrom
    BagFrom --> ShortCutKeys
    BagFrom --> FirstBinding
    ShortCutKeys --> MapsToKey
    MapsToKey --> Layout
    BagFor --> BuildPeriodKeys
    BuildPeriodKeys --> PeriodKeyStore
    Draw --> ApplyScale
    Draw --> HeatRgb
    Draw --> FitFont
    Draw --> UnitScale
    Draw --> Layout
    UnitScale --> KeyLabel
```

**图表来源 **
- [script.js:600-650](file://script.js#L600-L650)
- [script.js:650-710](file://script.js#L650-L710)
- [script.js:710-780](file://script.js#L710-L780)
- [script.js:780-830](file://script.js#L780-L830)
- [script.js:280-370](file://script.js#L280-L370)

**本节来源**
- [script.js:1-30](file://script.js#L1-L30)
- [script.js:950-1050](file://script.js#L950-L1050)

## 核心数据模型

### LAYOUT：键位布局常量

`LAYOUT` 是一个数组，每个元素代表一个物理键帽。字段语义如下：

| 字段 | 类型 | 含义 | 注意事项 |
| --- | --- | --- | --- |
| `name` | 字符串数组 | 这个键帽上打印的所有名称。两个字符共用一物理键时长度大于 1 | 热图计算会把数组内所有名称对应的计数相加 |
| `x` | 数字 | 左上角的横向 unit 坐标 | 由 0 起按列偏移，F 行开始存在 0.25 错位 |
| `y` | 数字 | 纵向 unit 坐标 | 顶层按键 y 较小，方向键区域 y 接近底部 |
| `width` | 数字 | 以 key-unit 为单位的宽度 | Backspace、Tab、Shift、Cmd、空格等超宽键大于 1 |
| `height` | 数字 | 以 key-unit 为单位的高度 | 方向键高度为 0.5，其余标准键为 1 |

单位换算常量为 `U = 34`，表示 1 unit 在 CSS 像素下等于 34 px；`GAP = 2` 是键帽之间保留的空隙；`RADIUS = 6` 决定圆角半径。渲染时 x 要额外加上 `GAP/2`，宽高要减去 `GAP`，从而让相邻键帽保持统一间隙而不是互相覆盖。

之所以用相对 unit 而不是绝对像素：

1. 同一份 HTML 可以在窗口缩放、设备缩放、不同 DPI 下正确重绘，只需改变 `U` 或 DPR 系数。
2. 新增一行或多行键位不会破坏已有键的排列，只要后续 `x` 连续递增即可。
3. 绘图代码始终对 `LAYOUT` 求 `maxX`、`maxY`，画布尺寸因此自动贴合当前布局，不需要手工维护画布宽高表。

新增键位时必须同步确认的位置包括：

- `LAYOUT` 中插入行的 `y` 是否与目标行一致；
- `x` 是否接在当前行最后一个键之后，不产生重叠或留空列；
- 若该键是上下两字符键，`name` 应写成两个元素的数组；
- 若键不是标准方形，`width` 或 `height` 必须调整；
- `MAPS_TO_KEY()` 只检查 `name` 数组内容，因此只要 `name` 中包含解析出的按键名，就会自动进入热图，不需要在其他位置注册。

**本节来源**
- [script.js:38-130](file://script.js#L38-L130)
- [script.js:248-255](file://script.js#L248-L255)
- [script.js:310-320](file://script.js#L310-L320)

### KEY_LABEL：标注符号映射

键盘上许多物理键的标签与 Emacs 内部的按键名不一致，例如：

| Emacs 键名 | 绘制文本 | 原因 |
| --- | --- | --- |
| `ESC` | `esc` | 终端风格文本 |
| `TAB` | `\u21e5` | 右箭头形 Tab 符号 |
| `CAPSLOCK` | `\u21ea` | Caps Lock 图标 |
| `backspace` | `\u232b` | 退格删除图形 |
| `RET` | `\u21a9` | 回车向下箭头 |
| `S`、`RSHIFT` | `\u21e7` | Shift 上箭头 |
| `SPC` | `space` | 空间栏通常无文字 |
| `C`、`M`、`CMD`、`R_CMD`、`R_OPT` | Apple 专用符号 | Control、Option、Command 的 Mac 键帽形状 |
| `left`、`up`、`down`、`right` | `\u2190` 等 | 方向箭头的四元组 |

这些映射只在 `drawKeyLabel()` 中进行显示，不影响命名字符串比较。`mapsToKey()` 仍依据 `LAYOUT.name`，所以增加显示符号不会改变数据归属。

新增特殊按键时的接入方式是两步：

1. 在 `LAYOUT` 中登记 `name`，这是数据落盘与查找使用的标识。
2. 在 `KEY_LABEL` 中添加相同 key 的视觉形式。如果该键是双字符键且需要大小符号叠加，优先通过 `name` 数组的两个元素由 `drawKeyLabel()` 的上小下大分支自动处理。

**本节来源**
- [script.js:16-36](file://script.js#L16-L36)
- [script.js:320-360](file://script.js#L320-L360)

## 架构概览

下图展示一次页面加载后，DOM 数据如何逐步变成键帽上的颜色。

```mermaid
sequenceDiagram
    participant Doc as "HTML 文档"
    participant Boot as "boot()"
    participant Read as "readTable()/readTables()"
    participant Hist as "loadHistory()"
    participant Route as "bagFor()"
    participant Resolve as "bagFrom()"
    participant Map as "mapsToKey()"
    participant Draw as "draw()"

    Doc->>Boot: "DOMContentLoaded"
    Boot->>Read: "扫描 section[data-mode]"
    Read-->>Boot: "counts 与 catalog"
    Boot->>Hist: "读取 #keyfreq-data JSON"
    Hist-->>Boot: "periods / names / rows / keyRows"
    Boot->>Route: "根据当前 mode 与 period"
    Route->>Resolve: "传入 command 列表"
    Resolve->>Map: "过滤无法落在键帽上的名称"
    Map-->>Resolve: "命中的键名"
    Resolve-->>Route: "键名到点击次数的 bag"
    Route-->>Draw: "bag、scaleMode、focus、related"
    Draw-->>Doc: "canvas 像素、图例、{max,total}"
```

**图表来源 **
- [script.js:600-650](file://script.js#L600-L650)
- [script.js:710-800](file://script.js#L710-L800)
- [script.js:950-1050](file://script.js#L950-L1050)

## 详细组件分析

### `LAYOUT` 数据结构与几何约定

`LAYOUT` 从 ESC 行开始，逐行给出主键盘区、修饰键区和右下角方向键区。注意 F 行之后存在固定偏移，例如 `TAB` 的 `x` 为 0 而 `q` 的 `x` 为 1.5；`CAPSLOCK` 的 `x` 为 0，`a` 的 `x` 为 1.75；空格键从 `x: 4.25` 开始并占据 5 个单位。方向键则单独挤在右下角：`left` 的 `y` 比其他三个高半个 unit，避免遮挡。

```mermaid
flowchart TD
    Start["解析 LAYOUT 第一行"] --> FindMaxX["累计 x + width 得到 maxX"]
    FindMaxX --> FindMaxY["累计 y + height 得到 maxY"]
    FindMaxY --> LegendX["legendX = (maxX + 0.8) × U"]
    LegendX --> CssW["cssW = legendX + U × 3.4"]
    CssW --> CssH["cssH = (maxY + 0.6) × U"]
    CssH --> PerKey["每键 x = k.x × U + GAP/2"]
    PerKey --> ScaleSize["w = k.width × U − GAP<br/>h = k.height × U − GAP"]
    ScaleSize --> Radius["圆角 RADIUS"]
    Radius --> Label["label 占用 pad 与单位比例"]
```

**图表来源 **
- [script.js:38-130](file://script.js#L38-L130)
- [script.js:310-370](file://script.js#L310-L370)

### `KEY_LABEL` 与标签渲染策略

`drawKeyLabel()` 的处理优先级为：

1. `name.length > 1` 时视为双字符键帽，上方画较小字体基符号，下方画较大符号，左右对齐使用 `left`，顶部与底部各留出 `pad`。
2. 否则取 `KEY_LABEL[name[0]]`；若未定义，英文小写字母转大写，其他原样输出。
3. 非双字符路径始终居中对齐。

字号通过 `fitFont()` 回退法确定，保证 label 不超过键帽可用宽度。由于 `FAMILY` 常量复用，整页多个画布共享同一套系统字体族选择。

**本节来源**
- [script.js:16-36](file://script.js#L16-L36)
- [script.js:320-360](file://script.js#L320-L360)

### Emacs 注入数据的消费链路

Emacs 为每种主模式输出一块 `<section data-mode="...">`。脚本启动时执行 `readTables()`，遍历所有这类分区，并对每个分区的 `tbody tr` 逐一读取：

- 第四列单元格的 `textContent` 保存快捷键说明文本。
- 第四列单元格的 `data-count` 属性保存命令总调用次数。
- 第四列单元的 `data-keys` 可能携带新版 JSON 键频对。

`readTable(section)` 本身只用于获取单个分区中标记过 `data-count` 的单元格集合，返回 `{ count, text }` 数组。它的设计初衷是让旧版单表结构也能被直接解析，新版走的是 `readTables()` 批量构建 `counts[id]` 与 `catalog[id]`。

`parseKeyAttr(cell.getAttribute('data-keys'))` 承担了向后兼容的职责：

| 输入形式 | 处理结果 |
| --- | --- |
| `[["C-n",60,"org-mode"],["<down>",40,"org-mode"]]` | JSON 成功解析且外层是数组时接受 |
| 元素不是长度为 2 的结构、值为 NaN、零或负数 | 被过滤掉 |
| `"C-n:60|<down>:40"` | JSON 解析失败后走管道回退分支 |
| 缺失或内容为空 | 返回 `null` |

管道回退分支按最后一个 `:` 拆分出 command 与 count，不再关心 mode 列，因为它属于已经解析过的表格行。

```mermaid
flowchart TD
    Attr["cell.getAttribute('data-keys')"] --> Empty{"是否为空?"}
    Empty -->|是| NullOut["返回 null"]
    Empty -->|否| TryJson["try JSON.parse"]
    TryJson --> JsonValid{"是否为有效键频对数组?"}
    JsonValid -->|是| Validate["逐项校验 pair 长度、字符串与正整数"]
    ValidCount{"是否存在合法项?"}
    Validate --> ValidCount
    ValidCount -->|是| ArrayOut["返回合法二维数组"]
    ValidCount -->|否| PipeBranch["按 '|' 分割"]
    JsonValid -->|否| PipeBranch
    PipeBranch --> LastColon["找到 lastIndexOf(':')"]
    LastColon --> CountOk{"count 是否为正数?"}
    CountOk -->|是| Collect["收集 [command,count]"]
    CountOk -->|否| Skip["跳过该项"]
    Collect --> NonEmpty{"是否有有效项?"}
    Skip --> NonEmpty
    NonEmpty -->|是| PairOut["返回配对数组"]
    NonEmpty -->|否| NullOut
```

**图表来源 **
- [script.js:650-695](file://script.js#L650-L695)
- [script.js:695-705](file://script.js#L695-L705)

`bagFrom(pairs, resolve)` 是把命令表还原为键帽分布的主转换层：

1. 将 `(command, n, modeId)` 三元组传给 `resolve(command, modeId)`。
2. 拿到 `info` 后优先判断 `info.keys` 是否存在。
3. 当 `info.keys` 存在时，先把这一条短按键记录的总数量求出来，再用当前命令计数 `n` 除以总数量得到 `scale`；随后把每条记录的 `count * scale` 累加到对应键帽。这说明历史周期的短按键值代表全周期，渲染期视图用其占比折算到本次计数规模。
4. 如果没有 `info.keys`，则退回到 `firstBinding(info.text)`，从快捷键文本里挑出第一条非伪绑定的真实按键序列，再拆成键名。这条路径适合尚未启用 `keyfreq-record-keys` 的历史统计，也作为兼容性回退。

`firstBinding()` 会忽略带 `<menu-bar>`、`tool-bar`、`tab-bar`、`mode-line`、`scroll-bar` 等的鼠标绑定，因为它们不属于实际击键。

```mermaid
flowchart TD
    Entry["bagFrom(pairs, resolve)"] --> Loop["遍历 command→count→modeId"]
    Loop --> ResolveCall["resolve(command, modeId)"]
    ResolveCall --> InfoExists{"解析信息存在?"}
    InfoExists -->|否| NextPair["继续下一组"]
    InfoExists -->|是| HasKeys{"info.keys 存在?"}
    HasKeys -->|是| SumShort["计算 info.keys 总 count 得到 scale"]
    SumShort --> Distribute["对每个 record 分配 scaled count"]
    Distribute --> MapFilter["shortcutKeys + mapsToKey"]
    MapFilter --> AccBag["累加到 bag"]
    HasKeys -->|否| FirstBind["firstBinding(info.text)"]
    FirstBind --> BindExist{"是否得到真实绑定?"}
    BindExist -->|否| NextPair
    BindExist -->|是| SplitChord["shortcutKeys(binding)"]
    SplitChord --> Deduplicate["去重 + 命中 LAYOUT"]
    Deduplicate --> AccBag
    AccBag --> NextPair
    NextPair --> Done["返回 bag"]
```

**图表来源 **
- [script.js:695-740](file://script.js#L695-L740)

`shortcutKeys()` 负责把 `C-x C-s`、`s-q` 这类 Emacs  chord 转成键名数组。它会先切出修饰符前缀 `C-`、`M-`、`S-`、`s-`、`A-`、`H-`，再通过 `MODIFIER_KEYCAP` 映射到物理修饰键名；`s-` 被转为 `CMD`，因此 macOS 的 Super 按键能落到 Command 键位而非字母 s。

随后对剩余 base 做两类归一：

1. `<return>`、`<space>`、`<down>` 等命名键由 `NAMED_KEYCAP` 转换为 `RET`、`SPC`、`down` 等标准名。
2. `f1` 到 `f12` 匹配为 `F1` 到 `F12`。
3. 普通小写字母会被改写为大写；但如果 base 本身就是某个修饰键名，也会被当作独立按键加入，因为修饰键与其所修饰的基键是两条独立的热点。

`mapsToKey(name)` 使用线性搜索遍历整个 `LAYOUT`，直到 `LAYOUT[i].name.indexOf(name) >= 0` 命中为止。这是最关键的代价点之一：每次热图更新都会为每条绑定反复调用。不过由于 `LAYOUT` 仅约 60 项，单次查找成本很小，整体瓶颈更多出现在大量历史行重建与 DOM 排序上。

**本节来源**
- [script.js:201-240](file://script.js#L201-L240)
- [script.js:240-300](file://script.js#L240-L300)
- [script.js:650-740](file://script.js#L650-L740)

### 周期数据加载

周期相关字段位于 `#keyfreq-data` 节点里嵌入的 JSON 文本中：

| 字段 | 作用 |
| --- | --- |
| `periods` | 周期枚举数组 |
| `periodIndex` | 脚本运行时由 `periods` 重建的 period→索引映射 |
| `names` | row 数值列的 mode/command/key 名称解码表 |
| `rows` | 每行为 `[period, modeRowId, commandRowId, count]` |
| `keyNames` | 短按键名称编码表 |
| `keyRows` | 每行为 `[period, modeRowId, commandRowId, keyRowId, count]` |

`loadHistory()` 只做基础解析与异常保护：如果节点不存在或 JSON 无效则返回 `null`，此时 `bagFor()` 在历史分支中直接返回空对象，热图只显示当前内存表。

`bagFor(modeId, period)` 承担 now 与历史两个分支的分派：

- `period === "now"` 时直接从 `counts[modeId]` 与 `catalog[modeId]` 构造三元组，调用方提供的 `resolve` 只需按 command 查 `catalog` 即可。
- 历史分支先按 `history.periodIndex[period]` 选出 periodId；再遍历 `history.rows`，筛选出该 period 的行并按 `modeName` 匹配。
- `resolve(command, m)` 先在 `catalog[m]` 找当前模式，再在 `catalog.all` 回退；若都没有，则以空 `text` 返回，让 `bagFrom()` 决定是否还能靠 `keys` 分支重建。
- 周期短按键通过 `periodKeyStore(period)` 获取。第一次访问指定 period 时执行 `buildPeriodKeys()`，并缓存在 `periodKeyCache[p]` 中，后续同周期切换不会重复扫描全部 `keyRows`。
- 多模式汇总时使用 `periodKeyPairs()` 跨 mode 累加相同 command 的 key 分布。

```mermaid
flowchart TD
    Call["bagFor(modeId, period)"] --> NowCheck{"period 是否为 now?"}
    NowCheck -->|是| NowBags["counts + catalog 构三元组"]
    NowCheck -->|否| HasHistory{"history 是否存在?"}
    HasHistory -->|否| Empty["返回空对象"]
    HasHistory -->|是| FindP["按 periodIndex 取得周期序号"]
    FindP --> PFound{"周期序号存在?"}
    PFound -->|否| Empty
    PFound -->|是| ScanRows["扫描 history.rows"]
    ScanRows --> FilterPeriod["按 periodId 过滤"]
    FilterPeriod --> FilterMode{"modeId 是否为 all?"}
    FilterMode -->|否| ModeMatch["modeName 必须相等"]
    FilterMode -->|是| AnyMode["保留任意模式"]
    ModeMatch --> ResolveCall["resolve(command, m)"]
    AnyMode --> ResolveCall
    ResolveCall --> StoreLookup["periodKeyStore(period)"]
    StoreLookup --> CacheHit{"periodKeyCache 命中?"}
    CacheHit -->|否| BuildCache["buildPeriodKeys()"]
    CacheHit -->|是| ReturnStore["返回缓存 store"]
    ReturnStore --> PairMerge["periodKeyPairs 合并 or 取 null"]
    PairMerge --> Done["bagFrom(...)"]
```

**图表来源 **
- [script.js:740-820](file://script.js#L740-L820)

**本节来源**
- [script.js:740-820](file://script.js#L740-L820)

### 热图渲染主流程 `draw(canvas, bag, scaleMode, focus, related)`

这个函数是整个渲染链路的目标接收方。它的参数语义为：

| 参数 | 含义 |
| --- | --- |
| `canvas` | 当前热力图的 `<canvas>` |
| `bag` | 从命令表还原出的键名 → 点击次数 |
| `scaleMode` | `sqrt`、`linear` 或 `log` |
| `focus` | 当前焦点键的第一个 name |
| `related` | `{key: true}` 形式的邻近键集 |

第一步是 DPR 适配。代码读取 `window.devicePixelRatio || 1`，把 `canvas.width` 与 `canvas.height` 设置为逻辑像素乘 DPR，再把 `canvas.style.width/height` 设为逻辑尺寸，最后调用 `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)`。这样内部坐标仍然使用逻辑像素，`U/GAP/RADIUS` 可以直接相乘，而不必在每个位置手动乘 DPR。

第二步是边界探测：对 `LAYOUT` 求最大 x 与 y，得到 `maxX`、`maxY`。第三步汇总 `bag` 的最大值 `max` 与 `total`，并据此计算右侧图例横坐标 `legendX`。

第四步确定 canvas 最终尺寸，清除上一帧，然后读取深色模式偏好并分别选择表面色、墨水色、弱化色与边框透明度。

第五步按 `LAYOUT` 顺序逐个渲染：

1. 用 `key.x × U + GAP/2` 与 `key.y × U + GAP/2` 计算左上角，宽高减去 `GAP`。
2. 把 `key.name` 所有名称的 bag 值相加，得到该物理键帽的热度。
3. 通过 `applyScale(value, max, mode)` 归一化。
4. 用 `heatRGB(t)` 生成颜色；`t <= 0.02` 视作冷键，显示背景而不是红色。
5. 若设置了 focus 但当前键既不是焦点键也不在 `related` 中，则进入 muted 路径：保留形状但去掉热力，使键盘形状仍然可见。
6. 非 muted 键先开启 `shadowColor`、`shadowBlur`、`shadowOffsetY`，再画圆角矩形。
7. 边框使用 `strokeStyle` 描边，焦点键用高亮色及线宽 2，其余键使用较淡的阴影黑或透明色。
8. label 颜色在 hot 且 t 超过 0.55 时改为白色，muted 路径使用弱化字色。
9. 把 `{x, y, w, h, names, value, share}` 压入 `keyBoxes`，供后续命中测试复用。

第 10 步绘制图例条：按 120 段反序采样 `heatRGB(1 - i / 120)`，填满左侧高、右侧低的渐变区间，再描外框并写出最大值、0 与总按键数。

返回值 `{ max, total }` 交给调用者做三件事：隐藏空状态提示、显示完整统计行，以及根据 `max` 决定 canvas 是否整体不可见。

```mermaid
flowchart TD
    Enter["draw(canvas, bag, scaleMode, focus, related)"] --> GetDpr["读取 window.devicePixelRatio"]
    GetDpr --> Extent["遍历 LAYOUT 求 maxX/maxY"]
    Extent --> Stats["统计 bag 的 max 与 total"]
    Stats --> Legend["计算 legendX"]
    Legend --> Size["设置 canvas.width/height 与 style.width/style.height"]
    Size --> Transform["ctx.setTransform(DPR,...)"]
    Transform --> Theme{" prefers-color-scheme : dark ?"}
    Theme --> Colors["确定 surface/ink/muted 及弱化色"]
    Colors --> ResetBoxes["清空 keyBoxes"]
    ResetBoxes --> ForEachKey["遍历 LAYOUT 逐个键帽"]
    ForEachKey --> Metrics["计算 x/y/w/h"]
    Metrics --> SumValue["累加 key.name 所有名称的 bag"]
    SumValue --> Scale["applyScale"]
    Scale --> Color["heatRGB(t)"]
    Color --> FocusCheck{"是否 muted?"}
    FocusCheck --> Shadow["可选阴影 + roundRect 填充"]
    Shadow --> Stroke["roundRect 描边"]
    Stroke --> Label["drawKeyLabel"]
    Label --> PushBox["写入 keyBoxes"]
    PushBox --> MoreKey{"还有键?"}
    MoreKey -->|是| ForEachKey
    MoreKey -->|否| LegendDraw["绘制 120 段渐变色条"]
    LegendDraw --> WriteLegend["写出 max、0 与 presses"]
    WriteLegend --> Return["返回 {max, total}"]
```

**图表来源 **
- [script.js:300-470](file://script.js#L300-L470)

**本节来源**
- [script.js:300-470](file://script.js#L300-L470)

### 交互与辅助管线

渲染完成后，脚本还在 canvas 上注册以下交互：

- `mousemove`：根据 `event.clientX/Y` 与画布矩形换算为逻辑坐标，在 `keyBoxes` 中线性查找命中。找到时显示浮窗，写出键名、按键数和占总按键的比例；找不到时关闭浮窗并把光标恢复默认。
- `click`：首次点击某键帽时记录 `focusKey` 与 `focusNames`；再次点击同一个键帽或按 Escape 时清空焦点。
- `mouseleave`：隐藏浮窗。
- `mode-select`、`scale-select`、`period-select` 的 `change` 都挂接 `render()`，刷新范围、刻度与周期三者任一变化都会触发完整重建。

`canvasCapAt()` 的计算方式值得注意：它用 `canvas.width / dpr / rect.width` 求出水平缩放因子，用 `canvas.height / dpr / rect.height` 求出垂直缩放因子，再从 `event.clientX/Y` 还原为 CSS 像素坐标后再与 `keyBoxes` 比较。因此画布被响应式缩小时命中测试依然准确。

**本节来源**
- [script.js:950-1100](file://script.js#L950-L1100)

## 依赖关系分析

`script.js` 对外部环境的耦合非常有限：

| 外部依赖 | 用途 | 风险点 |
| --- | --- | --- |
| `document.getElementById("heatmap")` | 找到渲染画布 | 不存在时 `boot()` 提前返回 |
| `document.getElementById("mode-select")` | 模式菜单 | 不存在时停止绑定 |
| `document.getElementById("keyfreq-data")` | 周期数据源 | 不存在时历史功能降级为空 |
| `window.devicePixelRatio` | DPR 适配 | IE 中返回 undefined，已用 `|| 1` 保护 |
| `window.matchMedia("(prefers-color-scheme: dark)")` | 明暗主题 | 不支持的环境保持浅色路径 |
| `requestAnimationFrame` 未出现 | — | 渲染由显式 `render()` 驱动，不依赖自动回调 |

内部循环依赖方面，`boot()` 先读表再加载历史，之后在 `render()` 中才调用 `bagFor()` 与 `draw()`，因此不存在构造期的交叉引用问题。唯一的状态共享点是 `keyBoxes`、`catalog`、`counts`、`history`、`focusKey`、`focusRelated` 等包级变量，它们由 `render()` 重新赋值。

```mermaid
graph LR
    Boot["boot()"] --> StateA["catalog / counts"]
    Boot --> StateB["history"]
    Boot --> StateC["focusKey / focusRelated"]
    Render["render()"] --> StateA
    Render --> StateB
    Render --> StateC
    Render --> Draw["draw()"]
    Draw --> StateC
    BagFor["bagFor()"] --> Catalog["catalog"]
    BagFor --> History["history"]
    BagFrom["bagFrom()"] --> Layout["LAYOUT"]
    MapsToKey["mapsToKey()"] --> Layout
    ShortCutKeys["shortcutKeys()"] --> Mods["MODIFIER_KEYCAP"]
    Draw --> KeyLabel["KEY_LABEL"]
```

**图表来源 **
- [script.js:950-1100](file://script.js#L950-L1100)
- [script.js:740-820](file://script.js#L740-L820)

**本节来源**
- [script.js:950-1145](file://script.js#L950-L1145)

## 性能要点

1. **`keyBoxes` 只在上次 draw 时重建。** 每次 `draw()` 开头清空该数组并追加新矩形，命中测试时只需要线性扫描当前帧结果，无需重新对 `LAYOUT` 做几何变换。事件处理的 O(n) 是 `keyBoxes.length`，也就是键帽数量，而不是命令行数。

2. **`FAMILY` 常量复用。** `fitFont()` 每次循环只修改 `px`，`ctx.font` 始终拼接 `px + "px " + FAMILY`，字体族部分不会被重复创建；而且 `drawKeyLabel()` 在双字符路径和非双字符路径都调用它，避免了在相同字体族上频繁 `measureText`。

3. **`fitFont()` 只在 label 过宽时缩小。** 初始字号约为 `unit × 0.30`，循环条件为 `px > 6`，最多递减到 6 px。这保证即使极窄键帽也不会死循环，同时极端情况下的最小字号仍可分辨。

4. **`mapsToKey()` 是 O(LAYOUT)。**| 对于约 60 项键位表，每次查找很快；真正的高频调用发生在 `shortcutKeys()` 产生的多条按键上，并且被 `seen` 哈希去重，因此相同绑定不会产生多次 `mapToKey` 查询。若未来扩展到带补充功能区的超大键盘，建议把 `name` 表预处理为 `{name: entryIndex}`，把查找降到 O(1)，代价是增加一个预处理对象。

5. **`heatRGB` 只做三次算术运算与一次钳制。** 参数先被 `Math.max(0, Math.min(1, t))` 限制到 [0, 1]，随后直接生成 RGB 三元组，不引入任何数组或颜色插值库。

6. **`applyScale()` 早返回。** 当 `max` 为 0 时直接返回 0，避免日志或平方根的除零分支泄漏；三种模式只有首个满足条件分支会执行。

7. **`unionOf()` 有 stamp 缓存。** `rebuildSection()` 中使用 `unionCache` 避免每次重建表格时都对所有 mode 合并一遍命令；只有在传入的 data 引用未变时才返回旧结果。

8. **DOM 重建集中在 `rebuildSection()`。** 通过 `innerHTML` 一次性替换 `tbody` 内容，比逐节点操作更快，代价是无法保留排序按钮等子节点的引用；脚本在替换前先取出 `tbody`，并在末尾调用 `sortRowsOf()` 重设排序状态。

[本节为通用性能讨论，不直接分析具体实现之外的扩展方案，因此不提供章节来源。]

## 故障排查指南

| 现象 | 可能原因 | 定位方法 |
| --- | --- | --- |
| 画布完全不可见 | `stats.max === 0`，即 `bag` 为空 | 检查 `draw()` 返回值；查看 `emptyNote` 文本中是否包含所选模式 |
| 点击无反应 | `canvas` 或 `modeSelect` 缺失导致 `boot()` 提前返回 | 检查 `id="heatmap"` 与 `id="mode-select"` 是否存在 |
| 频率为零但键帽颜色正常 | `max` 来自 `bag` 的最大值，而 `value` 累加了多个 name | 确认 `name` 数组中的名称与 `bag` 键一致 |
| 多键名只显示一半 | 未把两个字符放入 `name` 数组 | 参考双字符键的 `LAYOUT` 条目 |
| 历史周期空白 | `loadHistory()` 解析失败或 `periodIndex` 缺失 | 检查 `#keyfreq-data` 的 JSON 格式 |
| 历史记录未使用短按键 | 当天在启用 `keyfreq-record-keys` 前归档 | 会回退到 `entry.keys` 的全局比例 |
| 某命令没有任何键帽亮起 | `firstBinding()` 找不到非伪绑定，且没有 `info.keys` | 检查 `data-keys` 是否缺失；查看 Emacs 侧该命令的绑定 |
| 方向键形状错位 | `height` 不是 0.5，或 `y` 与其他方向键冲突 | 对比 `left`、`up`、`down`、`right` 的 y 值 |
| 高分屏模糊 | DPR 未应用或 `setTransform` 参数错位 | 确认 `dpr` 不为 1 时 `canvas.width/height` 同时乘了 DPR |
| 浮窗超出画布 | `left + tip.offsetWidth > rect.width` 分支未触发 | 查看 mousemove 中 tip 的 left 计算逻辑 |
| 焦点键随周期消失 | `matching` 为 0 时 `focusKey` 被强制清空 | 检查 `rowMatchesFocus()` 与 `rowKeyLists()` |

**本节来源**
- [script.js:300-470](file://script.js#L300-L470)
- [script.js:695-740](file://script.js#L695-L740)
- [script.js:850-950](file://script.js#L850-L950)
- [script.js:950-1145](file://script.js#L950-L1145)

## 二次开发与修改清单

### 在 `LAYOUT` 中插入一行新键位

推荐操作步骤：

1. 打开 `script.js`，找到 `LAYOUT` 数组的定义区域。
2. 找到目标行，插入形如新对象的条目：`name` 是键帽上出现的名称数组，`x` 放在当前行结尾，`y` 与目标行一致，`width` 与 `height` 反映物理尺寸。
3. 检查该键是否需要双字符表示。如果是，把 `name` 写成两个元素。
4. 如果这是一个控制键或方向键，确保没有遮挡 `left`、`up`、`down`、`right` 所在的右下角区域。
5. 如果它需要显示 Unicode 符号，添加对应 `KEY_LABEL` 条目。
6. 不需要修改其他查找逻辑，因为 `mapsToKey()` 只依赖 `name` 数组。
7. 用浏览器开发者工具的 Canvas 面板确认 `keyBoxes` 中的矩形没有重叠，`legendX` 仍能放下图例。

### 调整 `heatRGB` 配色区间

`heatRGB(t)` 当前使用三段固定数值插值，起点为高亮白色系，终点为纯红。如果需要加入绿色低值通道，应当：

- 明确“低值”是指接近 0 还是接近均值；现有设计把 0 与 1 映射到同一端点的两端，新增通道需要先明确 t 的语义。
- 不要把 `t` 钳制之前的原始输入暴露给颜色计算，否则会看到 `NaN` 或越界 rgb。
- 新增通道后，图例的 120 段渲染仍基于 `heatRGB(1 - i / 120)`，因此不需要改图例循环。
- 更新 `hot = t > 0.02` 阈值时，一并检查 label 颜色是否在热区与冷区间获得合适的对比度。
- 若在明暗主题下表现异常，确认热区文字是否从默认墨色切换到白色。
- 不要为了追求“更鲜艳”而改用彩虹插值；源码注释明确反对 rainbow ramp，因为彩虹会制造数据中没有的色阶边界。

### 适配更高 DPI 屏幕的原则

`U = 34` 是单个 key-unit 的逻辑像素尺度，不建议简单地增大所有键的像素值来“放大”。正确的联动原则是：

| 调整项 | 联动影响 | 调整建议 |
| --- | --- | --- |
| `U` | 直接影响所有键的宽度、高度、padding 与图例尺寸 | 按比例缩放可整体放大，但需检查 label 是否能塞进键帽 |
| `GAP` | 影响每对相邻键之间的像素间隙 | 若 `U` 变大，可按同样倍数放大以保持视觉密度 |
| `RADIUS` | 决定圆角半径，参与 `roundRect()` 的 `arcTo` 绘制 | 不应随 `U` 线性增长，否则在小键上过度圆润；最好保持固定值 |
| `FAMILY` | 不参与尺寸，但字号由 `unit` 推导 | 更换字体后可观察 `fitFont()` 的最小结尾是否为 6 px |
| `U * 0.09`、`U * 0.29` 等比例 | 控制 padding 与 label 字号 | 放大 `U` 时这些比例保持不变，才能维持键内比例一致性 |
| DPR | 不应由用户调节，只能读取 | 保证 `canvas.width/height` 与 `style.width/height` 严格分离 |

一个安全的验证顺序是：先换 `U`，再调 `GAP`，最后判断 `RADIUS` 是否仍然合适；然后用 Retina 与非 Retina 显示器交叉检查字体边缘清晰度与图例宽度。

**本节来源**
- [script.js:38-130](file://script.js#L38-L130)
- [script.js:248-255](file://script.js#L248-L255)
- [script.js:300-370](file://script.js#L300-L370)
- [README.md:1-120](file://README.md#L1-L120)

## 结论

`script.js` 把三层职责隔离得很清楚：

1. **布局层**由 `LAYOUT`、`U`、`GAP`、`RADIUS`、`FAMILY` 组成，全部采用相对单位，便于在不同窗口尺寸与 DPI 下复用。
2. **数据消费层**由 `readTables()`、`parseKeyAttr()`、`bagFrom()`、`shortcutKeys()`、`firstBinding()`、`mapsToKey()` 构成，负责把 Emacs 的命令表还原为物理键位的点击分布，并通过 `info.keys` 优先使用真实按压记录，回退到按键解析。
3. **渲染层**由 `draw()` 提供 DPR 安全、三种缩放、单色热区、阴影与边框、图例和 `{max,total}` 返回约定。

初学者阅读时建议按 `boot()` → `readTables()` → `loadHistory()` → `bagFor()` → `bagFrom()` → `draw()` 的顺序走一遍调用链。高级开发者需要扩展键盘形状时，重点只动 `LAYOUT` 与 `KEY_LABEL`；需要改进数据精度时，重点看 `parseKeyAttr()` 的 JSON/管道分支与 `info.keys` 的缩放分支；需要提升性能时，先检查 `keyBoxes`、`fitFont()` 与 `mapsToKey()` 的调用面，再考虑把 `name` 索引化为 hash。