# keyfreq 的 TLA+ 验证模型

这套模型用 TLA+（Leslie Lamport 发明的时序逻辑规范语言）描述 keyfreq 里四组容易出错的状态机，再用 TLC 穷举所有可达状态和交错。每个模型都有两个配置：

- **fixed**：修复后的设计，必须报告 `No error has been found`；
- **buggy**：把修复前的行为作为一个常量开关打开，必须报告指定不变量被违反。

这样模型同时证明了两件事：修复后的设计在穷举范围内没有漏洞，而模型确实能抓住真实的漏洞，不是一套永远通过的摆设。

## 目录

```
verify/
├── run-checks.sh           # 不需要 Java：ERT 五套 + 纯 Python 模型；有 jar 时顺带跑 TLC
├── run-tlc.sh              # 只跑 TLC（需要 Java）
├── py/
│   └── modelcheck.py       # 纯 Python 显式状态模型检验器，零依赖
└── tla/
    ├── KeyfreqCapture.tla  # 按键采集：每命令一次、归属正确、prompt 一次
    ├── KeyfreqStore.tla    # 保存事务：归档完整、脏 rollup 最终修复
    ├── KeyfreqCompact.tla  # 压缩：不累加、不翻倍、层间不重叠
    ├── KeyfreqLock.tla     # 文件锁：互斥、只释放自己的锁
    └── *.cfg               # 每个模块的 fixed / buggy 配置
```

## 不装 Java 的验证方式

TLA+ 本身离不开 JVM：TLC 和 Apalache 都跑在 Java 上，没有纯 Python 或纯 JS 的官方模型检验器。所以不装 Java 有两条路：

1. **换检验器，用同一套模型**：`verify/py/modelcheck.py` 是一个零依赖的显式状态模型检验器，把四个 `.tla` 模块逐行移植成 Python，并额外补了一个未进 TLA 的模式生命周期模型，在同样的常量下穷举同样的状态空间，检查同样的不变量，并对 `dirty ~> ~dirty` 做弱公平性下的公平回路搜索。
2. **只跑回归测试**：`test/*.el` 五套 ERT 不需要任何外部工具。

推荐第一条，因为它保留了“穷举所有交错”的性质，而不只是几个固定场景：

```sh
python3 verify/py/modelcheck.py           # 十二次运行，约 1 秒
python3 verify/py/modelcheck.py --trace   # 打印反例路径
./verify/run-checks.sh                    # ERT + Python 模型（有 jar 时加跑 TLC）
```

移植的可信度靠两件事保证，而不是靠“看起来像”：

- **状态数必须与 TLC 完全一致**：fixed 配置的可达状态数分别是 13210 / 20 / 49 / 12，`modelcheck.py` 把这四个数字写死成断言，移植一旦走样就会失败；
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

对应 `keyfreq--save-locked`、`keyfreq--save-keys`、`keyfreq--nothing-to-save-p`、`keyfreq--rollup-dirty-p`。

状态：`accepted`（已接受按键）、`mem`（内存计数）、`keysMem`（内存按键）、`day`（日归档）、`keyday`（按键日归档）、`rollup`（总表）、`keyfile`（按键总表）、`dirty`。

动作：`Press`（计数进内存）、`Save`（先写日归档，再写总表；总表可失败并置脏）、`Repair`（从日归档重建总表）、`Skip`（空闲 tick）。

不变量与活性：

- `ArchiveComplete`：`day + mem = accepted`，没有计数只存在于易失内存。
- `CleanRollupExact`：不脏时总表等于日归档。
- `RollupNotAhead`：总表永远不领先于日归档。
- `KeyRollupExact`：按键总表等于按键日归档。
- `DirtyIsRepaired`：`dirty ~> ~dirty`，脏标记最终被清掉。

结果：

| 配置 | 结果 |
|------|------|
| fixed（`RollupFails = TRUE`、`RepairEnabled = TRUE`） | 通过；47 生成 / 20 可达 |
| `RepairEnabled = FALSE` | `DirtyIsRepaired` 违反；23 生成 / 10 可达 |

反例路径：计数 → 保存 → 总表写失败但日归档成功 → 内存清空、`dirty = TRUE` → 之后不再有新按键 → 旧的 `keyfreq--nothing-to-save-p` 认为“无事可做”，永不重建，脏标记永久停留。修复后，脏标记本身就算“有活要干”。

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

对应 `keyfreq-file-claim-lock`、`keyfreq-file-release-lock`、`keyfreq-file-is-unlocked`、`keyfreq--with-file-lock`。

状态：`fileExists`、`thinksHeld[p]`（每个进程是否认为自己持锁）、`alive[p]`。

动作：`Acquire`、`Die`（持锁进程死亡，留下锁文件）、`StaleReclaim`（确认 PID 已死后回收）、`ReleaseOwn`（只释放自己的锁）、`ReleaseAny`（任何人都能删锁文件——缺陷）。

不变量：

- `MutualExclusion`：两个活进程不会同时认为自己持锁。
- `FileHasOwner`：锁文件存在时必有记录的所有者（所有者可能已死，这正是陈旧锁回收的入口）。

结果：

| 配置 | 结果 |
|------|------|
| fixed（`ReleaseMode = "owner"`） | 通过；27 生成 / 12 可达 |
| `ReleaseMode = "any"` | `MutualExclusion` 违反；25 生成 / 15 可达 |

反例：A 认领锁 → B 无条件删掉锁文件（B 并不是所有者）→ B 再认领 → A、B 都活着且都认为自己持锁。修复后的代码在释放前比较锁内 PID，删除失败也容忍文件已缺失。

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
| `KeyfreqCapture` | `keyfreq-pre-command-hook` (400)、`keyfreq--record-keys` (444)、`keyfreq--record-prompt` (355) |
| `KeyfreqStore` | `keyfreq-table-save` (2482)、`keyfreq--save-locked` (2391)、`keyfreq--save-keys` (488) |
| `KeyfreqCompact` | `keyfreq--compact-move` (1284)、`keyfreq--compact-commit` (1202)、`keyfreq--compact-finish` (1255) |
| `KeyfreqLock` | `keyfreq-file-release-lock` (2105)、`keyfreq-file-is-unlocked` (2110)、`keyfreq--with-file-lock` (2120) |
