# keyfreq 的隐式状态机

keyfreq 没有显式的状态机框架，但它的行为由若干组变量和钩子共同决定：命令循环里的上一次按键、内存里的计数表、日归档、总表、锁文件、模式开关、压缩暂存区，以及报告页上的筛选参数。这些组合就是系统真正的状态；改一个变量，后续可走的路径就变了。

本文把其中七组互相独立的隐式状态机拆开写清楚，并给出每条“指令 → 转移”的守卫条件。TLA+ 模型在 `verify/tla/` 下逐一对应，行号以当前工作树为准。

## 总览

| # | 状态机 | 状态变量 | 持久化位置 | TLA+ 模块 |
|---|--------|----------|------------|-----------|
| A | 按键采集 | `keyfreq--last-keys`、`keyfreq--last-mode`、`keyfreq-table`、`keyfreq-key-table` | 内存，保存时落盘 | `KeyfreqCapture.tla` |
| B | 保存事务 | `keyfreq-table`、`keyfreq-key-table`、`keyfreq--key-rollup-pending`、`keyfreq--rollup-dirty` | 日归档、`.keys` 日归档、总表、`.keys` 总表 | `KeyfreqStore.tla` |
| C | 文件锁 | 锁文件是否存在、锁内 PID、本进程 PID | `<keyfreq-file>.lock` | `KeyfreqLock.tla` |
| D | 模式生命周期 | `keyfreq-mode`、`keyfreq-autosave-mode`、钩子、timer、advice | 进程内 | `verify/py/` 的 `KeyfreqModes` |
| E | 归档分层与压缩 | 日/月/年归档、`.compact` 暂存区、`.old` 文件 | `keyfreq-daily-directory` | `KeyfreqCompact.tla` |
| F | 报告周期 | 内存表、日归档、月归档、年归档 | 只读 | 随机属性测试：年快照互斥且求和等于归档总量 |
| G | 前端交互 | 周期、模式筛选、排序键、按键来源缓存 | 浏览器内存 | 随机属性测试：HTML 转义不残留标记 |

---

## A. 按键采集

代码锚点：`keyfreq-pre-command-hook`（400）、`keyfreq--record-keys`（444）、`keyfreq--record-prompt`（355）、`keyfreq--prompt-functions`（372）。

状态：

- `keyfreq--last-keys`：上一次命令的键序列描述，`nil` 表示没有可配对的键。
- `keyfreq--last-mode`：上一次命令执行前所在缓冲区的 `major-mode`。
- `keyfreq-table`：`(MODE . COMMAND) → 次数`。
- `keyfreq-key-table`：`(MODE COMMAND KEYS) → 次数`。
- `keyfreq--prompt-advised`：当前实际挂了 advice 的读键函数列表。

每个命令都会走一次 `pre-command-hook`，转移顺序固定：

| 序号 | 触发 | 守卫 | 动作 |
|------|------|------|------|
| A1 | 任意命令，进入 `pre-command-hook` | `keyfreq-record-keys` 非 nil，且 `keyfreq--last-keys` 非空，且 `real-last-command` 是符号 | 把 `(last-mode real-last-command last-keys)` 计入 `keyfreq-key-table` |
| A2 | 同上 | `keyfreq-record-keys` 非 nil | `last-keys ← key-description(this-command-keys)` |
| A2' | 同上 | `keyfreq-record-keys` 为 nil | `last-keys ← nil`（不保留关闭前的残值） |
| A3 | 同上 | `real-last-command` 是符号且未被排除 | `counts[last-mode 或 major-mode][command] += 1` |
| A4 | 同上 | 无 | `last-mode ← major-mode`（命令将要运行的缓冲区） |
| A5 | 提示函数读键 | 该函数在 `keyfreq--prompt-advised` 中 | 以当前 `major-mode` 和 `keyfreq-prompt-command` 计入一次按键 |

不变量：

- **每个命令恰好计数一次**：A3 在每次命令循环只执行一次，排除规则只影响是否计数，不影响推进。
- **键与命令配对正确**：A1 用的是上一条命令的 `last-mode` 和 `last-keys`；A4 在本条命令计数之后才更新，二者不会错位。
- **提示键恰好一次**：`read-key` 在新版 Emacs 是 primitive，旧版是 Lisp 且内部调用 `read-event`。因此 advise 集合必须按 `subrp` 动态决定，否则同一个事件会被内外两层各计一次。

---

## B. 保存事务

代码锚点：`keyfreq-table-save`（2482）、`keyfreq--save-locked`（2391）、`keyfreq--save-keys`（488）、`keyfreq--archive-day`（1060）、`keyfreq--write-rollup`（2375）、`keyfreq--nothing-to-save-p`（2472）。

状态：

- `table`：尚未归档的计数增量。
- `key-table`：尚未归档的按键增量。
- `key-rollup-pending`：已进日归档、但尚未并进 `.keys` 总表的增量。
- `rollup-dirty`：总表已知落后于日归档时，记录总表的绝对路径。
- 磁盘四层：日归档（权威）、`.keys` 日归档、总表（物化视图）、`.keys` 总表。

转移：

| 触发 | 守卫 | 动作 |
|------|------|------|
| autosave / `kill-emacs` / `keyfreq-save-now` | 有计数、有按键、有待重试的 key rollup，或 `rollup-dirty` 为真 | 进入保存 |
| 进入保存 | 文件锁可用 | 加锁；否则 `mustsave` 有限重试，非强制保存直接放弃 |
| 加锁后 | `rollup-dirty` 为真 | 先从日归档重建总表；失败只报错，继续 |
| 加锁后 | 今天还没尝试过压缩，且配置了保留期 | 尝试压缩一次；失败不阻塞保存，当天不再重试 |
| 过滤后 `pending` 为空 | — | 清空 `table`，仍调用 `keyfreq--save-keys`，不让按键增量留在内存 |
| 写日归档 | 成功 | 增量已持久化，可以清 `table` |
| 写日归档 | 失败 | 保留 `table`，下次重试；绝不重复归档 |
| 写 `.keys` 日归档 | 成功 | 清 `key-table`，把增量挪进 `key-rollup-pending` |
| 写 `.keys` 日归档 | 失败 | 保留 `key-table`，下次重试 |
| 写总表 | 成功 | 清 `rollup-dirty` |
| 写总表 | 失败，但有日归档 | 设置 `rollup-dirty`，清 `table`（日归档已权威） |
| 写总表 | 失败，且无日归档 | 保留 `table`，因为没有第二份副本 |

不变量：

- **归档完整**：`日归档 + 内存增量 = 已接受按键`。
- **干净的总表等于日归档**；脏标记存在时允许暂时落后，但最终必须修复。
- **总表不领先于日归档**：写入顺序永远是日归档在前。
- **脏 rollup 最终被修复**：即使没有新按键，空闲的 autosave 也要把 `dirty` 视为“有活要干”。

---

## C. 文件锁

代码锚点：`keyfreq-file-owner`（2086）、`keyfreq-file-claim-lock`（2099）、`keyfreq-file-release-lock`（2105）、`keyfreq-file-is-unlocked`（2110）、`keyfreq--with-file-lock`（2120）。

状态：`未锁` / `本进程持有` / `其它活进程持有` / `锁内 PID 已死（陈旧锁）`。

| 触发 | 守卫 | 动作 |
|------|------|------|
| 任何保存前 | 锁文件不存在 | 视为未锁 |
| 任何保存前 | 锁文件存在，PID 在 `list-system-processes` 中，且不是本进程 | 视为他人持有 |
| 任何保存前 | 锁文件存在，PID 不在进程表中 | 删除陈旧锁，再视为未锁 |
| 认领 | 锁文件不存在 | 以 `excl` 原子创建并写入本进程 PID |
| 认领后校验 | 锁内 PID 不等于本进程 | 放弃，`mustsave` 时有限重试 |
| 释放 | 锁内 PID 等于本进程 | 删除锁文件；文件已被他人清掉时容忍缺失 |
| 释放 | 锁内 PID 不是本进程 | 不动他人的锁 |

不变量：

- **互斥**：两个活进程不会同时认为自己持有锁。
- **锁文件必有记录所有者**（所有者可能已死，这正是陈旧锁回收的入口）。
- **释放只清自己的锁**：无条件释放会让认领失败者删掉赢家的锁，随后第三个进程又能认领，互斥被破坏。

---

## D. 模式生命周期

代码锚点：`keyfreq-mode`（136）、`keyfreq-autosave-mode`（2690）、`keyfreq-autosave--do`（2717）、`keyfreq-mustsave--do`（2722）。

状态：`keyfreq-mode` 开关、`keyfreq-autosave-mode` 开关、`pre-command-hook` 是否安装、`kill-emacs-hook` 是否安装、autosave timer、prompt advice 列表。

| 触发 | 守卫 | 动作 |
|------|------|------|
| 打开 `keyfreq-mode` | — | 装 `pre-command-hook`、装退出落盘钩子；`keyfreq-record-prompts` 为真时挂 advice |
| 关闭 `keyfreq-mode` | autosave 仍开 | 只摘 `pre-command-hook` 和 advice，保留退出钩子 |
| 关闭 `keyfreq-mode` | autosave 也关 | 摘 `pre-command-hook`、退出钩子、advice，并立即强制保存 |
| 打开 autosave | — | 先取消旧 timer，再建周期 timer，装退出钩子 |
| 关闭 autosave | `keyfreq-mode` 仍开 | 强制保存，保留退出钩子 |
| 关闭 autosave | `keyfreq-mode` 也关 | 强制保存，摘退出钩子 |
| 退出 Emacs | 退出钩子在 | 强制保存，锁忙则有限等待后放弃 |

不变量：**退出钩子的引用计数正确**——两个模式共用同一个钩子函数，任何一方关闭都不能把另一方的退路删掉。

---

## E. 归档分层与压缩

代码锚点：`keyfreq--compact-move`（1284）、`keyfreq--compact-commit`（1202）、`keyfreq--compact-finish`（1255）、`keyfreq--compact-locked`（1325）。

状态：日归档、月归档、年归档、`.compact` 暂存区（按 tier 分子目录）、`<period>.old.<ext>`、暂存区内的日/月文件。

一次压缩的转移：

| 阶段 | 守卫 | 动作 |
|------|------|------|
| 恢复 | 暂存区存在 | 先 `compact-finish`，把上次中断留下的东西折进粗粒度归档 |
| 移动日文件 | 文件名早于 cutoff | 日文件 `rename` 到暂存区；对应月归档若存在，也 `rename` 成 `.old` |
| 写月归档 | 该月所有日文件都已进暂存区 | 先读 `.old`，再读暂存日文件，**赋值**写入月归档 |
| 删除 | 月归档写成功 | 删除暂存日文件和 `.old`；写失败则一个都不删 |
| 移动月文件 | 月文件名早于 cutoff | 月文件移入年 tier 暂存区，对应年归档移成 `.old` |
| 写年归档 | 该年所有月文件都已进暂存区 | 与月归档相同的“先 `.old` 后暂存、赋值写入” |
| 收尾 | 暂存目录为空 | 删除空目录；非空则留给下次 |

不变量：

- **不累加**：重复执行 commit 得到同一组计数，而不是把计数加两遍。
- **报告不翻倍**：可读层（日 + 月 + 年）之和不超过输入总量。
- **层间不重叠**：本次生成的月归档存在时，其日文件必须已清零。
- **完成后精确**：暂存区为空时，所有计数恰好落在某个可读层，总量等于输入。

---

## F. 报告周期

代码锚点：`keyfreq--report-snapshots`（1508）、`keyfreq--rebuild-rollup-locked`（1446）、`keyfreq--recent-archives`（约 1080）。

状态：只读快照，不改变持久层。报告周期决定读哪些层：

| 周期 | 数据来源 |
|------|----------|
| now | 内存表 + 当前总表 |
| today | 今日日归档 |
| 最近 7 / 30 天 | 对应日归档，缺失的日子跳过 |
| 年 / 全部 | 年归档 + 月归档 + 日归档，按层汇总 |

约束：压缩的 cutoff 必须保证“最近 30 天”所需的日文件仍在；`keyfreq--compact-days` 会拒绝小于 30 的保留期，否则报告层会读不到数据。

---

## G. 前端交互

代码锚点：`script.js` 的 `boot`（927）、`render`（1021）、`refreshModeStats`（776）、`periodModeCounts`（737）、`buildPeriodKeys`（605）。

状态：当前周期（`now` / `today` / 7 天 / 30 天 / 年）、模式筛选（`all` 或具体 mode）、表格排序键（`table.dataset.sortKey`）、周期按键缓存 `periodKeyCache`。

| 触发 | 守卫 | 动作 |
|------|------|------|
| 切换周期 | 周期在 `periodIndex` 中 | 重算该周期的 mode 统计；按键优先用该周期的 `keyRows` |
| 切换模式 | mode 名在 `names` 中 | 只保留该 mode 的行；`all` 不过滤 |
| 点击表头 | — | 改 `sortKey`，重排当前表 |
| 首次需要某周期按键 | 缓存未命中 | `buildPeriodKeys` 建缓存；无 `keyRows` 时回退到总表按键分布 |

这一层不持久化，也不参与 TLA+ 模型；它的错误表现为展示口径不一致，不会写坏数据。

---

## 指令 → 转移总表

| 用户/系统指令 | 进入的状态机 | 关键守卫 | 结果 |
|---------------|--------------|----------|------|
| 执行任意命令 | A | 未被排除 | 计数 +1，推进 `last-keys`/`last-mode` |
| 在 prompt 中按键 | A | 读键函数已 advise | 以 prompt 命令计数一次 |
| `M-x keyfreq-autosave-mode` | D → B | 开关状态 | 建/停 timer，可能立即保存 |
| `M-x keyfreq-mode` | D | 两个模式的开关组合 | 装/摘钩子与 advice，关闭时落盘 |
| 退出 Emacs | D → B → C | 退出钩子存在、锁可用 | 强制保存；锁忙有限重试 |
| autosave timer 到期 | B → C | 有活要干 | 加锁保存；脏 rollup 也算有活 |
| `M-x keyfreq-save-now` | B → C | 锁可用 | 强制保存 |
| `M-x keyfreq-compact-archives` | E → C | 保留期 ≥ 30 | 移动、写粗粒度归档、删除暂存 |
| 打开报告页 | F → G | 周期/模式合法 | 从对应层汇总，不写盘 |
| 切换周期/模式/排序 | G | 值在索引中 | 只重绘，不改数据 |

---

## 快速计数路径（2026-12-06）

默认 `keyfreq-fast-counting` 为 t，且 `keyfreq-table` 仍是初始表对象时启用。
它把每个按键的最热路径压缩成整数运算，状态如下：

| 当前状态 | 事件 | 下一状态 | 条件 | 动作 |
|----------|------|----------|------|------|
| 空闲 | `pre-command-hook`，self-insert、同 mode、同键、同每事件字符数 | 同一游程 | 与 run 签名相同 | `run-invocations++` |
| 运行中 | `pre-command-hook`，签名不同 | 新游程 | 任意不同 | 先 flush 旧游程，再开新游程 |
| 运行中 | 查询/保存/重置/导出 | 空闲 | — | `keyfreq--fast-flush` |
| 任意 | 命令容量耗尽 | 扩容 | 新命令 id ≥ 容量 | 所有 mode 行翻倍 |
| 任意 | `keyfreq-reset` | 空闲 | — | 清空 id、游程、journal、两张表 |

两个口径共用同一个事件：`keyfreq-table` 加 1 次调用，
`keyfreq-char-table` 加该事件插入的字符数。`C-u 5 a` 是 1 次调用 / 5 字符；
连按五次 `a` 是 5 次调用 / 5 字符，游程签名中的 `inserted-count` 与原始键向量
把二者分开。flush 把游程物化成 `(mode command key-description)` 写入
`keyfreq-key-table`，字符数写入 `keyfreq-char-table`。

落盘仍是兼容的 sexp checkpoint（`keyfreq-file`），字符总数写在同一目录的
`keyfreq-file.chars` 旁路文件；保存时覆盖为累计值，加载时合并。
旧的统计文件不需要迁移，读取逻辑不变，因此历史计数不会丢失。

---

## 模型发现的缺陷与修复

| 缺陷 | 模型中的反例 | 修复 | 回归测试 |
|------|--------------|------|----------|
| 旧版 `read-key` 被内外两层 advice 重复计数 | `Guard = FALSE` 时 `PromptCountedOnce` 违反 | 按 `subrp` 决定 advise 集合（`keyfreq--prompt-functions`），禁用时按记录列表精确移除 | `keyfreq-ert-prompt-key-is-counted-exactly-once`、`keyfreq-ert-old-read-key-is-not-advised-twice` |
| 关闭 autosave 时误删 `keyfreq-mode` 的退出钩子 | 模式组合状态下的钩子引用丢失 | 仅当两个模式都关时才移除 | `keyfreq-ert-autosave-off-keeps-keyfreq-exit-flush` |
| 脏 rollup 饥饿：无新计数时永不重建 | `RepairEnabled = FALSE` 时 `DirtyIsRepaired` 违反 | `keyfreq--nothing-to-save-p` 把脏 rollup 视为有活 | `keyfreq-ert-dirty-rollup-is-repaired-without-new-presses` |
| 损坏的日归档永久阻塞保存 | 归档合并失败后每次重试都失败 | `keyfreq--merge-archive-file` 备份、抢救可读前缀、重写 | `keyfreq-ert-damaged-daily-archive-does-not-block-saving` |
| 原子写把符号链接替换成普通文件 | 保存后链接消失 | `keyfreq--write-file` 写 `file-truename` | `keyfreq-ert-symlinked-keyfreq-file-stays-a-symlink` |
| `keyfreq-show` 带参数时标签用当前 mode | 标签与实际统计不符 | 改用 `major-mode-symbol` | 由既有 show 测试覆盖 |
| JSON 未固定编码 | 非 UTF-8 locale 下写出乱码 | 绑定 `coding-system-for-write` 为 `utf-8-unix` | 由既有 HTML 测试覆盖 |
| 关闭 `record-keys` 后残留 `last-keys` 配错 | 重新打开后第一条命令配到旧键 | 关闭时置 `nil` | `keyfreq-ert-stale-last-keys-do-not-survive-record-keys-off` |
| 关闭 `record-keys` 导致已记录键不落盘 | 关闭前的按键永远丢失 | `keyfreq--save-keys` 去掉外层门禁 | `keyfreq-ert-keys-recorded-before-the-option-was-off-are-saved` |
| 无条件释放锁可能删掉他人的锁 | `ReleaseMode = "any"` 时 `MutualExclusion` 违反 | 释放前校验锁内 PID；删除容忍文件已缺失 | `keyfreq-ert-release-lock-leaves-a-foreign-lock-alone` |
| 压缩 commit 用“加”而非“赋值” | `CommitMode = "add"` 时 `NoAccumulation` 违反 | 代码始终先读 `.old` 与暂存文件再赋值写目标 | 由 `KeyfreqCompact.tla` 验证；文件级行为由既有归档测试覆盖 |

TLA+ 模型和 ERT 测试是两层证据：模型在有限状态空间里穷举交错，测试在真实 Emacs 里固定具体行为。模型通过不代表代码一定正确，但它把“所有可能的执行顺序”压到了可检查的规模。

## 怎么验证

```sh
./verify/run-checks.sh                  # ERT 三套 + 纯 Python 模型检验，不需要 Java
python3 verify/py/modelcheck.py --trace # 只跑模型，打印反例路径
TLA_JAR=/path/to/tla2tools.jar ./verify/run-tlc.sh   # 有 Java 时用 TLC 复核
```

TLA+ 的官方检验器都跑在 JVM 上，所以另写了一个零依赖的 Python 显式状态检验器来移植同一套模型；它用“fixed 配置的可达状态数必须与 TLC 完全一致”作为移植不走样的硬断言。细节见 `verify/README.md`。
