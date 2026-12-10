# TLA+ 与形式化验证

<cite>
**本文引用的文件**
- [verify/README.md](file://verify/README.md)
- [verify/run-tlc.sh](file://verify/run-tlc.sh)
- [verify/run-checks.sh](file://verify/run-checks.sh)
- [verify/tla/KeyfreqCapture.tla](file://verify/tla/KeyfreqCapture.tla)
- [verify/tla/KeyfreqStore.tla](file://verify/tla/KeyfreqStore.tla)
- [verify/tla/KeyfreqCompact.tla](file://verify/tla/KeyfreqCompact.tla)
- [verify/tla/KeyfreqLock.tla](file://verify/tla/KeyfreqLock.tla)
- [verify/tla/KeyfreqCapture.cfg](file://verify/tla/KeyfreqCapture.cfg)
- [verify/tla/KeyfreqCapture-bug-guard.cfg](file://verify/tla/KeyfreqCapture-bug-guard.cfg)
- [verify/tla/KeyfreqCapture-bug-mode.cfg](file://verify/tla/KeyfreqCapture-bug-mode.cfg)
- [verify/tla/KeyfreqStore.cfg](file://verify/tla/KeyfreqStore.cfg)
- [verify/tla/KeyfreqStore-bug.cfg](file://verify/tla/KeyfreqStore-bug.cfg)
- [verify/tla/KeyfreqCompact.cfg](file://verify/tla/KeyfreqCompact.cfg)
- [verify/tla/KeyfreqCompact-bug.cfg](file://verify/tla/KeyfreqCompact-bug.cfg)
- [verify/tla/KeyfreqLock.cfg](file://verify/tla/KeyfreqLock.cfg)
- [verify/tla/KeyfreqLock-bug.cfg](file://verify/tla/KeyfreqLock-bug.cfg)
- [verify/py/modelcheck.py](file://verify/py/modelcheck.py)
- [verify/py/check_anchors.py](file://verify/py/check_anchors.py)
- [docs/state-machines.md](file://docs/state-machines.md)
</cite>

## 目录

1. [概述](#概述)
2. [验证目录结构](#验证目录结构)
3. [TLC 运行入口与开关](#tlc-运行入口与开关)
4. [四个 TLA+ 模型](#四个-tla-模型)
5. [每个模型的 fixed 与 buggy 配置](#每个模型的-fixed-与-buggy-配置)
6. [纯 Python 显式状态模型检验器](#纯-python-显式状态模型检验器)
7. [文档锚点校对脚本](#文档锚点校对脚本)
8. [完整检查流水线](#完整检查流水线)
9. [性能与规模](#性能与规模)
10. [故障排查](#故障排查)
11. [结论](#结论)

## 概述

`verify/` 用 TLA+ 描述 `keyfreq` 中四组容易出错的状态机，再用 TLC 穷举所有可达状态与执行交错。每个模型都提供两套配置：

- **fixed**：修复后的设计，必须报告 `No error has been found`；
- **buggy**：把修复前的行为通过常量开关打开，必须违反 README 中列出的指定不变量。

这种写法同时证明了两点：修复后的设计在枚举范围内没有漏洞，而且模型确实能抓到真实缺陷——它不是一个“永远通过”的摆设。

TLA+ 自身依赖 JVM，但项目还提供了一条零外部依赖的检查路径：`verify/py/modelcheck.py` 是纯 Python 的显式状态模型检验器，逐行移植了四个 `.tla` 模块并在相同常量下穷举相同状态空间、检查相同不变量；`verify/py/check_anchors.py` 则把 `docs/state-machines.md` 中的代码锚点回退到工作树，防止手写行号悄悄失效。

## 验证目录结构

```text
verify/
├── run-checks.sh           # ERT 六套 + 锚点核对 + 纯 Python 模型；有 jar 时顺带跑 TLC
├── run-tlc.sh              # 只跑 TLC（需要 Java）
├── py/
│   ├── modelcheck.py       # 零依赖显式状态模型检验器
│   └── check_anchors.py    # 函数名与行号的锚点校对
└── tla/
    ├── KeyfreqCapture.tla
    ├── KeyfreqCapture.cfg
    ├── KeyfreqCapture-bug-guard.cfg
    ├── KeyfreqCapture-bug-mode.cfg
    ├── KeyfreqStore.tla
    ├── KeyfreqStore.cfg
    ├── KeyfreqStore-bug.cfg
    ├── KeyfreqCompact.tla
    ├── KeyfreqCompact.cfg
    ├── KeyfreqCompact-bug.cfg
    ├── KeyfreqLock.tla
    ├── KeyfreqLock.cfg
    └── KeyfreqLock-bug.cfg
```

每个 TLA+ 模块对应实现中的一组关键路径：按键采集、保存事务、归档压缩和锁协议。配置目录下以 `*.cfg` 区分不同常量组合；TLC 通过 `-config` 加载这些文件，再对指定 `.tla` 执行。

**章节来源**
- [verify/README.md:12-28](file://verify/README.md#L12-L28)

## TLC 运行入口与开关

`verify/run-tlc.sh` 负责统一运行全部固定配置与 buggy 配置，并断言预期的成功或失败结果：

1. 默认使用 `$TLA_JAR`，不存在时使用 `/tmp/tla2tools.jar`；找不到即提前退出。
2. 切换到 `verify/tla` 目录后，依次执行：
   - 四个 fixed 配置；
   - KeyfreqCapture 的两个 buggy 配置，分别要求违反 `PromptCountedOnce` 与 `CountsAttributedCorrectly`；
   - KeyfreqStore 的 buggy 配置，要求违反 `DurableEqualsAccepted`；
   - KeyfreqCompact 的 buggy 配置，要求违反 `NoAccumulation`；
   - KeyfreqLock 的 buggy 配置，要求违反 `MutualExclusion`。
3. fixed 分支要求输出包含 `No error has been found`；buggy 分支要求出现 `Invariant <name> is violated` 或 `Temporal property <name> was violated`。
4. 结束后删除 `states/` 以及产生的 `_TTrace_*`，避免残留影响下一次执行。
5. 全部通过后输出 `All models behaved as expected.`，否则以非零码返回。

调用时会携带 `-deadlock` 参数，关闭“一步都不再做就是死锁”的检查。这些规范允许保存完成之后不再发生任何动作，因此那种终态不是缺陷。

单独运行一个模型时，命令形如：

```sh
cd verify/tla
java -cp /tmp/tla2tools.jar tlc2.TLC \
     -config KeyfreqCapture.cfg -deadlock KeyfreqCapture.tla
```

**章节来源**
- [verify/run-tlc.sh:1-65](file://verify/run-tlc.sh#L1-L65)

## 四个 TLA+ 模型

### 模型一：按键采集

模块文件 [verify/tla/KeyfreqCapture.tla](file://verify/tla/KeyfreqCapture.tla) 对应 `keyfreq-pre-command-hook`、`keyfreq--record-keys` 和 prompt advice。

| 维度 | 内容 |
|---|---|
| 状态 | `mode`、`lastKeys`、`lastMode`、`lastCmd`、`counts`、`keyCounts`、`issued`、`counted`、`issuedIn`、`promptReads`、`promptCounts`、`recordKeys` |
| 动作 | `Run(c, k)`、`Switch(m)`、`PromptRead(r)` |
| 常量 | `AdviceSet`、`Nesting`、`Guard`、`UseCurrentMode`、`InitMode` |
| 不变量 | `EveryCommandCountedOnce`、`CountsAttributedCorrectly`、`KeyCountsMatch`、`PromptCountedOnce` |

三个动作的职责很清晰：`Run` 模拟一次命令循环，先计上一条命令，再记录本条命令的键与模式；`Switch` 切换缓冲区，改变当前主模式；`PromptRead` 模拟提示读键，按 advice 集合与嵌套关系计算实际计数次数。

核心判定逻辑集中在两个辅助公式：`AdviceFires` 根据 reader 名称与嵌套开关决定 advices 触发多少次，`AdviceCounts` 则在 `Guard` 为真时把任意正数触发收敛成 1。这样就能表达“旧版 Emacs 里 `read-key` 内部还调一次 `read-event`，两层 advice 各计一次”的问题场景。

最终报告：

| 配置 | 结果 |
|---|---|
| fixed | 通过；72,565 生成 / 13,210 可达，深度 12 |
| `Guard = FALSE` | `PromptCountedOnce` 违反；10 生成 / 8 可达 |
| `UseCurrentMode = TRUE` | `CountsAttributedCorrectly` 违反；101 生成 / 62 可达 |

第一条反例正是旧版 Emacs 的真实问题；第二条对应缓冲区切换后的归属错误。

```mermaid
stateDiagram-v2
    [*] --> 空闲
    空闲 --> 已发出 : "Run"
    已发出 --> 已计数 : "Run"
    空闲 --> 新模式 : "Switch"
    已发出 --> 新模式 : "Switch"
    空闲 --> 已读键 : "PromptRead"
    已读键 --> 已计数提示 : "PromptRead"
    已计数 --> 新命令 : "Run"
    新模式 --> 新命令 : "Run"
    已计数提示 --> 空闲 : "PromptRead"
    新命令 --> 空闲 : "Run"
```

**图表来源**
- [verify/tla/KeyfreqCapture.tla:72-124](file://verify/tla/KeyfreqCapture.tla#L72-L124)

**章节来源**
- [verify/tla/KeyfreqCapture.tla:1-163](file://verify/tla/KeyfreqCapture.tla#L1-L163)

### 模型二：保存事务

模块文件 [verify/tla/KeyfreqStore.tla](file://verify/tla/KeyfreqStore.tla) 对应 `keyfreq-table-save`、日志追加、折叠与日归档维护。

| 维度 | 内容 |
|---|---|
| 状态 | `accepted`、`mem`、`log`、`snapshot`、`day`、`aside`、`named` |
| 动作 | `Press`、`Save`、`CompactRename`、`CompactSnapshot`、`CompactCleanup`、`Skip` |
| 常量 | `MaxPresses`、`DeleteMode` |
| 不变量 | `DurableEqualsAccepted`、`ArchiveComplete`、`ArchiveNotAhead`、`SnapshotNotAhead`、`ReaderNeverAhead` |

该模型刻画的是“只追加日志加一次性快照”的事务边界：压缩会把活日志改名为 aside，写快照时在头部点名这个 aside，最后才删除 aside。`DurableEqualsAccepted` 要求即使在 rename 与写快照之间这条脆弱窗口内，视图也仍然等于已接受按键。

`DeleteMode` 是一个精巧的常量：`after-absorbed` 代表正确实现，而 `before-absorbed` 精确复现旧压缩“先删日志再写快照”导致的丢失事故。`double-count` 变体则从读者侧对称地表达“快照已经吸收 aside，再把 aside 重放一遍就会翻倍”。

报告如下：

| 配置 | 结果 |
|---|---|
| fixed | 通过；131 生成 / 50 可达，深度 12 |
| `before-absorbed` | `DurableEqualsAccepted` 违反；24 生成 / 15 可达 |
| `double-count` | `ReaderNeverAhead` 违反；约 14 可达 |

```mermaid
flowchart TD
    Press["按键进内存"] --> Save["保存：追加日志并更新日视图"]
    Save --> LogFull{"日志足够长"}
    LogFull -->|"否"| Press
    LogFull -->|"是"| Rename["活日志改名 aside"]
    Rename --> Snapshot["快照吸收 aside 并在头部点名"]
    Snapshot --> Cleanup{"命名已成立"}
    Cleanup -->|"否"| Skip["跳过清理"]
    Cleanup -->|"是"| Delete["删除 aside 与命名标志"]
    Delete --> Press
```

**图表来源**
- [verify/tla/KeyfreqStore.tla:58-121](file://verify/tla/KeyfreqStore.tla#L58-L121)

**章节来源**
- [verify/tla/KeyfreqStore.tla:1-121](file://verify/tla/KeyfreqStore.tla#L1-L121)

### 模型三：归档压缩

模块文件 [verify/tla/KeyfreqCompact.tla](file://verify/tla/KeyfreqCompact.tla) 对应 `keyfreq--compact-move`、`keyfreq--compact-commit`、`keyfreq--compact-finish`。

| 维度 | 内容 |
|---|---|
| 状态 | `day`、`month`、`stageDay`、`stageOld`、`touched`、`moved`、`written`、`cleaned` |
| 动作 | `MoveDay`、`MoveCoarse`、`Commit`、`Delete` |
| 常量 | `CommitMode` |
| 不变量 | `NoAccumulation`、`ReportNeverDoubles`、`LayersDisjoint`、`NoLoss`、`AfterFinishExact` |

这个模型的关键在于显式建模了“崩溃后重跑”：`moved` 集合不会因进程退出而清空，所以 `Commit` 可以再次执行。赋值语义保证重复提交得到同一结果；加法语义第一次看起来没问题，第二次就翻倍。

`MoveCoarse` 里的守卫要求该月全部日文件都已进入暂存区，这是层间不重叠的前提；`Commit` 依据 `CommitMode` 在两种写语义之间切换；`Delete` 只在写入成功后回收暂存区。

报告如下：

| 配置 | 结果 |
|---|---|
| fixed | 通过；176 生成 / 49 可达，深度 11 |
| `add` | `NoAccumulation` 违反；74 生成 / 29 可达 |

```mermaid
flowchart LR
    Day["日文件"] --> MoveDay["移入暂存日区域"]
    Month["月归档"] --> MoveCoarse["移入暂存旧月区域"]
    MoveDay --> Commit["赋值写出月归档"]
    MoveCoarse --> Commit
    Commit --> Delete["写成功再删暂存"]
    Delete --> Clean["完成"]
```

**图表来源**
- [verify/tla/KeyfreqCompact.tla:80-147](file://verify/tla/KeyfreqCompact.tla#L80-L147)

**章节来源**
- [verify/tla/KeyfreqCompact.tla:1-147](file://verify/tla/KeyfreqCompact.tla#L1-L147)

### 模型四：压缩锁

模块文件 [verify/tla/KeyfreqLock.tla](file://verify/tla/KeyfreqLock.tla) 对应 `keyfreq-file-claim-lock`、`keyfreq-file-release-lock`、`keyfreq-file-is-unlocked`、`keyfreq--with-file-lock` 和压缩调度。

| 维度 | 内容 |
|---|---|
| 状态 | `fileExists`、`thinksHeld[p]`、`compacting[p]`、`alive[p]` |
| 动作 | `Append`、`Acquire`、`Compact`、`FinishCompact`、`Die`、`StaleReclaim`、`ReleaseOwn`、`ReleaseAny` |
| 常量 | `ReleaseMode` |
| 不变量 | `MutualExclusion`、`AtMostOneCompaction`、`CompactionImpliesHeld`、`FileHasOwner` |

锁的职责已被收窄到压缩：保存只是追加一行，`O_APPEND` 写入最多整行交错，不会出现记录丢失，因此模型里的 `Append` 永远可用且不改变状态。真正需要互斥的是会 rename 日志并重写快照的压缩阶段。

`ReleaseMode` 控制释放语义：`owner` 表示只有持有者删除锁文件，`any` 则是旧缺陷——任何活进程都能删掉别人的锁，从而让第三个进程拿到逻辑上仍被占用的锁。

报告如下：

| 配置 | 结果 |
|---|---|
| fixed | 通过；状态空间小，四个不变量均成立 |
| `any` | `MutualExclusion` 违反 |

`StaleReclaim` 处理 PID 复用场景：别人已死或进程重新获得同名 PID 时，能把陈旧持有权转移给自己。这一点在 `ReleaseOwn` 的守卫之外实现了优雅退化。

```mermaid
sequenceDiagram
    participant P as "进程"
    participant FS as "锁文件"
    participant Lock as "锁状态"
    P->>P: Append（不取锁）
    P->>FS: Acquire（文件不存在才可创建）
    FS-->>Lock: thinksHeld[p] ← TRUE
    P->>P: Compact（要求 fileExists 且本人持锁）
    P->>P: FinishCompact（仍持锁）
    P->>FS: ReleaseOwn（仅本人可删除）
    Note over P,FS: Die/StaleReclaim 覆盖进程退出与 PID 复用
```

**图表来源**
- [verify/tla/KeyfreqLock.tla:68-148](file://verify/tla/KeyfreqLock.tla#L68-L148)

**章节来源**
- [verify/tla/KeyfreqLock.tla:1-148](file://verify/tla/KeyfreqLock.tla#L1-L148)

## 每个模型的 fixed 与 buggy 配置

`verify/tla/*.cfg` 是常量与不变量的装配表。TLC 启动时由 `run-tlc.sh` 传入 `<Module>.cfg`，再对 `<Module>.tla` 执行。

| 模型 | fixed 配置 | 主要常量 | 要求断言的不变量 |
|---|---|---|---|
| KeyfreqCapture | [KeyfreqCapture.cfg](file://verify/tla/KeyfreqCapture.cfg) | `Guard = TRUE`、`UseCurrentMode = FALSE` | 类型、每命令一次、归属正确、键计数匹配、提示只计一次 |
| KeyfreqCapture | [KeyfreqCapture-bug-guard.cfg](file://verify/tla/KeyfreqCapture-bug-guard.cfg) | `Guard = FALSE` | 上述全部，预期违反 `PromptCountedOnce` |
| KeyfreqCapture | [KeyfreqCapture-bug-mode.cfg](file://verify/tla/KeyfreqCapture-bug-mode.cfg) | `Guard = TRUE`、`UseCurrentMode = TRUE` | 上述全部，预期违反 `CountsAttributedCorrectly` |
| KeyfreqStore | [KeyfreqStore.cfg](file://verify/tla/KeyfreqStore.cfg) | `MaxPresses = 3`、`DeleteMode = "after-absorbed"` | 类型、持久等价、归档完成、归档不领先、快照不领先 |
| KeyfreqStore | [KeyfreqStore-bug.cfg](file://verify/tla/KeyfreqStore-bug.cfg) | `DeleteMode = "before-absorbed"` | 类型、持久等价，预期违反 `DurableEqualsAccepted` |
| KeyfreqCompact | [KeyfreqCompact.cfg](file://verify/tla/KeyfreqCompact.cfg) | `CommitMode = "assign"` | 类型、不累加、不翻倍、层间不重叠、无丢失、完成后精确 |
| KeyfreqCompact | [KeyfreqCompact-bug.cfg](file://verify/tla/KeyfreqCompact-bug.cfg) | `CommitMode = "add"` | 同上，预期违反 `NoAccumulation` |
| KeyfreqLock | [KeyfreqLock.cfg](file://verify/tla/KeyfreqLock.cfg) | `ReleaseMode = "owner"` | 类型、互斥、最多一次压缩、压缩必持锁、锁文件必有所有者 |
| KeyfreqLock | [KeyfreqLock-bug.cfg](file://verify/tla/KeyfreqLock-bug.cfg) | `ReleaseMode = "any"` | 类型、互斥，预期违反 `MutualExclusion` |

`KeyfreqStore` 的 buggy 配置最小化到只有 `DurableEqualsAccepted`；其余不变量在正常配置里一起生效。`KeyfreqLock` 的 fixed 配置最完整，buggy 配置只用互斥这一条锁定 `any` 释放的具体后果。`KeyfreqCapture` 的两个 buggy 配置把两个不同 bug 拆开，便于分别观察不同反例。

**章节来源**
- [verify/tla/KeyfreqCapture.cfg:1-19](file://verify/tla/KeyfreqCapture.cfg#L1-L19)
- [verify/tla/KeyfreqCapture-bug-guard.cfg:1-19](file://verify/tla/KeyfreqCapture-bug-guard.cfg#L1-L19)
- [verify/tla/KeyfreqCapture-bug-mode.cfg:1-19](file://verify/tla/KeyfreqCapture-bug-mode.cfg#L1-L19)
- [verify/tla/KeyfreqStore.cfg:1-12](file://verify/tla/KeyfreqStore.cfg#L1-L12)
- [verify/tla/KeyfreqStore-bug.cfg:1-9](file://verify/tla/KeyfreqStore-bug.cfg#L1-L9)
- [verify/tla/KeyfreqCompact.cfg:1-12](file://verify/tla/KeyfreqCompact.cfg#L1-L12)
- [verify/tla/KeyfreqCompact-bug.cfg:1-12](file://verify/tla/KeyfreqCompact-bug.cfg#L1-L12)
- [verify/tla/KeyfreqLock.cfg:1-11](file://verify/tla/KeyfreqLock.cfg#L1-L11)
- [verify/tla/KeyfreqLock-bug.cfg:1-8](file://verify/tla/KeyfreqLock-bug.cfg#L1-L8)
- [verify/run-tlc.sh:40-54](file://verify/run-tlc.sh#L40-L54)

## 纯 Python 显式状态模型检验器

[verify/py/modelcheck.py](file://verify/py/modelcheck.py) 是本项目验证链中降低外部依赖的一环：

- 不需要 Java，也不安装第三方包；
- 对四个 TLA+ 模型分别定义 `init`、`actions`、`invariants`，然后用广度优先搜索遍历全部可达状态；
- 支持 `--trace`，把第一个违反不变量的状态逆查到初始状态，形成完整反例路径；
- 对活性属性做弱公平性下的公平回路搜索，而非只检查安全不变量；
- 把四个 fixed 配置的可达状态数分别硬编码为 13210、50、49、20；
- 把两个 buggy 配置的可达状态数也写成固定数字。

这样做的目的是把“移植是否走样”变成编译期级别的失败：只要状态数偏离，就说明 Python 实现没有忠实反映 TLA+ 模型。

### 引擎结构

```mermaid
classDiagram
    class Engine {
        +MAX_STATES
        +explore(init, actions, invariants, stop_on_violation)
        +trace_to(parent, state)
    }
    class Liveness {
        +find_fair_cycle(order, edges, antecedent, fair_actions)
        +_tarjan(nodes, succ)
        +_path(src, dst, inner)
        +_label_between(src, dst, inner)
        +_build_walk(members, inner, requirements)
        +_walk_is_fair(walk, labels, enabled, fair_actions)
    }
    class ModelCapture {
        +capture_model(advice_set, nesting, guard, use_current_mode)
    }
    class ModelStore {
        +store_model(max_presses, delete_mode)
    }
    class ModelCompact {
        +compact_model(commit_mode)
    }
    class ModelLock {
        +lock_model(release_mode)
    }
    class Runner {
        +CASES
        +run_case(label, model, expected, expected_distinct, show_trace)
    }
    Engine *-- Liveness : "调用"
    Runner *-- ModelCapture : "实例化"
    Runner *-- ModelStore : "实例化"
    Runner *-- ModelCompact : "实例化"
    Runner *-- ModelLock : "实例化"
```

**图表来源**
- [verify/py/modelcheck.py:23-89](file://verify/py/modelcheck.py#L23-L89)
- [verify/py/modelcheck.py:201-315](file://verify/py/modelcheck.py#L201-L315)
- [verify/py/modelcheck.py:952-1076](file://verify/py/modelcheck.py#L952-L1076)

### 与 TLC 的对齐方式

Python 版和 TLC 的差异不在“哪个更准确”，而在适用范围：

| 比较项 | TLC | `modelcheck.py` |
|---|---|---|
| 状态空间 | 完整穷举加指纹去重 | 完整穷举，靠字典去重 |
| 安全性 | 逐状态检查不变量 | 逐状态检查不变量 |
| 活性 | 完整时序逻辑检查 | 弱公平性下的公平回路搜索 |
| 反例 | 完整路径 | 完整路径，`--trace` 打印 |
| 规模 | 可处理百万级状态 | 适合几万状态以内 |
| 依赖 | Java 与 `tla2tools.jar` | 仅 Python 3.8+ |
| 可信度保证 | 官方工具链 | 状态数必须与 TLC 一致 |

九次常规运行上两者结论一致：Python 版报告出和 TLC 同一批不变的违反。差异主要体现在实现细节而不是数学结论。如果模型常量放大一个量级，应回到 TLC；Python 版的价值是无需 JVM 即可验证同一组性质。

```mermaid
flowchart TD
    Start(["运行 modelcheck.py"]) --> Build["逐个模型组装 init、actions、invariants"]
    Build --> Explore["BFS 穷举可达状态"]
    Explore --> CheckInv{"不变量全通过?"}
    CheckInv -->|"是"| CountState["检查 distinct states 是否命中固定值"]
    CheckInv -->|"否"| Trace["trace_to 回溯反例路径"]
    CountState --> Report["打印状态数与是否匹配 TLC 对照值"]
    Trace --> Report
    Report --> NextModel{"还有模型?"}
    NextModel -->|"是"| Build
    NextModel -->|"否"| Summary(["全部通过或报告不符"])
```

**图表来源**
- [verify/py/modelcheck.py:952-1076](file://verify/py/modelcheck.py#L952-L1076)

**章节来源**
- [verify/py/modelcheck.py:1-100](file://verify/py/modelcheck.py#L1-L100)
- [verify/py/modelcheck.py:201-315](file://verify/py/modelcheck.py#L201-L315)
- [verify/py/modelcheck.py:952-1076](file://verify/py/modelcheck.py#L952-L1076)

## 文档锚点校对脚本

`docs/state-machines.md` 用 `` `函数名`（行号） `` 引用实现位置。行号在编写当天是对的，但只要在上面插入一行，后续引用就会静默偏移；读者照着行号翻过去往往落到另一个函数中间。

[verify/py/check_anchors.py](file://verify/py/check_anchors.py) 从工作树重新推导每个锚点位置，而不是信任文本里的手写数字：

- 读取 `docs/state-machines.md` 与 `verify/README.md`；
- 识别两类定义模板：`keyfreq.el` 里的 `(defun ...`、`(define-minor-mode ...`、`(defmacro ...`、`(defsubst ...`、`(cl-defun ...`、`(cl-defmacro ...`；
- 识别 `script.js` 里的 `function NAME(` 以及对应的 `const/let/var NAME = function` 写法；
- 匹配 ``( `NAME`（NNN）`` 或 ``( `NAME` (NNN)``)，报告行数不一致、符号无定义、以及锚点行上的裸符号未解析；
- `--fix` 只替换括号内的数字，不改名字，也不会替已经不存在的符号编造位置。

退出码用于集成：`0` 表示所有锚点有效，`1` 表示存在陈旧或缺失锚点。

```mermaid
flowchart TD
    Scan["扫描两份文档的每一行"] --> FindAnchor{"是否为代码锚点行?"}
    FindAnchor -->|"是"| Extract["提取 `函数名`（行号）"]
    FindAnchor -->|"否"| NextLine["下一行"]
    Extract --> Locate["在工作树的 keyfreq.el 与 script.js 中定位"]
    Locate --> Found{"找到定义?"}
    Found -->|"否"| Unknown["记录未找到符号"]
    Found -->|"是"| Match{"行号是否一致?"}
    Match -->|"是"| Ok["通过"]
    Match -->|"否"| Stale["记录陈旧锚点"]
    NextLine --> End(["汇总统计并以非零码退出"])
    Stale --> End
    Unknown --> End
    Ok --> End
```

**图表来源**
- [verify/py/check_anchors.py:44-160](file://verify/py/check_anchors.py#L44-L160)

**章节来源**
- [verify/py/check_anchors.py:1-160](file://verify/py/check_anchors.py#L1-L160)
- [docs/state-machines.md:1-60](file://docs/state-machines.md#L1-L60)

## 完整检查流水线

除了独立的 Java 版本，项目还提供了不需要 JVM 的一体化入口。

[verify/run-checks.sh](file://verify/run-checks.sh) 的顺序是：

1. 依次运行 `test/keyfreq-tests.el`、`test/keyfreq-html-tests.el`、`test/keyfreq-ert-tests.el`、`test/keyfreq-property-tests.el`、`test/keyfreq-fast-tests.el`、`test/keyfreq-adversarial-tests.el` 六套 ERT；
2. 执行 `python3 verify/py/check_anchors.py`；
3. 执行 `python3 verify/py/modelcheck.py`，穷举全部九个用例；
4. 如果 `$TLA_JAR` 或 `/tmp/tla2tools.jar` 存在，再以同样的 JAR 拉起 `./verify/run-tlc.sh`；
5. jar 不存在不算失败，只会输出跳过提示。

任一环节非零都会导致整体脚本返回非零码，方便 CI 直接拒绝。

```mermaid
flowchart TD
    Shell["run-checks.sh"] --> ERT1["ERT 测试套件 1"]
    Shell --> ERT2["ERT 测试套件 2…6"]
    ERT1 --> Anchor["check_anchors.py"]
    ERT2 --> Anchor
    Anchor --> PyModel["modelcheck.py 十三次运行"]
    PyModel --> JarCheck{"是否存在 tla2tools.jar?"}
    JarCheck -->|"否"| Skip["跳过 TLC，继续下一步"]
    JarCheck -->|"是"| TLC["run-tlc.sh 全量模型"]
    Skip --> Result(["聚合 exit code"])
    TLC --> Result
```

**图表来源**
- [verify/run-checks.sh:1-49](file://verify/run-checks.sh#L1-L49)

**章节来源**
- [verify/run-checks.sh:1-49](file://verify/run-checks.sh#L1-L49)

## 性能与规模

四个 fixed 配置在 TLC 下的状态数分别是：

| 模型 | fixed 可达状态数 |
|---|---|
| KeyfreqCapture | 13,210 |
| KeyfreqStore | 50 |
| KeyfreqCompact | 49 |
| KeyfreqLock | 20 |

Python 版的 `[13210, 50, 49, 20]` 硬编码在案例列表中，因此每次运行都在隐式校验这两个实现在同一常量下构造出了相同空间。引擎上限 `MAX_STATES = 500000` 会在超出时截断并记 `truncated`，而不是无限扩展；由于这四个模型远小于上限，日常运行不受限制影响。

实测上 `python3 verify/py/modelcheck.py` 大约 1 秒完成十几次探索。TLC 报告的最大可见深度分别为 12、12、11 等量级，状态数量处于显式枚举器很容易承受的范围。真正的瓶颈出现在三类情况：

1. 常量集合扩大一倍以上；
2. 命令、键、模式或进程集合变大；
3. 状态变量本身变为高维映射。

遇到这些情况时应当恢复依赖 TLC；`modelcheck.py` 的定位是“随时可用的第二实现”，不是大规模枚举器。

[本节为通用建议，未直接分析具体代码行]

## 故障排查

常见问题可以直接从脚本与配置文件里定位：

| 现象 | 可能原因 | 处理方法 |
|---|---|---|
| `tla2tools.jar not found` | `$TLA_JAR` 指向的路径没有 jar | 下载后放置到 `/tmp/tla2tools.jar`，或以环境变量指定 |
| fixed 配置报 `FAILED: ... did not pass` | 修复引入了变化，或者 TLC 版本输出格式改变 | 先看前 20 行输出；确认 `Spec` 与 `Next` 仍在作用域内 |
| buggy 配置没有违反预期不变量 | 常量开关没按 README 设置，或实现改动绕过了缺陷分支 | 对照 `verify/tla/*-bug*.cfg` 中的 `Guard`、`UseCurrentMode`、`DeleteMode`、`CommitMode`、`ReleaseMode` |
| `modelcheck.py` 报状态数不等于 TLC | Python 实现与 TLA+ 语义发生了漂移 | 这类失败不能忽略，说明移植不可信 |
| `check_anchors.py` 报未知或陈旧锚点 | 函数被改名、删除、或在引用上方插入行 | 先用 `--fix` 只刷新数字；改名需手动处理文档 |
| `run-checks.sh` 里某 ERT suite 失败 | 相关功能回归 | 按套件名前缀缩小到单条测试 |
| TLC 报死锁警告 | 不是 `-deadlock` 引起的 | `run-tlc.sh` 始终传 `-deadlock`，若自行拼接命令请同样保留 |

Java 环境方面，README 指出需要 Java 11+ 和 `tla2tools.jar`；后者可从 tlaplus 发布页获取，本机验证时默认放在 `/tmp/tla2tools.jar`。

**章节来源**
- [verify/README.md:104-140](file://verify/README.md#L104-L140)
- [verify/run-tlc.sh:1-14](file://verify/run-tlc.sh#L1-L14)

## 结论

`verify/` 用四层相互印证的机制覆盖 `keyfreq` 的状态安全面：

1. 四个 TLA+ 模型给出可读的转移语义与可机器验证的不变量；
2. `run-tlc.sh` 用 fixed / buggy 配置证明“修好后能通过、坏掉时能被抓住”；
3. `verify/py/modelcheck.py` 在没有 JVM 的情况下以相同算法、相同不变量和相同固定状态数再次验证，把移植风险固化成断言；
4. `check_anchors.py` 把文档中的函数名与行号绑定回工作树，保证读者看到的指针不会随编辑漂移。

这套设计的重点不是追求尽可能大的状态空间，而是让每一个易错分支都有对应的常量开关、不变量、固定数字和反例路径。新增行为时，最稳妥的流程是在 TLA+ 中补一处，用 fixed 与 buggy 各一个配置包裹它，同时在 Python 版加入对应模型并把状态数列入固定期望。