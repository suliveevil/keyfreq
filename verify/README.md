# keyfreq 的 TLA+ 验证模型

这套模型用 TLA+（Leslie Lamport 发明的时序逻辑规范语言）描述 keyfreq 里五组容易出错的状态机，再用 TLC 穷举所有可达状态和交错。每个模型都有两个配置：

- **fixed**：修复后的设计，必须报告 `No error has been found`；
- **buggy**：把修复前的行为作为一个常量开关打开，必须报告指定不变量被违反。

这样模型同时证明了两件事：修复后的设计在穷举范围内没有漏洞，而模型确实能抓住真实的漏洞，不是一套永远通过的摆设。

## 目录

```
verify/
├── run-checks.sh           # 不需要 Java：ERT 六套 + 锚点核对 + 纯 Python 模型；有 jar 时顺带跑 TLC
├── run-tlc.sh              # 只跑 TLC（需要 Java）
├── py/
│   ├── modelcheck.py       # 纯 Python 显式状态模型检验器，零依赖
│   └── check_anchors.py    # 文档锚点：把 `函数`（行号）对回工作树
└── tla/
    ├── KeyfreqCapture.tla  # 按键采集：每命令一次、归属正确、prompt 一次
    ├── KeyfreqStore.tla    # 日志 + 快照：持久等价、aside 只吸收一次
    ├── KeyfreqCompact.tla  # 压缩：不累加、不翻倍、层间不重叠
    ├── KeyfreqLock.tla     # 压缩锁：互斥、压缩必持锁、只释放自己的锁
    ├── KeyfreqIndex.tla    # keymap 反向索引：服务值等于现场解析、缓存跨报告不残留
    └── *.cfg               # 每个模块的 fixed / buggy 配置
```

## 不装 Java 的验证方式

TLA+ 本身离不开 JVM：TLC 和 Apalache 都跑在 Java 上，没有纯 Python 或纯 JS 的官方模型检验器。所以不装 Java 有两条路：

1. **换检验器，用同一套模型**：`verify/py/modelcheck.py` 是一个零依赖的显式状态模型检验器，把五个 `.tla` 模块逐行移植成 Python，并额外补了一个未进 TLA 的模式生命周期模型，在同样的常量下穷举同样的状态空间，检查同样的不变量，并对“某条活性属性”做弱公平性下的公平回路搜索（当前五个 TLA 模型只检查安全不变量，活性检查留给模式模型）。
2. **只跑回归测试**：`test/*.el` 六套 ERT 不需要任何外部工具。

推荐第一条，因为它保留了“穷举所有交错”的性质，而不只是几个固定场景：

```sh
python3 verify/py/modelcheck.py           # 十五次运行，约 1 秒
python3 verify/py/modelcheck.py --trace   # 打印反例路径
./verify/run-checks.sh                    # ERT + Python 模型（有 jar 时加跑 TLC）
```

移植的可信度靠两件事保证，而不是靠“看起来像”：

- **状态数必须与 TLC 完全一致**：fixed 配置的可达状态数分别是 13210 / 50 / 49 / 20，另外两个 buggy 配置的 15 / 14 也写死，`modelcheck.py` 把这四个数字写死成断言，移植一旦走样就会失败；
- **fixed 必须无违反、buggy 必须违反指定不变量**：与 `run-tlc.sh` 的断言完全相同。

两者在有 TLC 对照的九次运行上结论一致（Python 版与 TLC 报出同一批不变量）。差异只在实现细节：

| | TLC | `modelcheck.py` |
|---|-----|-----------------|
| 状态空间 | 完整穷举 + 指纹去重 | 完整穷举（Python 字典去重） |
| 安全性 | 逐状态检查不变量 | 逐状态检查不变量 |
| 活性 | 完整时序逻辑检查 | 弱公平性下的公平回路搜索（对 `P ~> ~P` 这类属性等价） |
| 反例 | 完整路径 | 完整路径（`--trace`） |
| 规模 | 可处理百万级状态 | 适合几万状态以内 |
| 依赖 | Java + `tla2tools.jar` | 仅 Python 3.8+ |

如果模型规模要长大（比如把 mode、命令、按键常量放大一个量级），仍然应该用 TLC；Python 版是“随手可跑”的第二实现，不是它的替代品。

## 文档锚点

`docs/state-machines.md` 把代码入口写成 `函数`（行号）。行号在写下的当天是对的，此后每在它上面插一行就会悄悄错位，读者照着它翻过去只会落进另一个函数中间。`verify/py/check_anchors.py` 把每个数字对回工作树：

```sh
python3 verify/py/check_anchors.py         # 报告；退出码 1 表示有陈旧锚点
python3 verify/py/check_anchors.py --fix   # 就地改写数字
```

它认两类定义：`keyfreq.el` 的 `(defun ...`（以及 `define-minor-mode`、`defmacro`、`defsubst`、`cl-defun`、`cl-defmacro`），和 `script.js` 的 `function NAME(...`。核对本文件和 `docs/state-machines.md` 两份文档；只有 `代码锚点：` 行上的裸符号会被要求存在，所以改名或删掉的函数同样会被抓住。`--fix` 只改数字，不替不存在的名字编一个位置。

## 运行 TLC

需要 Java 11+ 和 `tla2tools.jar`。jar 可从
<https://github.com/tlaplus/tlaplus/releases> 下载；本机验证时放在
`/tmp/tla2tools.jar`，也可以用环境变量指定：

```sh
TLA_JAR=/path/to/tla2tools.jar ./verify/run-tlc.sh
```

单独跑一个模型：

```sh
cd verify/tla
java -cp /tmp/tla2tools.jar tlc2.TLC \
     -config KeyfreqCapture.cfg -deadlock KeyfreqCapture.tla
```

`-deadlock` 是关闭“死锁即错误”的检查：这些规范允许在某一步之后不再发生任何动作（例如保存完成后等待下一次按键），这不是缺陷。

## 模型一：KeyfreqCapture

对应 `keyfreq-pre-command-hook`、`keyfreq--record-keys`、prompt advice。

状态：`mode`、`lastKeys`、`lastMode`、`lastCmd`、`counts`、`keyCounts`、`issued`、`counted`、`issuedIn`、`promptReads`、`promptCounts`、`recordKeys`。

动作：

| 动作 | 含义 |
|------|------|
| `Run(c, k)` | 模拟一次命令循环：先计上一条命令，再记录本条命令的键与 mode |
| `Switch(m)` | 切换缓冲区，改变当前 `major-mode` |
| `PromptRead(r)` | 模拟 prompt 读一次键，按 advice 集合与嵌套关系计算实际计数次数 |

常量：

| 常量 | 含义 |
|------|------|
| `AdviceSet` | 实际挂了 advice 的读键函数 |
| `Nesting` | 旧版 `read-key` 是否内部调用 `read-event` |
| `Guard` | 修复后的“内层已计过就不再计”抑制 |
| `UseCurrentMode` | 是否错误地按“记录时的当前 mode”归属，而不是命令执行前的 mode |

不变量：

- `EveryCommandCountedOnce`：每个发出的命令恰好计一次。
- `CountsAttributedCorrectly`：`counts = issuedIn`，计数落在命令真正运行的 mode。
- `KeyCountsMatch`：键计数总和等于已计命令数。
- `PromptCountedOnce`：prompt 读键次数等于 prompt 计数。

结果：

| 配置 | 结果 |
|------|------|
| fixed（三函数、嵌套、抑制开、按旧 mode） | 通过；72,565 生成 / 13,210 可达，深度 12 |
| `Guard = FALSE` | `PromptCountedOnce` 违反；10 生成 / 8 可达 |
| `UseCurrentMode = TRUE` | `CountsAttributedCorrectly` 违反；101 生成 / 62 可达 |

第一条反例就是旧版 Emacs 的真实问题：`read-key` 是 Lisp 且调用 `read-event`，两层 advice 各计一次，一次按键变成两次。第二条是缓冲区切换后的归属错误：命令在 A 缓冲区发出，记录时却已切到 B。

## 模型二：KeyfreqStore

对应 `keyfreq-table-save`、`keyfreq--log-append`、`keyfreq--log-compact-1`、`keyfreq--log-fold`、`keyfreq--archive-logged-deltas`。

状态：`accepted`（已接受按键）、`mem`（内存计数）、`log`（活日志）、`snapshot`（快照）、`day`（日归档视图）、`aside`（压缩暂存文件）、`named`（快照头部是否已点名该 aside）。

动作：`Press`（计数进内存）、`Save`（追加一行日志，再写日归档视图）、`CompactRename`（活日志改名为 aside）、`CompactSnapshot`（快照吸收 aside 并在头部点名）、`CompactCleanup`（删除已吸收的 aside）、`Skip`。

不变量：

- `DurableEqualsAccepted`：`snapshot + log + 未点名的 aside + mem = accepted`，在 rename 与写快照之间也成立。
- `ArchiveComplete`：`day + mem = accepted`，已保存的计数都在日归档视图里。
- `ArchiveNotAhead` / `SnapshotNotAhead`：任何视图都不比已接受按键多。
- `ReaderNeverAhead`：读者按“快照 + 活日志 + 未点名 aside”计算，不会超过 `accepted - mem`。

结果：

| 配置 | 结果 |
|------|------|
| fixed（`DeleteMode = "after-absorbed"`） | 通过；131 生成 / 50 可达，深度 12 |
| `DeleteMode = "before-absorbed"` | `DurableEqualsAccepted` 违反；24 生成 / 15 可达 |
| `DeleteMode = "double-count"`（读者重放被点名的 aside） | `ReaderNeverAhead` 违反；约 14 可达 |

第一条反例就是旧压缩的真实事故：先删日志、后写快照，rename 之后写进旧 inode 的记录随删除一起消失。第二条是读者侧的对称错误：快照已经吸收了 aside，再回放一次就翻倍。

## 模型三：KeyfreqCompact

对应 `keyfreq--compact-move`、`keyfreq--compact-commit`、`keyfreq--compact-finish`。

状态：日计数 `day`、月计数 `month`、暂存日计数 `stageDay`、暂存旧月计数 `stageOld`，以及 `touched`、`moved`、`written`、`cleaned` 四个阶段集合。

动作：`MoveDay`（日文件进暂存）、`MoveCoarse`（月归档进暂存的 `.old`）、`Commit`（从 `.old` 与暂存日文件写月归档）、`Delete`（写成功后删暂存）。

常量 `CommitMode`：

- `"assign"`：`month := stageOld + stageDay`，重复执行得到同一结果；
- `"add"`：`month := month + stageOld + stageDay`，第一次看起来对，崩溃后重跑就翻倍。

不变量：

- `NoAccumulation`：写过的月归档等于 `.old` 与暂存之和，重复 commit 不叠加。
- `ReportNeverDoubles`：可读层总和不超过输入。
- `LayersDisjoint`：本次生成的月归档存在时，其日文件已清零。
- `NoLoss`：任何时刻各层总和不少于输入。
- `AfterFinishExact`：暂存区为空时，各层总和恰好等于输入。

结果：

| 配置 | 结果 |
|------|------|
| fixed（`CommitMode = "assign"`） | 通过；176 生成 / 49 可达，深度 11 |
| `CommitMode = "add"` | `NoAccumulation` 违反；74 生成 / 29 可达 |

模型把“崩溃后重跑”显式建了出来：`moved` 集合在崩溃后仍然保留，`Commit` 可以再次执行。赋值写收敛，加法写发散。

## 模型四：KeyfreqLock

对应 `keyfreq-file-claim-lock`、`keyfreq-file-release-lock`、`keyfreq-file-is-unlocked`、`keyfreq--with-file-lock`、`keyfreq--log-compact`。

锁的职责已收缩到压缩：保存只追加一行，不需要互斥。模型里 `Append` 永远可用且不改变状态，就是这个事实的写法。

状态：`fileExists`、`thinksHeld[p]`、`compacting[p]`、`alive[p]`。

动作：`Append`（不取锁）、`Acquire`、`Compact`（持锁进入压缩）、`FinishCompact`、`Die`、`StaleReclaim`、`ReleaseOwn`（只释放自己的锁）、`ReleaseAny`（任何人都能删锁文件——缺陷）。

不变量：

- `MutualExclusion`：两个活进程不会同时认为自己持锁。
- `AtMostOneCompaction`：不会有两个进程同时压缩。
- `CompactionImpliesHeld`：压缩一定发生在本进程持有的锁之下。
- `FileHasOwner`：锁文件存在时必有记录的所有者。

结果：

| 配置 | 结果 |
|------|------|
| fixed（`ReleaseMode = "owner"`） | 通过；65 生成 / 20 可达 |
| `ReleaseMode = "any"` | `MutualExclusion` 违反；44 生成 / 20 可达 |

反例：A 认领 → B 无条件删锁 → B 再认领 → A、B 都活着且都认为自己持锁。修复后释放前比较锁内 PID，删除失败也容忍文件已缺失。

## 模型五：KeyfreqModes

对应 `keyfreq-mode`、`keyfreq-autosave-mode` 的开关组合。TLA 版本没有单独建这个模块，Python 版补上，因为“钩子引用计数”本身就是一个小型状态机。

状态：`modeOn`、`autosaveOn`、`preHook`、`killHook`、`timer`、`advice`、`lastKeys`。

动作：`ToggleMode`、`ToggleAutosave`、`RecordKey`。关键守卫是关闭时只移除“没有另一个模式还需要”的东西。

不变量：

- `PreHookIffMode`：`pre-command-hook` 只在 `keyfreq-mode` 开启时安装。
- `KillHookIffEither`：只要任一模式还开着，`kill-emacs-hook` 就必须在。
- `TimerIffAutosave`、`AdviceIffMode`。
- `NoStaleKeys`：模式关闭后 `lastKeys` 必须为 `NIL`。

结果：

| 配置 | 结果 |
|------|------|
| fixed | 通过；6 可达 |
| autosave 关闭时无条件摘钩子 | `KillHookIffEither` 违反；8 可达 |
| 模式关闭后保留 `lastKeys` | `NoStaleKeys` 违反；7 可达 |

## 模型六：KeyfreqIndex

对应本轮引入的 keymap 反向索引：`keyfreq--keymap-index`、`keyfreq--keymap-chain`、`keyfreq--where-is-sequences`、`keyfreq-html-v2` 里对 `keyfreq--keymap-index-cache` 的两次清空。

动机是性能：`where-is-internal` 每次调用都扫整个 keymap，报告里 142 个 mode × 约 12 个命令 ≈ 1700 次全表扫描。改成每个 keymap 建一次“命令 → 键序列”的反向索引，解析顺序仍是“自身的 keymap → `keymap-parent` 链 → `global-map`”，和 `where-is-internal` 一致。

索引是缓存，缓存叠在可变状态上就是报告出错的经典位置。模型的三条约束：

- 索引在每个报告**开始时**丢弃，上一次运行记录下的任何东西都不会被这一次服务；
- 报告内不会重新绑定按键——报告是同步的 Emacs Lisp，中间不跑用户命令，所以构建索引时的 keymap 就是整个报告期间的 keymap；
- 于是构建后的快照永远等于现场解析。

状态：`local`（各 mode 自身 keymap）、`glob`（global-map）、`cached`（哪些 mode 已建索引）、`snap`（建索引时记下的快照）、`inReport`。

动作：`Start`、`Build(m)`、`End`、`Abort`（报告中途抛错，跳过收尾清空）、`Rebind`、`RebindGlobal`。`Rebind` 只在报告外允许，这正是上面第二条约束的写法。

不变量 `AuditMatches`：报告进行中，每个 (mode, command) 的“服务值”等于现场解析值。它只在报告内断言——`Abort` 可能留下陈旧缓存，那无害的前提恰好是下次 `Start` 会清空它。

| 配置 | 结果 |
|------|------|
| fixed（`ClearAtStart = ClearAtEnd = TRUE`） | 通过；1180 可达 |
| 从不清空（`ClearAtStart = ClearAtEnd = FALSE`） | `AuditMatches` 违反；第一次报告建好的索引，在跨报告改键之后仍然被服务 |

反例：Start → Build(m1) → End → Rebind(m1,c1,k2) → Start → 服务值仍是 k1。

## 属性测试：F/G 两类

报告周期和前端不是状态机，穷举状态没有意义；它们的风险是“聚合算错”和“文本没转义”。`test/keyfreq-property-tests.el` 用确定性随机输入覆盖这两类：

- 合并是加法：A 文件并入 B 后，每个键的计数恰为 A+B（40 组）。
- 保存往返：内存表写入再读回，计数逐个相等（40 组）。
- JSON 无损：编码再解析，命令/模式对与计数完全还原（30 组）。
- 年快照互斥：两个年归档生成报告后，各年快照求和等于归档总量（10 组）。
- HTML 转义：任意含 `<>&"` 的命令名转义后不残留标记（30 组）。
- 快速格式化等价：`mapconcat single-key-description` 与 `key-description` 在字符、组合键、功能键上逐项一致。

## 模型的边界

- 常量刻意取小：2 个 mode、2 条命令、2 个按键、3 次按键、4 天 / 2 个月、2 个进程。TLC 在这些范围内是**穷举**，不是随机采样；状态空间随常量增长，但缺陷都是短反例，小范围足够暴露。
- 模型抽象掉了文件内容格式、Emacs 钩子的具体实现和计时器精度，只保留“谁先写、写失败后怎么办、谁删了什么”这些决定正确性的顺序。
- `KeyfreqStore` 的活性属性依赖弱公平性假设：只要保存动作持续可用，它最终会发生。这对应 autosave timer 会一直触发；如果 Emacs 永久空闲且 timer 被关掉，活性属性不再成立，这是环境假设，不是代码缺陷。
- 模型通过不等于代码证明。`docs/state-machines.md` 里的 ERT 测试负责把模型中的每条转移固定到真实 Emacs 行为；两层证据合起来才完整。

## 与代码的对应

| 模型 | 代码入口 |
|------|----------|
| `KeyfreqCapture` | `keyfreq-pre-command-hook` (758)、`keyfreq--record-keys` (803)、`keyfreq--record-prompt` (714) |
| `KeyfreqStore` | `keyfreq-table-save`、`keyfreq--log-append`、`keyfreq--log-compact-1`、`keyfreq--log-fold` |
| `KeyfreqCompact` | `keyfreq--compact-move` (1600)、`keyfreq--compact-commit` (1518)、`keyfreq--compact-finish` (1571) |
| `KeyfreqLock` | `keyfreq-file-claim-lock`、`keyfreq-file-is-unlocked`、`keyfreq--with-file-lock`、`keyfreq--log-compact` |
| `KeyfreqIndex` | `keyfreq--keymap-index`、`keyfreq--keymap-chain`、`keyfreq--where-is-sequences`、`keyfreq--where-is-string`、`keyfreq-html-v2` |
