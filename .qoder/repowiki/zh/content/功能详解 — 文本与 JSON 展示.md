# 功能详解 — 文本与 JSON 展示

<cite>
**本文档引用的文件**   
- [keyfreq.el](file://keyfreq.el)
- [README.md](file://README.md)
</cite>

## 目录

1. [引言](#引言)
2. [项目结构](#项目结构)
3. [核心组件总览](#核心组件总览)
4. [架构概览](#架构概览)
5. [关键实现分析](#关键实现分析)
6. [读取路径对比：`keyfreq-show` 与 `keyfreq-json`](#读取路径对比keyfreq-show-与-keyfreq-json)
7. [下游工具导入注意事项](#下游工具导入注意事项)
8. [故障排查指南](#故障排查指南)
9. [结论](#结论)

## 引言

`keyfreq` 用于统计 Emacs 命令被调用的次数，并把这些统计数据从内存中的哈希表持久化到磁盘，再以**文本表格**或 **JSON** 形式向外暴露。本文聚焦两条对外读取路径：

| 导出用途 | 入口命令 | 主要输出位置 | 典型受众 |
|---|---|---|---|
| 人在 Emacs 中浏览 | `keyfreq-show` | 名为 `*frequencies*` 的缓冲 | 人类用户 |
| 机器消费 | `keyfreq-json` | 用户指定的文件 | 脚本、数据库、热力图后端等下游工具 |

两者在数据起点上是一致的：都以进程内 `keyfreq-table` 为基表，再合并已持久化的 `keyfreq-file`；但在转换目标上完全不同——`keyfreq-show` 追求“按 period（模式分组）阅读”的人机可读文本，`keyfreq-json` 追求“键名可索引、可扩展”的结构化文档。理解这个差异，就能正确选择导出方式并避免把 JSON 当作顺序数组解析。

[本节为概念性说明，不直接分析具体源文件]

## 项目结构

仓库包含一个主包文件 `keyfreq.el`，以及 HTML 报告所需的资源文件；测试位于 `test/` 目录。本文只关注 ELisp 实现，因为它承载了文本与 JSON 两条读取路径的全部逻辑。

```mermaid
graph TB
    subgraph "Keyfreq 主程序"
        KEYFREQ["keyfreq.el<br/>命令捕获、哈希表、持久化、导出"]
    end

    subgraph "统计文件"
        DATAFILE["~/.emacs.keyfreq<br/>模式命令对计数"]
        KEYSFILE["~/.emacs.keyfreq.keys<br/>实际按键序列记录"]
    end

    subgraph "对外读取路径"
        TEXTPATH["keyfreq-show<br/>*frequencies* 文本表格"]
        JSONPATH["keyfreq-json<br/>结构化 JSON"]
        HTMLPATH["keyfreq-html-v2<br/>交互式热图报告"]
    end

    KEYFREQ --> DATAFILE
    KEYFREQ --> KEYSFILE
    KEYFREQ --> TEXTPATH
    KEYFREQ --> JSONPATH
    KEYFREQ --> HTMLPATH
```

**图表来源**
- [keyfreq.el:575-605](file://keyfreq.el#L575-L605)
- [keyfreq.el:1716-1779](file://keyfreq.el#L1716-L1779)

**章节来源**
- [keyfreq.el:1-2399](file://keyfreq.el#L1-L2399)

## 核心组件总览

下表列出与本文两条读取路径直接相关的公共函数，便于快速定位源码位置。

| 函数 | 作用 | 返回 / 副作用 | 调用方 |
|---|---|---|---|
| `keyfreq-list` | 把哈希表转成 `(sum . ((command . count) ...))` 结构 | 列表 | `keyfreq-show`、`keyfreq-json-encode` |
| `keyfreq-format-list` | 按列对齐输出文本 | 字符串 | `keyfreq-show` |
| `keyfreq-where-is` | 查询命令绑定到的键盘按键 | 逗号分隔的按键描述 | `keyfreq-format-list` |
| `keyfreq-filter-major-mode` | 从表中筛出某一 major mode 的记录 | 哈希表 | `keyfreq-show`、`keyfreq-json-encode` |
| `keyfreq-groups-major-modes` | 提取所有出现的 major mode 并累计计数 | `((mode sum) ...)` | `keyfreq-show`、`keyfreq-json-encode` |
| `keyfreq-show` | 显示文本列表视图 | 更新 `*frequencies*` 缓冲 | 用户交互 |
| `keyfreq-json` / `keyfreq-json-encode` | 导出 JSON 文件 | 写入磁盘文件 | 用户交互 |
| `keyfreq-sort-file` | 一次性的按键排序规范化 | 重写统计文件 | 用户交互 |

**章节来源**
- [keyfreq.el:482-541](file://keyfreq.el#L482-L541)
- [keyfreq.el:544-573](file://keyfreq.el#L544-L573)
- [keyfreq.el:575-605](file://keyfreq.el#L575-L605)
- [keyfreq.el:1716-1779](file://keyfreq.el#L1716-L1779)
- [keyfreq.el:2230-2260](file://keyfreq.el#L2230-L2260)

## 架构概览

从一次按键到可见数字，系统经过“捕获 → 内存增量 → 触发保存 → 持久化 → 服务”五个阶段。本文讨论的两条读取路径处于最后一步。

```mermaid
flowchart TD
    Capture["1. 捕获<br/>pre-command-hook 与 read-* 建议"] --> Delta["2. 内存缓冲区<br/>(major-mode . command) → count"]
    Delta --> Trigger["3. 触发：<br/>定时器、退出、显式保存"]
    Trigger --> Persist["4. 持久化<br/>锁、日归档、汇总、按键侧文件"]
    Persist --> Serve["5. 服务：<br/>keyfreq-show / keyfreq-json / keyfreq-html-v2"]
    Cache["keyfreq-table<br/>未落盘的增量"] --> Persist
    Persist -->|读取| Cache
```

**图表来源**
- [README.md:138-163](file://README.md#L138-L163)

`keyfreq-show` 和 `keyfreq-json` 都先复制当前内存哈希表并合并已持久化的统计，因此**关闭 Emacs 前没有落盘的增量也会出现在导出结果里**。这是理解二者行为一致性的关键前提。

[本节为总体流程说明，未直接分析具体函数体]

## 关键实现分析

### 第一步：`keyfreq-list` 展开哈希表

`keyfreq-list` 是两条读取路径的共同起点。它遍历传入哈希表的每一项 `(key value)`，其中 `key` 形如 `(major-mode . command)`，并对以下情形分别处理：

| 参数 `reverse` | 排序行为 | 示例用法 |
|---|---|---|
| `nil` | 按 `count` 降序，最常用命令在前 | 默认的查看视图 |
| `'no-sort'` | 不排序，保留插入顺序 | `keyfreq--sort-file-locked` 使用它避免每次保存产生完全重排 |
| 其他真值 | 按 `count` 升序 | `keyfreq-format-list` 的 `%` 列需要稳定计算总和 |

`limit` 参数支持三种阈值筛选：正数时只保留调用次数严格大于该值的项，负数时只保留小于 `(- limit)` 的项，零则不过滤。注意这里的比较是严格的 `>` 与 `<`，不等于号不会出现在边界上。

最终返回值是一个 cons：`car` 是所有 `count` 之和，`cdr` 是 `(command . count)` 配对列表。`keyfreq-format-list` 用 `car` 算百分比基数，用 `cdr` 逐个生成行。

**复杂度分析**

| 操作 | 时间复杂度 | 说明 |
|---|---|---|
| 构建配对列表 | O(n) | n 为哈希表中条目数 |
| 默认排序 | O(n log n) | 基于 `cdr` 的数值比较 |
| 不排序分支 | O(1) | 直接返回原始逆序构造结果 |
| 阈值过滤 | O(n) | 在遍历时就地决定 |

对于日常规模（数千到数万条），这部分开销可以忽略，真正耗时的是后续的按键解析与 JSON 编码。

**章节来源**
- [keyfreq.el:482-511](file://keyfreq.el#L482-L511)

### 第二步：`keyfreq-format-list` 生成人读文本

该函数的格式化策略由第三个参数 `func` 控制：

| `func` 取值 | 每行内容 | 是否含百分比 |
|---|---|---|
| `nil` | `count` + 命令名 | 否 |
| `t` | `count` + 百分比 + 命令名 + `keyfreq-where-is` 解析结果 | 是 |
| `'raw'` | 纯 `count space command`，无格式填充 | 否 |
| 自定义函数 | `(count percentage command)` | 由调用方自行拼接 |

当 `func` 为 `t` 时，函数会扫描整个列表，取命令名的最大长度 `max-len`，再用固定宽度占位符把命令左对齐，最后一列留出空间给快捷键描述。若某个命令在当前全局键图中没有任何绑定，`ignore-errors` 会把这一列留空而不是抛出错误。

`keyfreq-show` 传入的是 `t`，这正是为什么默认视图中可以看到百分比，也能看到命令对应的快捷键。

**章节来源**
- [keyfreq.el:514-541](file://keyfreq.el#L514-L541)

### 第三步：`keyfreq-where-is` 的按键定位能力

`keyfreq-where-is` 通过 `where-is-internal` 查询命令被绑定的键，并用 `key-description` 转换成 `C-c`、`M-x`、`RET` 之类的人类可读形式，多个绑定以逗号连接。它的第二个参数 `keymaps` 允许指定额外搜索范围；如果不传，就只在 `global-map` 中查找。

这个函数有两条价值不同的用途：

1. **解释统计列**：在 `keyfreq-show` 中帮助读者理解某个高频率命令是怎么触发的。
2. **定位数据来源**：当一条高频命令没有绑定（例如 `self-insert-command`）时，返回值提示“它是字符输入”，从而区分真实命令与字符流。

需要注意，Emacs 30 之后的 `where-is-internal` 签名增加了 `FIRSTONLY`、`NOINDIRECT` 等参数，而这里用的是三参形式，因此兼容性注释明确记录了其行为差异。

**章节来源**
- [keyfreq.el:544-560](file://keyfreq.el#L544-L560)

### 第四步：`keyfreq-show` 的完整读取过程

`keyfreq-show` 的参数只有 `major-mode-symbol`，但配合 prefix 键可以获得不同行为：

| 调用方式 | `major-mode-symbol` | 显示范围 |
|---|---|---|
| 直接调用 `M-x keyfreq-show` | `nil` | 全部 major mode |
| `C-u M-x keyfreq-show` | 当前 buffer 的 major mode | 单个模式 |

内部步骤如下：

```mermaid
sequenceDiagram
    participant User as "用户"
    participant Show as "keyfreq-show"
    participant List as "keyfreq-list"
    participant Format as "keyfreq-format-list"
    participant WhereIs as "keyfreq-where-is"
    participant Buf as "*frequencies* 缓冲"

    User->>Show: 调用并可选传入 major-mode-symbol
    Show->>Show: copy-hash-table(keyfreq-table)
    Show->>Show: keyfreq-table-load(table)
    alt 指定了 major mode
        Show->>List: 先 filter-major-mode 再 list
    else 未指定
        Show->>List: groups-major-modes 后 list
    end
    Show->>Format: list, t
    Format->>WhereIs: 为每条命令解析快捷键
    WhereIs-->>Format: 按键描述或空串
    Format-->>Show: 带百分比与快捷键的多行文本
    Show->>Buf: display-message-or-buffer
```

**图表来源**
- [keyfreq.el:575-605](file://keyfreq.el#L575-L605)
- [keyfreq.el:514-541](file://keyfreq.el#L514-L541)

关于本小节的一个重要澄清：**`keyfreq-show` 并不按 “period = 今天 / 7 天 / 30 天” 这类时间窗口做筛选。** 它总是展示当前内存表与持久化文件的合并结果，也就是“自上次保存以来”的全部累计。时间维度的 period 筛选属于 `keyfreq-html-v2` 的热力图卡片；如果你需要在命令行或批量脚本里做 period 筛选，应直接读统计文件并使用日归档目录（见下文“下游工具导入注意事项”）。

`keyfreq-show` 输出的缓冲标题会根据是否限定模式而变成 `"For all major modes"` 或 `"For <mode-name>"`，随后紧跟格式化好的表格行。

**章节来源**
- [keyfreq.el:575-605](file://keyfreq.el#L575-L605)

### 第五步：`keyfreq-json` 的输出结构

`keyfreq-json` 本身只做交互与写入，真正的编组工作交给 `keyfreq-json-encode`。后者接收一个已经包含内存增量的哈希表，输出一个包含三个顶层属性的对象：

| 顶层键 | 类型 | 含义 |
|---|---|---|
| `format` | 数字常量 | 当前版本号为 `1` |
| `commands` | 数组 | 去重后的命令符号列表，按在哈希表中首次出现顺序编号 |
| `frequencies` | 数组 | 交替排列 `[major-mode, (unique-commands..., unique-counts...)...]` |

`commands` 由 `keyfreq-groups-major-modes` 遍历得到，每个命令被分配从 `0` 开始的索引；`frequencies` 按 `keyfreq-used-major-modes` 的顺序逐模式追加，模式下的 `cmd-count-pairs` 只收集当前模式中出现过的命令索引和出现的 count 值。也就是说：

- 第 `i` 个元素如果下标是奇数，它是一个 major mode 名称；
- 下标是偶数，它是一个紧凑矩阵片段，奇数位是命令 index、偶数位是该模式下出现的 count；
- 同一命令在同一模式下只出现一次，重复 count 也不重复；
- 不在某模式中出现的命令不会被放进该模式的片段里，下游必须依赖 `commands` 做完整映射。

这是一个**稀疏压缩表示**，适合列存型分析引擎。

**向后兼容约定**

| 方面 | 规则 |
|---|---|
| `format` 字段 | 是识别版本的唯一可靠依据；未来可在不破坏解析的前提下新增顶层键 |
| `commands` 顺序 | 随哈希表迭代而定，不保证字母序或频率序 |
| `frequencies` 顺序 | 随 `keyfreq-used-major-modes` 的返回顺序，即模式在统计中首次出现的顺序 |
| 空表 | `commands` 为空数组，`frequencies` 为空数组 |
| 未知版本 | 下游应先判 `format == 1`，否则拒绝或降级 |

需要特别强调：**JSON 键顺序不是契约的一部分。** 虽然当前代码按 `format → commands → frequencies` 输出，任何下游解析器都不应假设 `commands` 永远在 `frequencies` 之前。同理，`frequencies` 内部的元组和矩阵片段的相对顺序也不能被替换成同名键的对象数组，因为这种替换会同时改变序列化形态和解析成本。

```mermaid
flowchart TD
    Start(["keyfreq-json-encode"]) --> CopyTable["复制内存哈希表"]
    CopyTable --> Merge["合并 keyfreq-file"]
    Merge --> BuildCommands["遍历 groups-major-modes<br/>建立 command 索引"]
    BuildCommands --> LoopModes["逐模式遍历 used-major-modes"]
    LoopModes --> FormatList["keyfreq-format-list<br/>收集 command 索引与 count"]
    FormatList --> Dedup{"索引与 count 是否已存在？"}
    Dedup -->|否| Append["追加到 cmd-count-pairs"]
    Dedup -->|是| Skip["跳过"]
    Append --> ModeEntry["写入 mode 名称"]
    Skip --> ModeEntry
    ModeEntry --> Matrix["追加矩阵片段"]
    Matrix --> MoreModes{"还有模式吗？"}
    MoreModes -->|是| LoopModes
    MoreModes -->|否| Encode["json-encode 输出对象"]
    Encode --> End(["返回 JSON 字符串"])
```

**图表来源**
- [keyfreq.el:1716-1779](file://keyfreq.el#L1716-L1779)

**章节来源**
- [keyfreq.el:1716-1779](file://keyfreq.el#L1716-L1779)

## 读取路径对比：`keyfreq-show` 与 `keyfreq-json`

两条路径共享同一个数据源，但面向完全不同的约束。下表把差异拆开说清。

| 维度 | `keyfreq-show` | `keyfreq-json` |
|---|---|---|
| 目标格式 | 多行对齐文本 | 单份 JSON 文档 |
| 存储位置 | 内存中的 `keyfreq-buffer` 变量对应的缓冲，默认 `*frequencies*` | 用户通过 `read-file-name` 选择的文件 |
| 模式筛选 | 可选单一 major mode；默认全量 | 全量，无法按模式裁剪 |
| 时间 period | 不区分 | 不区分；若要 period 语义需自行按日归档文件拆分 |
| 输出列 | 次数、百分比、命令、快捷键 | `format` / `commands` / `frequencies` 三段结构 |
| 排序 | 默认按次数降序 | 不保证命令或模式顺序 |
| 覆盖保护 | 无 | 可选 `confirm`，存在时询问是否覆写 |
| 典型下游 | 人工核对、审计 | 数据库导入、报表流水线、热图后端 |

**`keyfreq-show` 的列顺序说明**

由于 `keyfreq-format-list` 的格式化模板是“次数 + 百分比 + 命令 + 快捷键”，读者在 `*frequencies*` 里看到的是四个视觉列。如果某命令没有任何绑定，快捷键列为空，不会消失。命令名前有一段固定宽度留白，因此肉眼对齐靠的是空格而非制表符——这一点很重要，**下游不应以 `tab` 分割该行**。

**关于 “按 period 筛选” 的实际情况**

`keyfreq-show` 的参数名虽为 `major-mode-symbol`，但 README 中的 “Period” 菜单属于 `keyfreq-html-v2` 的 HTML 报告卡片，并非 `keyfreq-show`。HTML 版本从日归档目录构造周期选项（今天、过去 7 天、过去 30 天、All time、每年各月），并把对应快照注入页面脚本。如果你只需要纯命令频率而不需要按键热图，可以直接走 `keyfreq-json`；如果需要 period 语义，应把统计文件按日期拆成多条记录后再送入下游模型。

[本节中部分内容为概念性对照，已分别标注引用来源]

## 下游工具导入注意事项

### JSON 导入的正确姿势

推荐的分三步策略：

1. **校验版本**：读取顶层 `format` 字段，非 `1` 时立即中止。
2. **建立双向索引**：按 `commands[i]` 建命令符号表，再把 `frequencies` 从头到尾遍历，把 `frequencies[奇数位]` 当成 mode 名、偶数位当成 mode fragment 头。
3. **解码矩阵片段**：片段从 mode 之后开始，两个连续整数为一组——第一个是 `commands` 的下标，第二个是该模式下的调用次数。遇到下一个奇数位就说明本模式结束。

伪流程：

```mermaid
flowchart TD
    Start(["读取 JSON"]) --> Validate{"format == 1 ?"}
    Validate -->|否| Abort["拒绝并报错"]
    Validate -->|是| IndexCommands["commands → 命令符号表"]
    IndexCommands --> ScanFrequencies["从头扫描 frequencies 数组"]
    ScanFrequencies --> OddPos{"下标是奇数？"}
    OddPos -->|是| NewMode["记录新 major mode"]
    OddPos -->|否| PairCount["读出命令下标与次数"]
    PairCount --> More{"还有元素吗？"}
    More -->|是| ScanFrequencies
    More -->|否| Done(["完成映射"])
    NewMode --> PairCount
```

**图表来源**
- [keyfreq.el:1716-1779](file://keyfreq.el#L1716-L1779)

### 必须遵守的约定

| 约定 | 原因 | 违反后果 |
|---|---|---|
| 不要用位置硬编码键顺序 | 序列化顺序可能随未来优化变化 | 换语言或升级后静默错位 |
| 不要假设 `frequencies` 每个模式长度相同 | 是稀疏压缩表示 | 按固定行宽读取会越界 |
| 不要假设 `commands` 有序 | 取决于哈希表迭代 | 预分配数组大小出错 |
| 不要在 JSON 中使用 `keyfreq-table-load` 以外的合并策略 | 它会叠加同键条目 | 重复累计导致总数翻倍 |
| 写入前先校验文件是否被另一个 Emacs 占用 | 模块使用了锁文件 | 并发写会丢增量 |
| 对旧 JSON 只读取已知字段 | 未来可能扩展 | 未定义字段造成断言失败 |

### 时间粒度的选择

`keyfreq-json` 输出的是合并后的累计视图，不包含日期信息。如果你需要“昨天 vs 今天”的对比，应当直接读取 `keyfreq-file` 所在目录下的日归档，而不是把 `keyfreq-json` 的结果当成时间序列。每个日归档都是一份完整的 Elisp S 表达式列表，可以用 `keyfreq--read-log-entries` 的思想重新聚合：

- 外层是 `(list-of-entry ...)`；
- 每项外层是 `(cons (cons major-mode command) integer-count)`；
- 聚合时对相同 `car` 的项求和。

这样既能保持 diff 友好，又能让每日粒度参与任意 window 的滑动统计。

### 文本视图不能直接 `csvcut` 的理由

`keyfreq-format-list` 使用 `%7d  %6.2f%%  %-N s` 风格格式化，N 随最长命令名变化。这意味着：

- 第二列是百分比，不是纯数字，需要用浮点解析；
- 第三列的命令名中可能含有冒号、点号、连字符等字符，但不能被分割符吞掉，因为它是靠空格占位而非定长字段对齐；
- 第四列是 `keyfreq-where-is` 的输出，可能含有逗号，所以**绝不能以逗号作为列边界**。

如果要喂给 CSV 管线，请优先选 JSON 路径；如果只能拿文本，请以“先读次数，再按剩余字符串右端截断 N 个字符作为命令，再处理快捷键”的方式解析。

[本节为通用导入指导，部分规则来自 JSON 编码器实现]

## 故障排查指南

### 常见问题与定位方法

| 现象 | 可能原因 | 处理方法 |
|---|---|---|
| `*frequencies*` 里百分比合计不到 100% | 只看单个模式的子视图，百分比是对该模式累计值归一化 | 切换到全量视图验证 |
| 高频命令快捷键列为空 | 该命令未被 `global-map` 绑定（常见于 `self-insert-command`） | 检查是否期望它是真实命令 |
| `keyfreq-json` 覆盖已有文件 | 交互模式默认会要求确认 | 去掉 prefix argument 或直接调用不传 `confirm` |
| 文件被锁定无法排序 | 另一个 Emacs 正在持有 `keyfreq-file-lock` | 等待对方退出或使用 `keyfreq-file-is-unlocked` 检测 |
| 下游读到乱码 | 统计文件编码被强制设置 | 恢复 `keyfreq-coding-system` 为 `nil`，让读取时探测原有编码 |
| 排序后下次保存又变回原顺序 | 写入时使用 `no-sort` 分支保留了原始逆序 | 仅把 `keyfreq-sort-file` 当作一次性规范化 |
| JSON 里没有某命令 | 该命令从未出现在任何模式的键表中 | 正常现象，下游需用 `commands` 重建完整字典 |

### `keyfreq-sort-file` 的作用与限制

`keyfreq-sort-file` 是一次性整理工具，它会：

1. 检查 `keyfreq-file` 是否存在；
2. 取得文件锁；
3. 把整份 S 表达式读进临时缓冲；
4. 校验头部必须是列表且后面没有意外剩余数据；
5. 对元素排序后重写文件。

它的设计目标是让后续每次“原地补丁”计数器时产生的差异最小、行对齐最好，从而让版本管理历史更易读。正因为排序会改变文件顺序，**不应在自动化流水线中无条件每次运行**，否则会抹掉变更的语义。

此外，它只处理统计文件的条目层；记录的按键侧文件需要通过独立的日志归档机制维护。两者不在同一个文件里，所以排序后二者的相对顺序不会产生跨文件冲突。

**章节来源**
- [keyfreq.el:2230-2260](file://keyfreq.el#L2230-L2260)

### 并发与锁

统计文件通过 `~/.emacs.keyfreq.lock` 做轻量互斥。`keyfreq-file-is-unlocked` 会在发现锁对应的进程已结束的情况下去除陈旧锁，避免死锁。任何写操作都应走 `keyfreq--with-file-lock` 包装，它会在无锁时取得独占权，并在异常返回路径释放，防止 Emacs 崩溃留下僵死锁。

`keyfreq-reset` 也走同样的锁路径，但删除范围更大：清空内存表、`keyfreq-key-table`、统计文件、按键侧文件和日归档目录，同时重置 rollup 脏标记。

**章节来源**
- [keyfreq.el:2230-2260](file://keyfreq.el#L2230-L2260)

## 结论

`keyfreq-show` 与 `keyfreq-json` 代表了同一套统计数据的两种出口：前者面向人，用 `*frequencies*` 缓冲给出按次数降序、带百分比与快捷键定位的文本表；后者面向机器，用 `format` / `commands` / `frequencies` 三段结构提供可索引、可扩展的紧凑编码。

两条路径共享 `copy-hash-table + table-load` 的合并策略，因此只要没有落盘，内存增量都会出现在导出结果中。差异集中在三个地方：

- **筛选语义**：`keyfreq-show` 支持按 major mode 切片，不支持时间 period；时间周期是 HTML 热力图的路径。
- **输出形态**：文本是定宽占位的易读行，JSON 是稀疏矩阵，不能按固定宽度解析。
- **契约边界**：JSON 的键名集合是可变的向前扩展面，键顺序、命令顺序、模式顺序都不是稳定承诺。

实践上的最佳组合是：`keyfreq-json` 作为数据管道接口，`keyfreq-sort-file` 在归档入库前做一次确定性规范化，`keyfreq-where-is` 作为补充列帮助诊断未绑定的高频项。需要周期化分析时，直接从统计目录中的日归档派生，而不是从单次 JSON 里推断时间关系。

[本节为总结，不引入新的源码引用]