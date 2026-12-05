# 功能详解 — HTML 报告

<cite>
**本文引用的文件 **
- [keyfreq.el](file://keyfreq.el)
- [script.js](file://script.js)
- [style.css](file://style.css)
- [README.md](file://README.md)
- [test/keyfreq-html-tests.el](file://test/keyfreq-html-tests.el)
</cite>

## 目录
1. [引言](#引言)
2. [项目结构](#项目结构)
3. [核心组件](#核心组件)
4. [架构总览](#架构总览)
5. [关键流程解析](#关键流程解析)
6. [扩展点与定制方法](#扩展点与定制方法)
7. [依赖分析](#依赖分析)
8. [性能考量](#性能考量)
9. [故障排查](#故障排查)
10. [总结](#总结)

## 引言

`keyfreq-html-v2` 是 Keyfreq 的数据可视化入口。它把 `keyfreq-table`、归档数据和可选的按次敲击记录合并后，输出一个自包含 HTML 文件：内联 `style.css` 与 `script.js`，只提供一个可交互的热力图和一个“全选”以及“每个主模式一行”的命令表。生成完成后，默认会调用 `browse-url` 打开浏览器；如果用户提供了输出路径或使用了交互前缀参数，则写入指定文件而不立即弹出浏览器。

该管线适合离线阅读、邮件附件、版本库提交和长期归档，同时保留了按需展开单列模式的体验，而不是在页面顶部堆积几十个表格。

## 项目结构

| 条目 | 作用 |
|---|---|
| `keyfreq.el` | 命令频率统计、磁盘持久化、快照聚合、HTML 报告管线 |
| `script.js` | 单画布热力图渲染、缩放与周期切换、排序逻辑 |
| `style.css` | 报告主题、固定导航栏、表格、热力图和响应式布局 |
| `README.md` | 报告说明、数据流说明与行为差异 |
| `test/keyfreq-html-tests.el` | 断言文档完整性、内联资产、URL fragment 唯一性、热控菜单数量 |

```mermaid
graph TB
    A["用户在 Emacs 中调用 keyfreq-html-v2"] --> B["读取 keyfreq-table 并加载键频文件"]
    B --> C["keyfreq--html-modes 汇总各模式总数"]
    C --> D["keyfreq--html-shortcut-index 解析快捷键"]
    D --> E["keyfreq--report-snapshots 构造历史区间"]
    E --> F["with-temp-file 写出自包含 HTML"]
    F --> G["insert style.css 到 head 的 style 标签"]
    F --> H["最后插入 script.js 源码"]
    H --> I["可选调用 browse-url 打开文件"]
    I --> J["浏览器通过 canvas 与 data-count 渲染热力图"]
```

图表来源
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)
- [script.js:1-10](file://script.js#L1-L10)

小节来源
- [keyfreq.el:124-129](file://keyfreq.el#L124-L129)
- [keyfreq.el:1348-1370](file://keyfreq.el#L1348-L1370)
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)
- [script.js:1-10](file://script.js#L1-L10)
- [style.css:1-4](file://style.css#L1-L4)
- [README.md:24-31](file://README.md#L24-L31)

## 核心组件

### `keyfreq-folder` 决定资源定位

`keyfreq-folder` 默认取 `load-file-name` 或 `buffer-file-name` 所在目录。这个自定义变量只负责查找 `style.css` 与 `script.js`，不参与数据计算。

`keyfreq--html-asset-file` 会先尝试把文件名拼接到 `keyfreq-folder` 下，再回退到 `locate-library "keyfreq"` 返回包位置的子目录。找不到时抛出错误，提示用户配置 `keyfreq-folder`。这种“优先显式路径、其次包位置”的设计，使手动安装的 fork 不会被系统包的相同名称遮蔽。

`keyfreq--html-insert-asset` 以 UTF-8 编码读入资源字符串，随后被嵌入到 HTML 中。因此，报告对外部样式或脚本没有任何运行时 HTTP 请求。

### `keyfreq--html-modes` 汇总模式集合

该函数遍历输入哈希表，忽略非 cons 条目，按 `(major-mode . count)` 累加每个主模式的命中总数，然后先按总数降序，再按模式名升序排序。排序结果用于：

1. 决定模式选择下拉框的顺序。
2. 生成 `<section data-mode="MODE">` 区块顺序。
3. 提供 All major modes 的全局汇总表与逐模式细分。

### 模板拼装过程

报告使用缓冲文本拼装，主要经历以下阶段：

| 阶段 | 代码职责 |
|---|---|
| 初始化 | 复制 `keyfreq-table`，加载持久化表 |
| 元信息 | 计算总按键次数、模式数和 mode/command 对数 |
| 快捷键索引 | 为每个模式构建命令到快捷键映射 |
| 历史快照 | 收集 now、Today、最近 7 天、最近 30 天和每年一份区间 |
| 卡片区域 | 插入模式、缩放、周期三组控制菜单 |
| 全量表格 | 按主模式分组的“全选”行 |
| 逐模式表格 | 每个主模式一个 `data-mode` 区块 |
| 数据载荷 | JSON 片段供脚本消费 |
| 样式与脚本 | 内联样式和最终脚本区段 |

### 交互式热控件

`keyfreq--html-insert-card` 构造一个带 `id="heatmap-card"` 的分区，内部包括：

- `mode-select`：All major modes 与各模式。
- `scale-select`：sqrt、linear、log。
- `period-select`：仅当历史区间的数量大于一时才出现。
- 固定高度状态栏。
- `canvas id="heatmap"`。
- tooltip 容器。
- 空数据提示。

所有数据都通过 `<script type="application/json" id="keyfreq-data">` 进入浏览器，脚本不需要再访问 Emacs 进程。

## 架构总览

下图展示了从数据源到浏览器渲染的主要链路。

```mermaid
sequenceDiagram
    participant User as "用户会话"
    participant Report as "keyfreq-html-v2"
    participant Table as "keyfreq-table 与持久化表"
    participant Index as "快捷键解析"
    participant Writer as "临时文件写器"
    participant Assets as "style.css 与 script.js"
    participant Browser as "外部浏览器"

    User->>Report: "执行 keyfreq-html-v2"
    Report->>Table: "合并内存表与键频文件"
    Report->>Index: "按模式解析快捷键"
    Index-->>Report: "per-mode 与全局快捷键映射"
    Report->>Writer: "写入 html、head 与 body"
    Writer->>Assets: "内联样式与脚本"
    Assets-->>Writer: "文本内容"
    Writer-->>User: "生成自包含文件"
    User->>Browser: "可选择打开浏览文件"
    Browser->>Browser: "使用 data-count 绘制热力图"
```

图表来源
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)
- [script.js:1-10](file://script.js#L1-L10)

## 关键流程解析

### 表数据拉取与模式分组

`keyfreq--html-modes` 只做两件事：过滤有效的 `(major-mode . command)` 键，并把同一主模式的计数器累计起来。这意味着即使同一个模式中出现多个命令，也会稳定地产生一个代表该模式的 `data-mode` 区块。

真正的命令级列表来自 `keyfreq-filter-major-mode table mode`。也就是说，模式汇总只影响菜单和区块顺序，逐行数据则由过滤器取得。

### 快捷键解析的两条路径

快捷键解析支持两个来源：

1. 记录文件中的真实按键。
2. 回退到 `where-is-internal` 在当前模式或全局映射中查找。

解析优先级如下：

```mermaid
flowchart TD
    Start(["获取命令的快捷键文本"]) --> HasRecorded{"是否存在已记录的按键?"}
    HasRecorded -->|"有"| RecordText["取记录按键并按计数排序拼接"]
    HasRecorded -->|"无"| HasMap{"模式是否有键映射?"}
    HasMap -->|"有"| ModeResolve["在模式自身键映射中解析"]
    HasMap -->|"无"| GlobalCache["查询全局缓存或 global-map"]
    ModeResolve --> Cleaned["丢弃伪绑定与不可打印范围"]
    GlobalCache --> Cleaned
    RecordText --> Result(["输出 escaped 快捷键"])
    Cleaned --> Result
```

图表来源
- [keyfreq.el:1461-1530](file://keyfreq.el#L1461-L1530)
- [keyfreq.el:1532-1548](file://keyfreq.el#L1532-L1548)

### 单元格与属性输出

命令行的“次数”和“百分比”来自 `keyfreq-list`，但实际数字同时写入 `<td data-count="N">`。这样 JavaScript 不用从零解析百分比就能进行缩放、筛选和 hover 统计。

“快捷键”单元格还携带可选的 `data-keys`，内容是 `[["key", count], ...]` 形式的 JSON 数组。这种设计让包含冒号、逗号等字符的快捷方式也能被脚本精确还原。

### 输出文件与标题

`keyfreq-html-v2` 的文件名有三种来源：

| 情况 | 目标 |
|---|---|
| 明确传入 FILENAME | 写入用户指定的绝对或相对路径 |
| 交互模式下带有前缀参数 | 用 `read-file-name` 选择目录 |
| 普通交互调用 | 写入 `temporary-file-directory` 下的临时 HTML |

标题格式为 `Keyfreq Report - N commands in M modes`，其中命令数是哈希表大小，模式数由 `keyfreq--html-modes` 的条目数得出。页面的 summary 段落同时展示 mode/command 对数、模式数和总调用次数。

### `browse-url` 的触发时机

只有当 `open` 参数非 nil 时才调用 `browse-url`。交互调用默认将 `open` 设为 true。若用户显式传了 FILENAME，仍可能保留 open 行为；测试用例覆盖的是输出后文件存在的静默场景，而交互式调用则是默认的弹出路径。

## 详细组件解析

### `keyfreq--html-modes` 的数据语义

| 项目 | 含义 |
|---|---|
| 输入 | 含 `(major-mode . command)` 键的哈希表及对应计数 |
| 输出 | `(major-mode . total)` 列表 |
| 排序键 | 先按 total 降序，再按模式符号名升序 |
| 用途 | 模式菜单、`data-mode` 区块、全局与单模式摘要 |
| 复杂度 | 一次遍历表项，再进行模式级聚合和常量比较排序 |

```mermaid
flowchart LR
    Input["keyfreq-table"] --> Loop["遍历键值对"]
    Loop --> Filter{"键是 cons?"}
    Filter -->|"否"| Drop["忽略"]
    Filter -->|"是"| Accumulate["按 major-mode 累加计数"]
    Accumulate --> Sort["按总数降序、名称升序排序"]
    Sort --> Output["返回 keyfreq--html-modes 结果"]
```

图表来源
- [keyfreq.el:1365-1381](file://keyfreq.el#L1365-L1381)

小节来源
- [keyfreq.el:1365-1381](file://keyfreq.el#L1365-L1381)
- [keyfreq.el:1405-1548](file://keyfreq.el#L1405-L1548)

### 资源内联策略

| 策略 | 优点 | 代价 |
|---|---|---|
| 内联 `style.css` | 移动、邮寄、commit 后仍可离线渲染 | HTML 体积增长 |
| 内联 `script.js` | 单次请求变为零网络往返；避免资源路径漂移 | 体积进一步增长，调试需查看生成的 HTML |
| 不引用外部 CSS/JS | 测试断言报告中不存在 `.js` 或 `.css` 引用 | 无法统一更新已发布的旧报告 |
| `keyfreq-folder` 回退到 `locate-library` | 兼容不同安装方式 | 仍需确保资源存在于 Emacs 加载目录下 |

测试覆盖了三类断言：`<style>` 与 `<script>` 存在、不包含外部样式脚本引用、且 `canvas[hidden]` 选择器出现在 HTML 中，保证隐藏逻辑具备对应的声明式规则。

小节来源
- [keyfreq.el:1370-1397](file://keyfreq.el#L1370-L1397)
- [keyfreq.el:1668-1677](file://keyfreq.el#L1668-L1677)
- [test/keyfreq-html-tests.el:158-190](file://test/keyfreq-html-tests.el#L158-L190)

### CSS 排版、配色与响应式布局

| 元素 | 作用 |
|---|---|
| `body` | 定义字体栈、前景色和背景色 |
| `.content` | 将表格内容限制在最大宽度，居中并留出顶部跳过栏空间 |
| `h1` / `.summary` | 报告标题和统计摘要 |
| `h2` | 模式分区标题，左侧红条标记，并处理锚点跳转安全距 |
| `table` | 固定列宽布局，交替背景和 hover 高亮 |
| `th:nth-child` 和 `td:nth-child` | 纯位置选择器避免对 ID 强耦合 |
| shortcut 单元格 | 允许 `pre-wrap` 换行，防止超长按键序列撑开页面 |
| `.empty` | 空选中结果的提示条 |
| `canvas` | 块级显示，最大宽度 100%，高度保持比例 |
| `.skipbar` | 固定顶栏，搜索输入框和按钮 |
| `canvas[hidden]` | 没有数据的画布不占据空白位 |

热力图的配色不在 CSS 中实现，而是在 `script.js` 的单条强调色渐变上完成；CSS 只负责画布尺寸、tooltip 区域、状态栏和控制区布局。这样做避免了 rainbow 色带引入的数据错觉，也把颜色决策交给运行时代码以适配浅色或深色偏好。

小节来源
- [style.css:1-230](file://style.css#L1-L230)
- [script.js:1-10](file://script.js#L1-L10)
- [README.md:68-90](file://README.md#L68-L90)

### 输出流程序列

```mermaid
sequenceDiagram
    participant Caller as "调用者"
    participant Entry as "keyfreq-html-v2"
    participant Data as "快照与快捷键索引"
    participant File as "临时文件写器"
    participant Asset as "内联资源"
    participant OS as "操作系统"

    Caller->>Entry: "可选 filename 与 open"
    Entry->>Data: "汇总模式、构建快捷键索引、构造历史快照"
    Data-->>Entry: "per-mode 表、全局键映射、JSON 负载"
    Entry->>File: "写 DOCTYPE、head、style、summary、card、sections"
    File->>Asset: "插入 style.css"
    Asset-->>File: "样式文本"
    File->>Asset: "插入 script.js"
    Asset-->>File: "脚本文本"
    File->>OS: "保存文件"
    Entry-->>Caller: "返回文件路径，必要时调用 browse-url"
```

图表来源
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)

## 扩展点与定制方法

### 注入自定义报告分区

最直接的扩展方式是调整模式遍历逻辑。当前实现使用 `keyfreq--html-modes` 作为数据来源，并在 `keyfreq-html-v2` 的主循环中：

1. 为每个模式生成 `data-mode` 区块。
2. 插入一个 `<h2 id>`。
3. 调用 `cell` lambda 输出每行模式对应的命令表。
4. 追加记录每个 `data-mode` 与 DOM 节点的 id 映射，供后续渲染交互使用。

要加入自定义分区，可以：

| 需求 | 建议做法 |
|---|---|
| 在全视图和各模式之外增加一块报表 | 在写入 `</main>` 之前插入自己的 `<section>`，同样设置稳定的 `id` |
| 复用快捷键与快捷键键值属性 | 使用已经建好的 `all-keys` 与 `all-recorded` |
| 复用 `keyfreq-list` 的行格式 | 使用现有的 `cell` lambda 或 `keyfreq-format-list` |
| 参与模式选择菜单 | 修改 `keyfreq--html-modes` 的聚合规则，或在 card 控制区追加一个选择分支 |
| 完全替换输出流程 | 改写 `keyfreq-html-v2` 的 `dolist entry modes` 阶段，保留模板结构和 id 契约 |

### 修改输出路径与标题

输出路径的优先级为：

1. 显式传入的 `filename`。
2. 交互前缀参数通过 `read-file-name` 得到的路径。
3. 默认的 `temporary-file-directory` 临时文件。

标题和内容摘要分别通过格式化语句生成：

- `<title>` 使用命令数与模式数。
- `.summary` 使用 mode/command 对数、模式数、总调用数和生成时间。

修改这些格式不会影响 HTML 结构稳定性，但会影响报告可读性和浏览器标签页标识。若要保留向后兼容性，建议在新增字段时采用尾部追加方式，而非改变已有数值顺序。

### 控制 `keyfreq-folder` 的路径解析

`keyfreq-folder` 是扩展资产目录的最佳入口。常见场景包括：

| 场景 | 做法 |
|---|---|
| 使用本地 fork 开发样式 | 把 `style.css` 放入加载目录或自定义目录，再设置 `keyfreq-folder` |
| 共享团队报告主题 | 把统一样式放在包加载目录下 |
| 报告只依赖已发布版本 | 不要指向未发布的外部目录，以免生成 HTML 因路径缺失而报错 |
| 需要多份外观 | 生成不同 HTML 时传入不同的 `keyfreq-folder`，或在生成阶段做样式替换 |

注意：`keyfreq--html-asset-file` 失败时会抛出错误。若只想让旧行为生效，应在调用前先确认资源存在。

小节来源
- [keyfreq.el:124-129](file://keyfreq.el#L124-L129)
- [keyfreq.el:1348-1370](file://keyfreq.el#L1348-L1370)
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)

## 依赖分析

```mermaid
graph TB
    A["keyfreq-html-v2"] --> B["keyfreq--html-modes"]
    A --> C["keyfreq--recorded-keys"]
    A --> D["keyfreq--html-shortcut-index"]
    A --> E["keyfreq--report-snapshots"]
    A --> F["keyfreq--history-payload"]
    A --> G["keyfreq--json-history"]
    A --> H["keyfreq--html-insert-asset"]
    H --> I["keyfreq--html-asset-file"]
    I --> J["keyfreq-folder"]
    I --> K["locate-library"]
    L["browser"] --> M["script.js"]
    M --> N["canvas 渲染"]
    H --> O["style.css"]
```

图表来源
- [keyfreq.el:1348-1370](file://keyfreq.el#L1348-L1370)
- [keyfreq.el:1532-1548](file://keyfreq.el#L1532-L1548)
- [keyfreq.el:1607-1735](file://keyfreq.el#L1607-L1735)

### 直接依赖

| 依赖 | 类型 | 作用 |
|---|---|---|
| `cl-lib` | Elisp 工具 | hash 遍历、列表运算 |
| `json` | Elisp 模块 | 历史负载序列化 |
| `keyfreq-table` | 数据结构 | 命令频率增量存储 |
| `keyfreq-file` | 文件 | 持久化累计计数 |
| `keyfreq-folder` | 自定义变量 | 资源查找根目录 |
| `browse-url` | 系统钩子 | 生成后打开文件 |
| `script.js` | 前端资源 | 单一画布渲染逻辑 |
| `style.css` | 样式资源 | 排版、热力布局与主题 |

### 模块耦合

- `keyfreq-html-v2` 是上层协调者，负责数据收集、模板拼装和资源内联。
- `keyfreq--html-*` 系列是中层工具，把计数、记录键、快捷键解析和转义解耦。
- `keyfreq--html-modes` 是数据模型入口，也是最自然的扩展截点。
- 前端完全基于 DOM 节点、`data-*` 属性和 JSON 载荷，不反向依赖 Elisp。

## 性能考量

| 操作 | 复杂度特征 | 注意事项 |
|---|---|---|
| `keyfreq--html-modes` | 线性扫描表项 + 模式级聚合 | 模式极多时排序成本上升，但对常规日志仍可接受 |
| 快捷键索引 | 每模式遍历命令集，全局缓存减少重复解析 | 未绑定命令可能多次查 global map |
| JSON 载荷 | 随快照数量和命令数增长 | 历史区间过多会增加 HTML 体量和首屏脚本初始时间 |
| 内联资源 | 每次生成都把样式与脚本拷贝进 HTML | 便于离线传播，但不会利用浏览器资源缓存 |
| DOM 生成 | `with-temp-buffer` + 串接文本 | 避免频繁重算，现有设计只在 cell 闭包里生成字符串 |
| 渲染 | 单画布 + 延迟重建隐藏表格 | 选择新模式才构建其 DOM，降低初始绘制压力 |

总体趋势是：**Elisp 侧承担生成责任，JavaScript 侧承担交互责任**。由于所有历史数据都以 JSON 预置进 HTML，浏览器无需额外请求，但也意味着 HTML 文件会随历史记录增长。

## 故障排查

| 现象 | 可能原因 | 处理方式 |
|---|---|---|
| 报出找不到资源 | `keyfreq-folder` 未指向包含 `style.css` 或 `script.js` 的目录 | 重新设置 `keyfreq-folder`，或确认包加载目录中包含资产 |
| 报告里看不到快捷键 | 尚未开启记录，或该按键发生在没有记录能力的上下文中 | 检查 `keyfreq-record-keys`，确认侧文件与归档存在 |
| 快捷键为空 | 命令仅在特定模式映射中绑定 | 确保报告使用该模式的 keymap 而非全局映射 |
| 报告体积明显增大 | 启用了大量历史区间 | 删除过期归档或缩小报告窗口 |
| 浏览器中没有热力图 | `keyfreq-data` 脚本未生成或未内联 | 检查 JSON 块是否被正确写入 |
| 点击关键词后表格行数异常 | `data-count` 或 `data-keys` 未传递 | 检查单元格生成逻辑与快捷键索引结果 |
| 旧报告无法打开 | 内联的是旧版脚本或 CSS | 重新通过 `keyfreq-html-v2` 生成新报告 |

### 常见问题根源

1. **资源缺失**：`keyfreq--html-asset-file` 找不到文件时会抛出错误。这是资产路径问题，不是数据问题。
2. **快捷键无法落地**：命令环路本身看不到 `read-event`/`read-key` 期间输入的键，这部分由 advice 捕获；ESC 单独按下属于前缀键，也不会直接驱动命令。
3. **不可打印字符污染输出**：`keyfreq--html-printable` 会把不可打印字节替换为问号，保证 HTML 始终为合法 UTF-8。
4. **锚点冲突**：`keyfreq--html-id` 会对非法字符去重，并处理 ID 碰撞。

小节来源
- [keyfreq.el:1348-1370](file://keyfreq.el#L1348-L1370)
- [keyfreq.el:1449-1548](file://keyfreq.el#L1449-L1548)
- [README.md:152-215](file://README.md#L152-L215)

## 总结

`keyfreq-html-v2` 的管线是一个清晰的分层结构：

- **数据层**：`keyfreq-table` 加上持久化的键频文件和按日归档。
- **聚合层**：`keyfreq--html-modes`、快捷键索引和历史快照共同构成报告的视图模型。
- **装配层**：`keyfreq-html-v2` 依次写出 `DOCTYPE`、`head`、内联样式、摘要、卡片、全选表和逐模式表。
- **前端层**：`script.js` 用一个画布、三个选择器和 `data-count` 数据承载全部交互；`style.css` 限定排版、热力可视范围和响应式行为。

对于希望扩展示意区的开发者，最佳切入点仍是 `keyfreq--html-modes` 遍历阶段及其后方的 `dolist` 模式输出区。若要控制输出位置，应使用显式 `filename`、交互前缀参数或直接定制 `keyfreq-folder`。内联策略带来离线可读性与分发便利性，代价是 HTML 体积和样式变更不会自动传播到旧报告。只要维护好 `data-mode`、ID 唯一性和 `data-count` 契约，扩展部分就能顺畅接入既有的热力图、表格与历史记录机制。