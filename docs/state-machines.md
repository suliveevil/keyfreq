# keyfreq 的隐式状态机

keyfreq 没有显式的状态机框架，但它的行为由若干组变量和钩子共同决定：命令循环里的上一次按键、内存里的计数表、日归档、总表、锁文件、模式开关、压缩暂存区，以及报告页上的筛选参数。这些组合就是系统真正的状态；改一个变量，后续可走的路径就变了。

本文把其中七组互相独立的隐式状态机拆开写清楚，并给出每条“指令 → 转移”的守卫条件。TLA+ 模型在 `verify/tla/` 下逐一对应，行号以当前工作树为准。

## 总览

| # | 状态机 | 状态变量 | 持久化位置 | TLA+ 模块 |
|---|--------|----------|------------|-----------|
| A | 按键采集 | `keyfreq--last-keys`、`keyfreq--last-mode`、`keyfreq-table`、`keyfreq-key-table` | 内存，保存时落盘 | `KeyfreqCapture.tla` |
| B | 保存事务 | `keyfreq-table`、`keyfreq-key-table`、`keyfreq-char-table`、`--char-logged`、`--archive-pending` | 追加日志、快照、日归档、`.keys` | `KeyfreqStore.tla` |
| C | 压缩锁 | 锁文件是否存在、锁内 PID、本进程 PID | `<keyfreq-file>.lock` | `KeyfreqLock.tla` |
| D | 模式生命周期 | `keyfreq-mode`、`keyfreq-autosave-mode`、钩子、timer、advice | 进程内 | `verify/py/` 的 `KeyfreqModes` |
| E | 归档分层与压缩 | 日/月/年归档、`.compact` 暂存区、`.old` 文件 | `keyfreq-daily-directory` | `KeyfreqCompact.tla` |
| F | 报告周期 | 内存表、日归档、月归档、年归档 | 只读 | 随机属性测试：年快照互斥且求和等于归档总量 |
| G | 前端交互 | 周期、模式筛选、排序键、按键来源缓存 | 浏览器内存 | 随机属性测试：HTML 转义不残留标记 |

---

## A. 按键采集

代码锚点：`keyfreq-pre-command-hook`（758）、`keyfreq--record-keys`（803）、`keyfreq--record-prompt`（714）、`keyfreq--prompt-functions`（730）。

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

## B. 保存事务：日志 + 快照

代码锚点：`keyfreq-table-save`（3668）、`keyfreq--log-append`（2982）、`keyfreq--log-replay-into`（3073）、`keyfreq--log-compact`（3242）、`keyfreq--log-compact-1`（3186）、`keyfreq--log-fold`（3140）、`keyfreq--archive-logged-deltas`（3635）、`keyfreq--log-maintenance`（3611）、`keyfreq--log-record`（2951）、`keyfreq--key-file`（791）、`keyfreq--key-daily-file`（1340）。

状态：

- `table`：尚未写进日志的计数增量。
- `key-table`：已按、但尚未折进 `.keys` 的按键增量；日志里的 key 行在折进 `.keys` 后从这里逐条减去。
- `char-table` 与 `--char-logged`：字符累计值，以及“已写进日志”的副本；两者之差就是本次要追加的字符增量。
- `--archive-pending` / `--archive-keys-pending`：已进日志、但日归档写失败的增量，下次保存补写。
- 磁盘三层：**日志**（唯一权威、只追加）、**快照**（`keyfreq-file`，仅在压缩时重写）、**日归档 / `.keys`**（物化视图，additive）。

转移：

| 触发 | 守卫 | 动作 |
|------|------|------|
| autosave / `kill-emacs` / `keyfreq-save-now` | 任何情况 | 先 `fast-flush`，再做每日维护（脏 rollup 重建、保留期压缩），**不取锁** |
| 计算增量 | — | 计数差、字符差、按键差三份 delta |
| 三份 delta 全为空 | 还有归档 leftover | 清空 `table`，重试 leftover，返回 t |
| 三份 delta 全为空 | 无 leftover | 清空 `table`，返回 t |
| 写日志 | 成功（一行 JSON 落到 `O_APPEND`） | 清空 `table`；写日归档（失败则留在 `--archive-pending`）；返回 t |
| 写日志 | 失败 | `table` 原样保留，返回 nil；调用方不得宣称已保存 |
| 日志行数 > `keyfreq-log-compact-records` | — | 尝试压缩；失败只报错 |
| 压缩 | 日志不存在 | 直接 t |
| 压缩 | 锁被他人持有 | 跳过，返回 nil（日志仍可读，不阻塞保存） |
| 压缩持锁 | 日志存在 | ① `rename` 成 `<log>.compacting-<stamp>`；② 反复读 aside 直到大小稳定；③ `--log-fold` 写快照并在头部写下 `;; keyfreq-absorbed: <aside>`；④ 静置两轮 10 ms，只折入新增的尾部；⑤ 删除 aside |

不变量：

- **持久等价**：`快照 + 活日志 + 未被快照点名的 aside + 内存 = 已接受按键`，在 rename 与写快照之间也成立。
- **不重复计数**：快照头部点名的 aside 只删不回放；尾部增量只按“新增条数”折入，绝不整份重放。
- **归档不领先**：日归档不会比“已接受按键”更多。
- **崩溃只丢最后 2 秒**：日志落盘即返回 t，快照落后是常态而非故障。
- **归档失败不影响返回值**：日志已经是权威副本，视图落后由 `--archive-pending` 下次补齐。

### 为什么 `.log` 与 `.keys` 是两个文件

这两个名字不是“同一条记录被拆成了两个文件”。`.log` 装的是保存时产生的东西，`.keys` 装的是计数器本身表达不了的东西。

计数器的键是 `(MODE . COMMAND)`。这个二元组说不出两个绑定里到底按的是哪一个；手打的每个字符又都表现为同一条命令 `self-insert-command`，也说不出打的是哪个字符。`this-command-keys` 在按键发生的那一刻能答出来，代价是多一个字段、键空间大得多：每个（模式，命令，按键）一条，而不是每个（模式，命令）一条。把它塞进计数器文件，既破坏旧版本仍要读的 sexp 形状，又让 All time 视图每次都要解析的那个文件膨胀。

所以形状分开，角色也分开：

| 文件 | 条目 | 写入时机 | 角色 |
|------|------|----------|------|
| `<keyfreq-file>.log` | `(MODE . COMMAND)`、`(MODE COMMAND KEYS)` | 每次保存，追加 | 日志：权威增量，计数与按键合在同一行 JSON 里 |
| `<keyfreq-file>` | `(MODE . COMMAND)` | 压缩 | 快照：全时段计数总量 |
| `<keyfreq-file>.keys` | `(MODE COMMAND KEYS)` | 压缩 | 全时段按键总量 |
| `<keyfreq-file>.chars` | `(MODE . COMMAND)` | 压缩 | 每条命令实际插入的字符数 |

一次保存只碰日志：一行 JSON，`O_APPEND`，不取锁。三个视图在日志被压缩时重建，各自只含“已折进来”的部分——此后按下的键留在内存表和日志里。

同一行同时带计数增量与按键增量（`"d"` 与 `"k"`），这两半因此不可能互相矛盾。这恰恰是旧的“三个平级文件”方案保证不了的：三个平级文件必须一起落盘，而 Emacs 做不到三个文件的原子提交。现在它们是派生视图，`.keys` 写失败或被删掉，都只是“需要重建的视图”，不是历史里的一个洞。

```mermaid
sequenceDiagram
    participant Loop as 命令循环
    participant Mem as 内存表
    participant Save as keyfreq-table-save
    participant Log as keyfreq-file.log
    participant Snap as keyfreq-file + .keys + .chars
    participant Day as keyfreq-days/日期.log + .keys
    Loop->>Mem: (模式 . 命令)，以及 (模式 命令 按键)
    Note over Save: 定时器、kill-emacs，或 M-x keyfreq-save-now
    Save->>Mem: 刷出快速计数，取三份增量
    Save->>Log: 追加一行 JSON {"d":[...],"k":[...]}
    Save->>Day: 把同一份增量并进当天
    Note over Save: 追加失败：增量留在内存，保存返回 nil
    opt 日志行数超过 keyfreq-log-compact-records
        Save->>Log: 改名为 .compacting-时间戳
        Save->>Snap: 写快照，头部点名该 aside
        Save->>Log: 只折入新增尾部，删除 aside
    end
```

日目录把这套分工下沉到“天”：`2026-10-18.log` 旁边就是 `2026-10-18.keys`，所以 `Last 7 days` 画的是那几天真的按过的键，而不是把全时段比例缩小。看目录时有两个现象值得知道：刚压缩完 `.log` 可能短暂不存在——下一次追加会重建它——而 `.keys` 视图一直都在；`keyfreq-record-keys` 为 `nil` 时按键一侧为空，计数器不受影响。

英文版见 `README.md` 的 “Why `.log` and `.keys` are two files” 一节。

## C. 压缩锁

代码锚点：`keyfreq-file-owner`、`keyfreq-file-claim-lock`、`keyfreq--with-file-lock`、`keyfreq--log-compact`。

锁的职责已经收缩：**只有压缩持锁**。保存只追加一行，两个 Emacs 在 `O_APPEND` 上的写会整行交错，不会互相覆盖，因此保存路径不排队、不重试、也不会因为“另一个 Emacs 开着”而放弃。

状态：`未锁` / `本进程持有` / `其它活进程持有` / `锁内 PID 已死或已被复用`。

| 触发 | 守卫 | 动作 |
|------|------|------|
| 压缩前 | 锁文件不存在 | 视为未锁，进入认领 |
| 压缩前 | PID 在进程表中且不是本进程，启动时间一致 | 视为他人持有，跳过压缩 |
| 压缩前 | PID 不在进程表中，或启动时间不同（PID 被复用） | 删除陈旧锁，继续认领 |
| 认领 | 锁文件不存在 | `write-region` 以 `excl` 创建，`create-lockfiles` 必须为 nil |
| 认领失败 | 锁文件随后存在 | 返回 `'held`：他人持有 |
| 认领失败 | 锁文件仍不存在 | 返回 `'failed`，错误原文存进 `keyfreq--lock-failure`；报错是“Cannot create … : <真实原因>”，绝不谎报成“not writable” |
| 释放 | 锁内 PID 等于本进程 | 删除锁文件；已被他人清掉时容忍缺失 |
| 释放 | 锁内 PID 不是本进程 | 不动他人的锁 |

不变量：

- **互斥**：两个活进程不会同时认为自己持有锁（`KeyfreqLock.tla` 的 `MutualExclusion`）。
- **压缩必持锁**：`compacting ⇒ held`（`CompactionImpliesHeld`）。
- **锁文件必有所有者**；所有者可能已死，这正是陈旧锁回收的入口。
- **保存从不因锁失败**：锁只影响压缩，锁被占用时最多让快照暂时落后。

## D. 模式生命周期

代码锚点：`keyfreq-mode`（150）、`keyfreq-autosave-mode`（3913）、`keyfreq-autosave--do`（3941）、`keyfreq-mustsave--do`（3946）。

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

代码锚点：`keyfreq--compact-move`（1600）、`keyfreq--compact-commit`（1518）、`keyfreq--compact-finish`（1571）、`keyfreq--compact-locked`（1641）。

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

代码锚点：`keyfreq--report-snapshots`（1824）、`keyfreq--rebuild-rollup-locked`（1762）、`keyfreq--recent-archives`（1395）。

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

代码锚点：`script.js` 的 `boot`（1242）、`render`（1419）、`refreshModeStats`（967）、`periodModeCounts`（920）、`buildPeriodKeys`（764）、`recordsForPeriod`（1687）、`apply`（2315）、`characterBag`（1072）、`refreshCharTable`（1128）。

状态：当前周期（`now` / `today` / 7 天 / 30 天 / 年）、模式筛选（`all` 或具体 mode）、表格排序键（`table.dataset.sortKey`）、周期按键缓存 `periodKeyCache`、周期图谱缓存 `periodRecordCache`、字符表排序键 `charSortState`。

| 触发 | 守卫 | 动作 |
|------|------|------|
| 切换周期 | 周期在 `periodIndex` 中 | 重算该周期的 mode 统计；按键优先用该周期的 `keyRows`；关系图谱用同一周期的行与按键重建节点；字符表按同一周期重建行 |
| 切换模式 | mode 名在 `names` 中 | 只保留该 mode 的行；`all` 不过滤 |
| 点击表头 | — | 改 `sortKey`，重排当前表 |
| 点击字符表表头 | — | 只改 `charSortState`，重排字符表，不传播到模式表 |
| 首次需要某周期按键 | 缓存未命中 | `buildPeriodKeys` 建缓存；无 `keyRows` 时回退到总表按键分布 |
| 首次需要某周期图谱 | 缓存未命中 | `recordsForPeriod` 从 `rows` 与 `keyRows` 建节点；无节点时收起画布并给出说明 |
| 首次需要某周期字符 | 缓存未命中 | `characterBag` 汇总该周期 self-insert 命令的单字符键；字符表缓存按周期与排除代次失效 |

这一层不持久化，也不参与 TLA+ 模型；它的错误表现为展示口径不一致，不会写坏数据。

---

## H. keymap 反向索引（2026-12-13）

代码锚点：`keyfreq--keymap-index`（2021）、`keyfreq--keymap-chain`（2047）、`keyfreq--where-is-sequences`（2062）、`keyfreq--where-is-string`（2079）、`keyfreq--real-event-p`（2011）。

状态：`keyfreq--keymap-index-cache` 是 `keymap → (命令 → 键序列)` 的哈希表，`nil` 表示不缓存。

问题：旧实现为每个 (mode, command) 调一次 `where-is-internal`，每次都要扫完整个 mode keymap、它的 parent 链和 `global-map`。真实数据下 142 个 mode × 约 12 个命令 ≈ 1700 次全表扫描，占 `keyfreq-html-v2` 一半以上时间。

| 触发 | 守卫 | 动作 |
|------|------|------|
| `keyfreq-html-v2` 开始 | — | 建空缓存表 |
| 第一次查某个 keymap | 该 keymap 未建索引 | `map-keymap` 走一遍，记下“命令 → 首个键序列” |
| 查 mode 的键 | — | 自身 keymap → `keymap-parent` 链 → `global-map`，就近命中即返回，与 `where-is-internal` 的搜索顺序一致 |
| 显式传入 keymap 列表 | 参数是列表 | 交回 `where-is-internal`：列表的语义是“只搜这些 map”，没有 parent 和 global 兜底 |
| `keyfreq-html-v2` 结束 | — | 置 `nil`，下次报告重建 |

不变量：报告期间，索引给出的键序列必须等于现场解析的结果。保证来自两条纪律——每次报告开始丢弃旧索引；报告内不重新绑定按键（报告是同步 Elisp）。`verify/tla/KeyfreqIndex.tla` 把这两条写成了 `Start` 的清空与 `Rebind` 的守卫，不变量 `AuditMatches` 在“从不清空”的配置下被违反。

实测：同一批 5110 个 (mode, command) 解析，索引 37 ms、`where-is-internal` 575 ms；整份报告 302 ms → 162 ms（`keyfreq-html`）、267 ms → 128 ms（`keyfreq-html-v2`），输出与优化前逐字节相同（仅时间戳不同）。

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
| `M-x keyfreq-save-now` | B | 总有活 | 强制追加；日志落盘即返回 t |
| `M-x keyfreq-compact-archives` | E → C | 保留期 ≥ 30 | 移动、写粗粒度归档、删除暂存 |
| 打开报告页 | F → H → G | 周期/模式合法 | 从对应层汇总，不写盘；键序列走反向索引 |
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

落盘是“追加日志 + 压缩时写快照”：每次保存往 `<keyfreq-file>.log` 追加一行
JSON，字符与按键都在同一行里；`.chars` / `.keys` 是压缩时从日志物化出来的
视图。读取 = 快照 + 活日志 + 未被快照点名的 aside，旧快照格式不变，历史计数
不需要迁移。

---

## 模型发现的缺陷与修复

| 缺陷 | 模型中的反例 | 修复 | 回归测试 |
|------|--------------|------|----------|
| 旧版 `read-key` 被内外两层 advice 重复计数 | `Guard = FALSE` 时 `PromptCountedOnce` 违反 | 按 `subrp` 决定 advise 集合（`keyfreq--prompt-functions`），禁用时按记录列表精确移除 | `keyfreq-ert-prompt-key-is-counted-exactly-once`、`keyfreq-ert-old-read-key-is-not-advised-twice` |
| 关闭 autosave 时误删 `keyfreq-mode` 的退出钩子 | 模式组合状态下的钩子引用丢失 | 仅当两个模式都关时才移除 | `keyfreq-ert-autosave-off-keeps-keyfreq-exit-flush` |
| 日归档失败后空闲保存不再重试 | 旧 `Save` 只在有 delta 时写 leftover | `--archive-logged-deltas` 先并入 delta、再只要 leftover 非空就写；“无事可做”分支也调用一次 | `keyfreq-ert-dirty-rollup-is-repaired-without-new-presses` |
| 损坏的日归档永久阻塞保存 | 归档合并失败后每次重试都失败 | `keyfreq--merge-archive-file` 备份、抢救可读前缀、重写 | `keyfreq-ert-damaged-daily-archive-does-not-block-saving` |
| 原子写把符号链接替换成普通文件 | 保存后链接消失 | `keyfreq--write-file` 写 `file-truename` | `keyfreq-ert-symlinked-keyfreq-file-stays-a-symlink` |
| `keyfreq-show` 带参数时标签用当前 mode | 标签与实际统计不符 | 改用 `major-mode-symbol` | 由既有 show 测试覆盖 |
| JSON 未固定编码 | 非 UTF-8 locale 下写出乱码 | 绑定 `coding-system-for-write` 为 `utf-8-unix` | 由既有 HTML 测试覆盖 |
| 关闭 `record-keys` 后残留 `last-keys` 配错 | 重新打开后第一条命令配到旧键 | 关闭时置 `nil` | `keyfreq-ert-stale-last-keys-do-not-survive-record-keys-off` |
| 关闭 `record-keys` 导致已记录键不落盘 | 关闭前的按键永远丢失 | key 行随每次保存进日志，压缩时才折进 `.keys` | `keyfreq-ert-keys-recorded-before-the-option-was-off-are-saved` |
| 无条件释放锁可能删掉他人的锁 | `ReleaseMode = "any"` 时 `MutualExclusion` 违反 | 释放前校验锁内 PID；删除容忍文件已缺失 | `keyfreq-ert-release-lock-leaves-a-foreign-lock-alone` |
| 压缩把同一 aside 读三轮、每轮都折 | 同一批记录被加两次 | 只读不折，最后读一次、折一次；再静置两轮只折新增尾部 | `keyfreq-ert-key-archive-is-not-counted-twice` |
| 索引跨报告残留 | `ClearAtStart = FALSE` 时 `AuditMatches` 违反 | 每次报告开始与结束都清空缓存 | `verify/tla/KeyfreqIndex.tla`；`keyfreq-html-index-matches-where-is-internal` |
| 压缩 commit 用“加”而非“赋值” | `CommitMode = "add"` 时 `NoAccumulation` 违反 | 代码始终先读 `.old` 与暂存文件再赋值写目标 | 由 `KeyfreqCompact.tla` 验证；文件级行为由既有归档测试覆盖 |

TLA+ 模型和 ERT 测试是两层证据：模型在有限状态空间里穷举交错，测试在真实 Emacs 里固定具体行为。模型通过不代表代码一定正确，但它把“所有可能的执行顺序”压到了可检查的规模。

## 怎么验证

```sh
./verify/run-checks.sh                  # ERT 六套 + 锚点核对 + 纯 Python 模型检验，不需要 Java
python3 verify/py/modelcheck.py --trace # 只跑模型，打印反例路径
python3 verify/py/check_anchors.py      # 只核对本文与 verify/README 的“函数（行号）”
TLA_JAR=/path/to/tla2tools.jar ./verify/run-tlc.sh   # 有 Java 时用 TLC 复核
```

`check_anchors.py` 把每个锚点的数字对回工作树中的定义行；加上 `--fix` 可就地改写陈旧的数字，名字本身对不上时只报告、不猜。

TLA+ 的官方检验器都跑在 JVM 上，所以另写了一个零依赖的 Python 显式状态检验器来移植同一套模型；它用“fixed 配置的可达状态数必须与 TLC 完全一致”作为移植不走样的硬断言。细节见 `verify/README.md`。
