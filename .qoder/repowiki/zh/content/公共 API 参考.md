# 公共 API 参考

<cite>
**本文档引用的文件**
- [keyfreq.el](file://keyfreq.el)
- [README.md](file://README.md)
</cite>

## 目录

1. [简介](#简介)
2. [项目结构](#项目结构)
3. [核心组件概览](#核心组件概览)
4. [架构总览](#架构总览)
5. [公开接口详解](#公开接口详解)
6. [依赖关系分析](#依赖关系分析)
7. [性能考虑](#性能考虑)
8. [故障排查指南](#故障排查指南)
9. [结论](#结论)

## 简介

`keyfreq` 记录 Emacs 中每个命令、每种主模式的调用次数，并把统计结果持久化到磁盘。它提供两类入口：

- **次要模式开关**：`keyfreq-mode` 负责挂接命令钩子并计数；`keyfreq-autosave-mode` 负责按时间或 Emacs 退出时自动落盘。
- **用户命令**：其他函数以 `M-x` 或通过程序调用，用于展示统计、生成报告、保存、重建归档、压缩归档、重置数据、排序文件和查询绑定。

需要特别区分的行为如下：

| 行为分类 | 代表函数 | 说明 |
|---|---|---|
| 次要模式开关 | `keyfreq-mode`、`keyfreq-autosave-mode` | 切换后通过 `*global-minor-modes*` 状态可见，不产生独立缓冲区。 |
| 即时执行命令 | `keyfreq-show`、`keyfreq-html-v2`、`keyfreq-json`、`keyfreq-save-now`、`keyfreq-rebuild-rollup`、`keyfreq-compact-archives`、`keyfreq-reset`、`keyfreq-sort-file` | 每次调用都立即完成一次工作单元。 |
| 纯计算函数 | `keyfreq-list`、`keyfreq-format-list`、`keyfreq-where-is` | 从参数和内存表读取数据，不直接读写文件。 |
| 会读写的磁盘操作 | 所有保存、重建、压缩、重置、排序及 HTML/JSON 导出函数 | 涉及主统计表、密钥侧文件、每日归档、月度归档、年度归档以及最终报告文件。 |

[本节为整体概念说明，未直接分析具体代码段]

## 项目结构

仓库根目录只包含一个主实现包和一个自述文件：

| 路径 | 用途 |
|---|---|
| `keyfreq.el` | 全部 Elisp 逻辑、自定义变量、外部公共接口与内部存档辅助函数。 |
| `README.md` | 使用方式、报告机制、键盘热力图和归档语义说明。 |
| `assets/` | README 中的示例图片资源。 |
| `script.js` | 报告中的交互脚本，由 `keyfreq-html-v2` 内联。 |
| `style.css` | 报告样式，由 `keyfreq-html-v2` 内联。 |
| `test/keyfreq-tests.el` | 主统计表相关测试。 |
| `test/keyfreq-html-tests.el` | 报告相关测试。 |

```mermaid
graph TB
    User["用户与 Emacs 进程"] --> Keyfreq["keyfreq 主包"]
    Keyfreq --> MinorMode["次要模式<br/>keyfreq-mode"]
    Keyfreq --> AutoSave["自动保存模式<br/>keyfreq-autosave-mode"]
    Keyfreq --> Commands["用户级命令"]
    Commands --> Show["keyfreq-show"]
    Commands --> Html["keyfreq-html-v2"]
    Commands --> Json["keyfreq-json"]
    Commands --> Save["keyfreq-save-now"]
    Commands --> Rebuild["keyfreq-rebuild-rollup"]
    Commands --> Compact["keyfreq-compact-archives"]
    Commands --> Reset["keyfreq-reset"]
    Commands --> Sort["keyfreq-sort-file"]
    Show --> DataLayer["内存统计表"]
    Html --> DataLayer
    Json --> DataLayer
    Save --> Persist["文件系统层"]
    Rebuild --> Persist
    Compact --> Persist
    Reset --> Persist
    Sort --> Persist
    Persist --> Rollup["滚动汇总表<br/>keyfreq-file"]
    Persist --> DayArchives["每日归档"]
    Persist --> MonthArchives["月度归档"]
    Persist --> YearArchives["年度归档"]
    Persist --> KeyFile["按键侧文件<br/>.keys"]
```

**图表来源**
- [keyfreq.el:201-206](file://keyfreq.el#L201-L206)
- [keyfreq.el:2138-2197](file://keyfreq.el#L2138-L2197)
- [keyfreq.el:1001-1058](file://keyfreq.el#L1001-L1058)

**章节来源**
- [keyfreq.el:1-33](file://keyfreq.el#L1-L33)
- [README.md:1-20](file://README.md#L1-L20)

## 核心组件概览

公共接口围绕五个层次组织：

1. **事件采集层**：次要模式在 `pre-command-hook` 中把 `(major-mode . command)` 写入 `keyfreq-table`。
2. **按键侧表层**：可选地以 `(major-mode command keys)` 三键元组记录实际按下键，默认写入 `<keyfreq-file>.keys`。
3. **归档层**：每日归档、按月归约、按年归约，构成不同时间粒度的数据来源。
4. **持久化层**：增量原地合并失败时回退为完整重写，并维护锁文件和损坏备份。
5. **呈现层**：交互式文本列表、HTML 热力图报告和 JSON 矩阵输出。

| 组件 | 主要状态 | 是否磁盘 I/O |
|---|---|---|
| 命令统计表 `keyfreq-table` | 每命中一次加一，保存到成功前保留 | 否（读）或间接是（保存函数触发写） |
| 按键侧表 `keyfreq-key-table` | 每次命令调用最多追加一条记录 | 否（读）或间接是（保存函数触发写） |
| 锁定文件 `keyfreq-file-lock` | 写操作互斥 | 是 |
| 汇总表 `keyfreq-file` | 所有时间累计视图 | 是 |
| 密钥侧文件 | 所有时间累计或当日归档 | 是 |
| 每日/月/年归档 | 时间分段权威数据 | 是 |
| 报告文件 | HTML 或 JSON | 是 |

**章节来源**
- [keyfreq.el:201-206](file://keyfreq.el#L201-L206)
- [keyfreq.el:224-280](file://keyfreq.el#L224-L280)
- [keyfreq.el:318-347](file://keyfreq.el#L318-L347)
- [keyfreq.el:587-610](file://keyfreq.el#L587-L610)
- [keyfreq.el:1269-1325](file://keyfreq.el#L1269-L1325)

## 架构总览

下面流程图描述一次按键最终进入报告的五步管道：

```mermaid
flowchart TD
    Capture["捕获阶段<br/>pre-command-hook 与读取事件建议"] --> Delta["增量阶段<br/>主模式与命令的计数器"]
    Delta --> Flush{"到达保存条件吗"}
    Flush -->|"是"| Archive["写入阶段<br/>每日归档、密钥侧文件与汇总"]
    Archive --> LockCheck{"锁可用吗"}
    LockCheck -->|"是"| Merge["原址合并或完整重写"]
    LockCheck -->|"否"| Wait["等待最多 keyfreq-lock-retries 次"]
    Wait --> SaveNow["必须保存时继续重试"]
    Merge --> CompactCheck{"配置了归档保留策略吗"}
    CompactCheck -->|"是"| Compact["压缩旧日为月、旧月为年"]
    CompactCheck -->|"否"| ReadBack["读取阶段"]
    Compact --> ReadBack
    ReadBack --> Report["显示阶段<br/>show、html-v2 与 json"]
```

**图表来源**
- [keyfreq.el:318-347](file://keyfreq.el#L318-L347)
- [keyfreq.el:1760-1879](file://keyfreq.el#L1760-L1879)
- [keyfreq.el:2077-2197](file://keyfreq.el#L2077-L2197)

## 公开接口详解

### `keyfreq-mode`

**函数签名**

```elisp
(define-minor-mode keyfreq-mode &rest ARGS)
```

**参数与默认值**

这是 Emacs 提供的次要模式宏生成的交互函数，没有面向用户的显式参数。其行为由以下组配置控制：

| 配置项 | 默认值 | 作用 |
|---|---|---|
| `keyfreq-record-prompts` | `t` | 是否记录提示符读取的按键。 |
| `keyfreq-excluded-regexp` | `()` | 按正则排除的命令名。 |
| `keyfreq-coding-system` | `nil` | 读写统计文件的编码。 |

**返回值与副作用**

- 参数非 `nil`：向 `pre-command-hook` 注册 `keyfreq-pre-command-hook`；当开启提示符记录时启用对 `read-event`、`read-char`、`read-key` 的建议。
- 参数为 `nil`：移除同一个钩子并关闭提示符建议。

这是纯粹的次要模式开关，不会立即读写主统计表以外的文件。

**典型调用**

```elisp
(keyfreq-mode 1)
```

**相关配置与配套命令**

- 查看统计：`keyfreq-show`。
- 自动持久化：`keyfreq-autosave-mode`。
- 排除命令：修改 `keyfreq-excluded-commands` 或 `keyfreq-excluded-regexp`。
- 提示符记录伪命令：`keyfreq-prompt`。

```mermaid
sequenceDiagram
    participant User as "用户"
    participant Mode as "keyfreq-mode"
    participant Hook as "pre-command-hook"
    participant Counter as "keyfreq--count-command"
    User->>Mode: 启用或禁用 keyfreq-mode
    Mode->>Hook: 注册或移除回调
    Note over Hook: 后续每次 Emacs 命令循环前触发
    Hook->>Counter: 增加 (major-mode . command) 计数器
    Counter-->>Hook: 更新 keyfreq-table
```

**图表来源**
- [keyfreq.el:201-206](file://keyfreq.el#L201-L206)
- [keyfreq.el:318-347](file://keyfreq.el#L318-L347)

**章节来源**
- [keyfreq.el:201-206](file://keyfreq.el#L201-L206)
- [keyfreq.el:318-347](file://keyfreq.el#L318-L347)
- [keyfreq.el:349-384](file://keyfreq.el#L349-L384)

---

### `keyfreq-autosave-mode`

**函数签名**

```elisp
(define-minor-mode keyfreq-autosave-mode &rest ARGS)
```

**参数与默认值**

没有面向用户的显式参数。由下列配置控制周期：

| 配置项 | 默认值 | 作用 |
|---|---|---|
| `keyfreq-autosave-timeout` | `600` | 秒为单位的下一次自动保存间隔。 |
| `keyfreq-lock-retries` | `50` | 强制保存时最多等待锁释放的次数。 |

**返回值与副作用**

- 启用：创建定时器反复调用 `keyfreq-autosave--do`；同时向 `kill-emacs-hook` 注册 `keyfreq-mustsave--do`。
- 禁用：取消既有定时器，并从退出钩子删除自身。
- 定时器到期和 Emacs 退出都会调用 `keyfreq-table-save`，因此最终可能触发锁等待、日归档、密钥侧文件、汇总文件和压缩过程。

这是一个周期性次要模式开关，但它的副作用通过 `keyfreq-table-save` 间接落地到磁盘。

**典型调用**

```elisp
(keyfreq-autosave-mode 1)
(setq keyfreq-autosave-timeout 300)
```

**相关配置与配套命令**

- 立即触发一次强制保存：`keyfreq-save-now`。
- 覆盖超时值后立即重新启用该次要模式才会生效。
- 查看统计数据：`keyfreq-show`。

**章节来源**
- [keyfreq.el:2138-2197](file://keyfreq.el#L2138-L2197)
- [keyfreq.el:2199-2209](file://keyfreq.el#L2199-L2209)
- [keyfreq.el:2077-2136](file://keyfreq.el#L2077-L2136)

---

### `keyfreq-show`

**函数签名**

```elisp
(defun keyfreq-show (&optional major-mode-symbol)
  ;; interactive body 接收 M-arg，取当前缓冲的主模式符号
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `major-mode-symbol` | 主模式符号 | `nil` | 仅显示该主模式。 |
| 通用参数前缀 | 数值 | `nil` | 若提供，则用当前缓冲的 `major-mode` 作为主模式。 |

**返回值与副作用**

- 不返回用户级值。
- 复制内存中的 `keyfreq-table`。
- 加载 `keyfreq-file` 中的数据并叠加到副本。
- 可选择过滤出单一主模式。
- 通过 `keyfreq-list` 统计总数并排序。
- 通过 `keyfreq-format-list t` 生成带百分比的字符串。
- 将标题和表格放入 `keyfreq-buffer` 指定的缓冲区。

它是即时执行命令，但不直接改写磁盘；它读取主统计表和汇总文件，再打印到缓冲区。

**典型调用**

```elisp
(keyfreq-show 'org-mode)
(keyfreq-show)
```

**相关配置与配套命令**

- 显示缓冲区名称：`keyfreq-buffer`。
- 格式化列表：`keyfreq-format-list`。
- 转换为列表：`keyfreq-list`。
- 显示快捷键：`keyfreq-where-is`。

```mermaid
flowchart TD
    Start(["调用 keyfreq-show"]) --> Copy["复制 keyfreq-table"]
    Copy --> Load["加载 keyfreq-file 并叠加"]
    Load --> Filter{"指定主模式吗"}
    Filter -->|"是"| ByMode["keyfreq-filter-major-mode"]
    Filter -->|"否"| AllModes["keyfreq-groups-major-modes"]
    ByMode --> List["keyfreq-list 统计并排序"]
    AllModes --> List
    List --> Format["keyfreq-format-list"]
    Format --> Display["显示到 keyfreq-buffer"]
    Display --> End(["结束"])
```

**图表来源**
- [keyfreq.el:587-610](file://keyfreq.el#L587-L610)

**章节来源**
- [keyfreq.el:446-586](file://keyfreq.el#L446-L586)
- [keyfreq.el:587-610](file://keyfreq.el#L587-L610)
- [keyfreq.el:477-514](file://keyfreq.el#L477-L514)
- [keyfreq.el:516-565](file://keyfreq.el#L516-L565)

---

### `keyfreq-html-v2`

**函数签名**

```elisp
(defun keyfreq-html-v2 (&optional filename open)
  ;; interactive body 支持前缀参数选择文件名
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `filename` | 文件或 `nil` | 自动生成临时 HTML 文件 | 非空时使用该绝对或相对路径。 |
| `open` | 布尔或交互 `t` | 交互时为 `t` | 生成后调用 `browse-url`。 |

**返回值与副作用**

- 返回值是被写入的报告文件绝对路径。
- 复制 `keyfreq-table`，并叠加 `keyfreq-file`。
- 收集每个主模式的汇总和命令列表。
- 读取已记录的按键侧信息，并为每一模式/command 解析绑定。
- 构建“全部时间、今天、最近 7 天、最近 30 天”以及可能的历史年份快照。
- 内联 `style.css` 与 `script.js`，生成单文件 HTML。
- 替换上一次的临时报告，避免缓存膨胀。
- 如 `open` 为真，打开浏览器；否则仅写入文件。

它会大量读取归档和按键侧文件，并在最后写入报告文件；但它不会在此过程中改写统计归档。

**典型调用**

```elisp
(keyfreq-html-v2)
(keyfreq-html-v2 "/tmp/report.html")
```

**相关配置与配套命令**

- 嵌入资源目录：`keyfreq-folder`。
- 历史记录菜单：`keyfreq-html-history`。
- 每日归档目录：`keyfreq-daily-directory`。
- 旧版兼容命令：`keyfreq-html`。

```mermaid
sequenceDiagram
    participant Caller as "用户或程序"
    participant Html as "keyfreq-html-v2"
    participant Data as "keyfreq-table / keyfreq-file"
    participant Archival as "归档与密钥侧文件"
    participant Browser as "浏览器"
    Caller->>Html: 指定或省略文件名
    Html->>Data: 复制并叠加统计表
    Html->>Archival: 收集按键侧与日期快照
    Archival-->>Html: 模式、命令、行数据和键行数据
    Html->>Html: 渲染表、地图控件与 JSON 载荷
    Html->>Html: 内联 style.css 与 script.js
    Html-->>Caller: 返回报告文件路径
    alt open 为 true
      Html->>Browser: browse-url(报告文件)
    end
```

**图表来源**
- [keyfreq.el:1408-1536](file://keyfreq.el#L1408-L1536)
- [keyfreq.el:1538-1760](file://keyfreq.el#L1538-L1760)

**章节来源**
- [keyfreq.el:1408-1536](file://keyfreq.el#L1408-L1536)
- [keyfreq.el:1538-1760](file://keyfreq.el#L1538-L1760)
- [README.md:12-18](file://README.md#L12-L18)

---

### `keyfreq-json`

**函数签名**

```elisp
(defun keyfreq-json (filename &optional confirm)
  ;; interactive body 会根据 buffer-file-name 调整默认目录
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `filename` | 文件名 | 交互时提示输入 | 要写出的 JSON 文件路径。 |
| `confirm` | 布尔 | 非前缀时求值为 `not current-prefix-arg` | 存在同名文件时请求确认。 |

**返回值与副作用**

- 无显式返回值；交互式时只写文件并可能报错。
- 要求已存在的同名文件时可取消。
- 复制 `keyfreq-table`，并叠加 `keyfreq-file`。
- 使用 `keyfreq-json-encode` 生成格式编号、命令索引与频率矩阵。
- 通过 `with-temp-file` 写出 UTF-8 字节序列。

它是即时执行命令，并且一定会尝试写入文件。

**典型调用**

```elisp
(keyfreq-json "keyfreq.json")
```

**相关配置与配套命令**

- 底层编码器：`keyfreq-json-encode`。
- 分组命令：`keyfreq-groups-major-modes`。
- 主模式过滤：`keyfreq-filter-major-mode`。
- 格式化函数：`keyfreq-format-list`。

**章节来源**
- [keyfreq.el:1762-1879](file://keyfreq.el#L1762-L1879)

---

### `keyfreq-save-now`

**函数签名**

```elisp
(defun keyfreq-save-now ()
  ;; interactive
```

**参数与默认值**

没有参数。

**返回值与副作用**

- 无显式返回值。
- 调用 `keyfreq-mustsave--do`，即 `keyfreq-table-save keyfreq-table t`。
- 如果锁被占用，最多等待 `keyfreq-lock-retries` 个 0.1 秒间隔。
- 超时时把新计数留在内存中，并提示消息。
- 成功后显示保存到的 `keyfreq-file`。

它是强制保存命令；即使当前没有新的增量，也不会因重复保存而破坏数据。

**典型调用**

```elisp
(keyfreq-save-now)
```

**相关配置与配套命令**

- 超时重试次数：`keyfreq-lock-retries`。
- 定时保存：`keyfreq-autosave-mode`。
- 底层保存器：`keyfreq-table-save`。

**章节来源**
- [keyfreq.el:2199-2209](file://keyfreq.el#L2199-L2209)
- [keyfreq.el:2077-2136](file://keyfreq.el#L2077-L2136)

---

### `keyfreq-rebuild-rollup`

**函数签名**

```elisi
(defun keyfreq-rebuild-rollup ()
  ;; interactive
```

**参数与默认值**

没有参数。

**返回值与副作用**

- 无显式返回值，但在完成后显示写入的文件名与归档数量。
- 获取 `keyfreq--daily-dir`；不存在时报错。
- 先恢复上一次中断的压缩分阶段状态。
- 读取 `.baseline.log` 基线。
- 扫描每日、每月、每年归档。
- 把基线和全部归档中的 `(major-mode . command)` 计数器累加成一个新的汇总表。
- 覆写 `keyfreq-file`。
- 清除 `keyfreq--rollup-dirty` 标记。

它属于一次性归档修复命令，会在锁保护下读取和写入多个归档文件。

**典型调用**

```elisp
(keyfreq-rebuild-rollup)
```

**相关配置与配套命令**

- 归档目录：`keyfreq-daily-directory`。
- 基线文件：`keyfreq--daily-baseline`。
- 归档压缩：`keyfreq-compact-archives`。
- 报告视图：`keyfreq-html-v2`。

```mermaid
flowchart TD
    Start(["调用 keyfreq-rebuild-rollup"]) --> CheckDir{"每日归档目录存在吗"}
    CheckDir -->|"否"| Error["报错并停止"]
    CheckDir -->|"是"| FinishCompact["恢复上一次压缩阶段"]
    FinishCompact --> Baseline["读取基线"]
    Baseline --> Scan["扫描日、月、年归档"]
    Scan --> Sum["逐项累加计数器"]
    Sum --> Write["覆写 keyfreq-file"]
    Write --> ClearDirty["清除 rollup 脏标记"]
    ClearDirty --> Done(["完成"])
    Error --> Done
```

**图表来源**
- [keyfreq.el:1059-1095](file://keyfreq.el#L1059-L1095)

**章节来源**
- [keyfreq.el:1059-1095](file://keyfreq.el#L1059-L1095)

---

### `keyfreq-compact-archives`

**函数签名**

```elisp
(defun keyfreq-compact-archives (&optional days months)
  ;; interactive body 支持 prefix-arg 覆盖 days
```

**参数与默认值**

| 参数 | 来源 | 默认值 | 含义 |
|---|---|---|---|
| `days` | 交互前缀、`keyfreq-daily-retention` 或交互式询问 | 至少为 30 | 超过此天数的每日归档将被折叠为月度归档。 |
| `months` | 调用位置 | `keyfreq-monthly-retention` 或 `nil` | 超过此月数的月度归档将被折叠为年度归档。 |

**返回值与副作用**

- 无显式返回值。
- 调用内部锁保护函数进行移动和提交。
- 日志消息报告移动天数、写入的月数与年数。
- 每日归档先折成月度，再折成年度。
- 旧归档对应的键文件一起处理，保证计数视图与按键视图一致。
- 每天只压缩一次，失败也不阻塞下次保存。

**典型调用**

```elisp
(keyfreq-compact-archives 90)
(keyfreq-compact-archives 90 12)
```

**相关配置与配套命令**

- 每日保留：`keyfreq-daily-retention`。
- 月度保留：`keyfreq-monthly-retention`。
- 重建汇总表：`keyfreq-rebuild-rollup`。
- 基础校验：`keyfreq--compact-days` 拒绝小于 30 天的保留值。

**章节来源**
- [keyfreq.el:1096-1125](file://keyfreq.el#L1096-L1125)
- [keyfreq.el:1126-1165](file://keyfreq.el#L1126-L1165)
- [keyfreq.el:1166-1226](file://keyfreq.el#L1166-L1226)

---

### `keyfreq-reset`

**函数签名**

```elisp
(defun keyfreq-reset ()
  ;; interactive
```

**参数与默认值**

没有参数。

**返回值与副作用**

- 无显式返回值。
- 先用 `yes-or-no-p` 请求危险确认。
- 检查锁状态；若被其他 Emacs 进程持有，不删除任何内容。
- 获得锁后再清除：
  - 内存命令统计表。
  - 内存按键侧表。
  - 主统计表文件。
  - 按键侧文件。
  - 每日归档目录及其基线。
- 保留 `.corrupt-*` 备份文件。
- 清理 rollup 脏标记。
- 始终释放锁。

这是最危险的磁盘写入命令之一。

**典型调用**

```elisp
(keyfreq-reset)
```

**相关配置与配套命令**

- 锁定文件：`keyfreq-file-lock`。
- 锁定探测：`keyfreq-file-owner`。
- 锁定申请：`keyfreq-file-claim-lock`。
- 锁定释放：`keyfreq-file-release-lock`。

```mermaid
flowchart TD
    Start(["调用 keyfreq-reset"]) --> Confirm{"用户确认删除吗"}
    Confirm -->|"否"| Exit(["结束"])
    Confirm -->|"是"| Locked{"另一个 Emacs 有锁吗"}
    Locked -->|"是"| Warn["提示锁定并结束"]
    Locked -->|"否"| Claim["申请锁"]
    Claim --> Owner{"锁属于本进程吗"}
    Owner -->|"否"| WarnLock["提示锁定失败并结束"]
    Owner -->|"是"| Clear["清空两个内存表"]
    Clear --> RemoveStats["删除主统计表"]
    RemoveStats --> RemoveKeys["删除密钥侧文件"]
    RemoveKeys --> RemoveDaily["删除每日归档目录"]
    RemoveDaily --> Release["释放锁"]
    Release --> Exit
```

**图表来源**
- [keyfreq.el:1881-1915](file://keyfreq.el#L1881-L1915)
- [keyfreq.el:1917-1943](file://keyfreq.el#L1917-L1943)
- [keyfreq.el:1945-1958](file://keyfreq.el#L1945-L1958)

**章节来源**
- [keyfreq.el:1881-1915](file://keyfreq.el#L1881-L1915)
- [keyfreq.el:1917-1958](file://keyfreq.el#L1917-L1958)

---

### `keyfreq-sort-file`

**函数签名**

```elisp
(defun keyfreq-sort-file (&optional filename)
  ;; interactive
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `filename` | 文件路径 | `keyfreq-file` | 被排序的统计文件。 |

**返回值与副作用**

- 无显式返回值。
- 在文件锁保护下运行。
- 文件不存在时报错。
- 读取文件并解析为外层 list；多出一个 sexp 表示尾随非法数据时报错。
- 把条目按 `prin1-to-string` 字符串顺序排序。
- 每个条目写一行，并用 `keyfreq--write-file` 原子替换文件。
- 显示已排序条目数量和目标文件。

它用于规范化已有统计文件，使未来的原地增量更新只产生最小 diff。

**典型调用**

```elisp
(keyfreq-sort-file)
```

**相关配置与配套命令**

- 编码检测：`keyfreq--file-coding-system`。
- 原子写：`keyfreq--write-file`。
- 增量保存：`keyfreq--merge-in-place`。

**章节来源**
- [keyfreq.el:2211-2274](file://keyfreq.el#L2211-L2274)

---

### `keyfreq-list`

**函数签名**

```elisp
(defun keyfreq-list (table &optional reverse limit)
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `table` | 哈希表 | 必填 | 形如 `(major-mode . command) -> count`。 |
| `reverse` | 布尔、`'no-sort` | `nil` | `nil`：按降序排列；`t`：按升序排列；`'no-sort`：不排序。 |
| `limit` | 数字 | `nil` | 正数只保留大于该值的项；负数只保留小于绝对值的项；零等价于保留全部；非数字也等价于保留全部。 |

**返回值**

返回一个 cons：

- car 为所有计数的总和。
- cdr 为 `(command . count)` 列表。

它不从磁盘读取，只是遍历给定哈希表。

**副作用**

无磁盘副作用；会为排序分配新列表，但不应视为对外部状态的改变。

**典型调用**

```elisp
(car (keyfreq-list table))
(cdr (keyfreq-list table nil 10))
```

**相关配置与配套命令**

- HTML 表格：`keyfreq-format-list`。
- 主模式聚合：`keyfreq-groups-major-modes`。
- 主模式过滤：`keyfreq-filter-major-mode`。

**章节来源**
- [keyfreq.el:477-514](file://keyfreq.el#L477-L514)

---

### `keyfreq-format-list`

**函数签名**

```elisp
(defun keyfreq-format-list (list &optional func)
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `list` | `keyfreq-list` 的返回值 | 必填 | 包含总和与条目列表。 |
| `func` | 函数、布尔或原始标记 | `nil` | 决定每行格式。 |

`func` 的含义：

| `func` 取值 | 结果列 |
|---|---|
| `nil` | 次数与命令。 |
| `t` | 次数、百分比、命令，并附加 `keyfreq-where-is` 的结果。 |
| `'raw` | 次数与命令之间只有一个空格。 |
| 自定义函数 | 每次收到三次参数：次数、百分比、命令，应返回一行字符串。 |

**返回值**

连接后的整段字符串。

**副作用**

无磁盘副作用。它会在 `func` 为 `t` 时调用 `keyfreq-where-is`，但该调用本身不写文件。

**典型调用**

```elisp
(keyfreq-format-list list t)
(keyfreq-format-list list '(lambda (count perc cmd) (format "%s %s\n" count cmd)))
```

**相关配置与配套命令**

- 列表转换：`keyfreq-list`。
- 快捷键查找：`keyfreq-where-is`。

**章节来源**
- [keyfreq.el:516-565](file://keyfreq.el#L516-L565)

---

### `keyfreq-where-is`

**函数签名**

```elisp
(defun keyfreq-where-is (command &optional keymaps)
```

**参数与默认值**

| 参数 | 类型 | 默认值 | 含义 |
|---|---|---|---|
| `command` | 命令符号 | 必填 | 需要查询绑定的命令。 |
| `keymaps` | keymap 或 keymap 列表 | `global-map` | Emacs 30 及以上，非 nil 的 `keymaps` 会同时搜索该 keymap 和全局 keymap。 |

**返回值**

使用 `, ` 拼接所有 `key-description` 结果的字符串。

**副作用**

无磁盘副作用。它是一个纯粹的查询函数。

**典型调用**

```elisp
(keyfreq-where-is 'next-line)
(keyfreq-where-is 'org-return (keyfreq--mode-keymap 'org-mode))
```

**相关配置与配套命令**

- 模式专属 keymap：`keyfreq--mode-keymap`。
- 模式 keymap 查找：`keyfreq--mode-keymaps`。
- HTML 中更严格的绑定筛选：`keyfreq--where-is-string`。

**章节来源**
- [keyfreq.el:567-585](file://keyfreq.el#L567-L585)

## 依赖关系分析

这些公开函数的依赖关系可以分为三个层面：

1. **用户命令层**：`keyfreq-show`、`keyfreq-html-v2`、`keyfreq-json`、`keyfreq-save-now`、`keyfreq-rebuild-rollup`、`keyfreq-compact-archives`、`keyfreq-reset`、`keyfreq-sort-file`。
2. **数据处理层**：`keyfreq-list`、`keyfreq-format-list`、`keyfreq-where-is`、`keyfreq-table-load`、`keyfreq-table-save`。
3. **归档与持久化层**：每日归档、月/年归档、基准线、滚动的汇总表、锁定文件、损坏备份和自动保存定时任务。

```mermaid
classDiagram
    class 用户命令 {
        +keyfreq_show()
        +keyfreq_html_v2()
        +keyfreq_json()
        +keyfreq_save_now()
        +keyfreq_rebuild_rollup()
        +keyfreq_compact_archives()
        +keyfreq_reset()
        +keyfreq_sort_file()
    }

    class 数据处理 {
        +keyfreq_list(table)
        +keyfreq_format_list(list, func)
        +keyfreq_where_is(command, keymaps)
        +keyfreq_table_load(table)
        +keyfreq_table_save(table, mustsave)
    }

    class 归档管理 {
        +keyfreq_daily_archive()
        +keyfreq_monthly_retention
        +keyfreq_year_archive()
        +keyfreq_baseline()
    }

    class 持久化 {
        +keyfreq_file_lock
        +keyfreq_backup_file()
        +keyfreq_write_file()
    }

    用户命令 --> 数据处理 : "调用"
    用户命令 --> 归档管理 : "读取或重写"
    数据处理 --> 归档管理 : "装载或保存"
    归档管理 --> 持久化 : "原子写入"
```

**图表来源**
- [keyfreq.el:587-610](file://keyfreq.el#L587-L610)
- [keyfreq.el:1059-1095](file://keyfreq.el#L1059-L1095)
- [keyfreq.el:1762-1879](file://keyfreq.el#L1762-L1879)
- [keyfreq.el:2211-2274](file://keyfreq.el#L2211-L2274)

**章节来源**
- [keyfreq.el:1059-1095](file://keyfreq.el#L1059-L1095)
- [keyfreq.el:1881-1915](file://keyfreq.el#L1881-L1915)
- [keyfreq.el:2077-2136](file://keyfreq.el#L2077-L2136)

## 性能考虑

| 场景 | 关键特征 | 优化建议 |
|---|---|---|
| 实时计数 | 每次命令循环前做一次哈希查找和计数。 | 使用 `keyfreq-excluded-regexp` 减少无关命令；必要时把伪命令加入 `keyfreq-excluded-commands`。 |
| 自动保存 | 每 `keyfreq-autosave-timeout` 秒轮询，Emacs 退出时强制保存。 | 大会话可增大超时值；频繁保存会产生锁竞争。 |
| 锁竞争 | `keyfreq-save-now` 最多等待 `keyfreq-lock-retries` × 0.1 秒。 | 不要在同一目录下同时编辑同一份统计文件；保持 Emacs 实例间隔离。 |
| 原地合并 | 只要文件格式完整，只重写变更行的计数器或追加新行。 | 先运行 `keyfreq-sort-file`，让未来增量产生稳定 diff。 |
| 完整重写 | 文件格式损坏或 `keyfreq-incremental-save` 关闭时重建整个列表。 | 正常情况很少发生；频繁出现时应检查文件完整性。 |
| 归档读取 | HTML 和 JSON 报告可能扫描全部日/月/年归档。 | 合理设置 `keyfreq-daily-retention` 和 `keyfreq-monthly-retention`；定期运行 `keyfreq-compact-archives`。 |
| 报告生成 | `keyfreq-html-v2` 会把 CSS 和 JS 内联进单个文件。 | 首次生成较慢；后续可以重用上一次临时文件，除非显式指定 `filename`。 |

[本节为通用性能指导，无需定位具体代码行]

## 故障排查指南

### 保存被另一个 Emacs 锁定

现象：`keyfreq-save-now` 或自动保存等待后提示统计仍处于内存中。

处理方式：

1. 检查 `keyfreq-file-lock` 是否由其他进程持有。
2. 若该进程已经消失，`keyfreq-file-is-unlocked` 会自动删除残留锁。
3. 手动干预时可使用 `keyfreq-reset` 再次确认，但不要忽略锁定检查。

**章节来源**
- [keyfreq.el:1917-1958](file://keyfreq.el#L1917-L1958)
- [keyfreq.el:2077-2136](file://keyfreq.el#L2077-L2136)

### 统计文件损坏

现象：加载或原地合并时报错，并提示已创建损坏备份。

处理方式：

1. 查看 `keyfreq--corrupt-backup` 指向的 `keyfreq-file.corrupt-时间戳` 文件。
2. 已解析的条目会被安全合并。
3. 若汇总结果异常，使用 `keyfreq-rebuild-rollup` 从归档重建汇总表。
4. 归档目录缺失时会报“无每日归档”。

**章节来源**
- [keyfreq.el:2276-2399](file://keyfreq.el#L2276-L2399)
- [keyfreq.el:1059-1095](file://keyfreq.el#L1059-L1095)

### 归档保留值太小

现象：`keyfreq-compact-archives` 报告拒绝小于 30 天的保留值。

处理方式：

- “最近 30 天”视图依赖每日归档，因此不能把 `keyfreq-daily-retention` 设为小于 30 的值。
- 想减少文件数量，应优先通过月度和年度压缩降低旧数据粒度。

**章节来源**
- [keyfreq.el:1126-1133](file://keyfreq.el#L1126-L1133)
- [keyfreq.el:1166-1182](file://keyfreq.el#L1166-L1182)

### HTML 报告缺少资源

现象：生成报告时报无法找到 `script.js` 或 `style.css`。

处理方式：

- 确认 `keyfreq-folder` 指向包含这两个资源的目录。
- 确认 Emacs 可以从 `locate-library "keyfreq"` 定位到安装包。
- 报告文件本身是独立的；问题通常发生在 Elisp 内联资源阶段。

**章节来源**
- [keyfreq.el:1350-1368](file://keyfreq.el#L1350-L1368)

### 重置后仍能看到历史

现象：调用 `keyfreq-reset` 后统计数据仍然存在。

原因与处理：

- 文件仍然被其他 Emacs 进程锁定，此时函数只提示而不删除。
- 确认锁由自身拥有后可重新运行。
- 注意 `.corrupt-*` 备份不会被自动删除。

**章节来源**
- [keyfreq.el:1881-1915](file://keyfreq.el#L1881-L1915)

## 结论

`keyfreq` 的外部契约清晰地区分了三类职责：

- **`keyfreq-mode` 和 `keyfreq-autosave-mode`** 是无显式参数的次要模式开关，分别负责任务采集和周期保存生命周期。
- **`keyfreq-show`、`keyfreq-html-v2`、`keyfreq-json`、`keyfreq-save-now`、`keyfreq-rebuild-rollup`、`keyfreq-compact-archives`、`keyfreq-reset`、`keyfreq-sort-file`** 是即时执行命令；除列表和格式化函数外，它们多数会读取统计文件，部分还会写入统计归档、密钥侧文件、报告文件或归档目录。
- **`keyfreq-list`、`keyfreq-format-list` 和 `keyfreq-where-is`** 是不写盘的纯数据与 UI 辅助函数，适合被其他函数复用。

数据流的核心约定是：**每日、每月和每年的归档是权威分段数据，`keyfreq-file` 是可以通过归档重建的时间全量表**。这个设计让报告可以同时提供“全部时间”“今天”“最近七天”“最近三十天”和历史年份，也让压缩可以在不丢失计数的情况下降低历史分辨率。使用时应优先通过 `keyfreq-rebuild-rollup` 修正汇总表，并通过 `keyfreq-compact-archives` 维持归档规模；需要最小 diff 的场景则先运行 `keyfreq-sort-file`。

[本节总结全文，未直接分析具体代码片段]