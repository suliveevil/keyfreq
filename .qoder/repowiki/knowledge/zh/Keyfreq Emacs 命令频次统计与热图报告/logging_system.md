## 系统概述

Keyfreq 不使用传统 Emacs `logging`/`message` 框架，而是实现了自身的数据持久化子系统：**“log-backed storage”** —— 以追加式 JSON 行日志（`.log`）为权威副本，配合按日期归档的增量侧文件，通过原子重命名落盘形成快照，并在启动时把未吸收的日志 replay 回主表。该子系统位于 `keyfreq.el` 中 `keyfreq--log-*` 命名空间下（约第 2800–3140 行），并通过 `keyfreq-table-save` 暴露给快速计数路径。

## 关键文件与函数

- `keyfreq.el`：全部持久化逻辑集中在 `keyfreq--log-path` / `keyfreq--log-boot-id` / `keyfreq--log-record` / `keyfreq--log-append` / `keyfreq--log-read` / `keyfreq--log-apply` / `keyfreq--log-aside-files` / `keyfreq--log-absorbed-of` / `keyfreq--log-replay-into` / `keyfreq--log-line-count` / `keyfreq--log-write-snapshot` / `keyfreq--log-fold` / `keyfreq--log-maintenance` / `keyfreq--archive-logged-deltas` / `keyfreq-table-save` 等函数。
- `test/keyfreq-fast-tests.el`、`test/keyfreq-adversarial-tests.el`：覆盖日志 append/replay/fold 的幂等、损坏行容忍、并发追加等边界条件。
- `bench/keyfreq-bench-save.el`：基准 `keyfreq-json-encode`、`keyfreq-table-save` 等开销。
- `verify/tla/Store.tla`、`Compact.tla`：对 store / compaction 的 TLA+ 形式化验证。
- `script.js`：HTML 报告消费 `.json` + `.keys` + `.chars` 侧文件数据（不直接读日志）。

## 架构与约定

### 日志记录结构 (`keyfreq--log-record`)

每条日志是一行自包含的 JSON 对象，字段如下（手写拼接，不走 `json-serialize` 的 symbol key 语义）：

| 字段 | 含义 |
| --- | --- |
| `v` | 版本号（当前固定为 `1`） |
| `b` | `keyfreq--log-boot-id`（`(pid)-start-ms` 串），保证同一进程内单调递增但跨进程可区分 |
| `s` | 全局序列号 `keyfreq--log-seq` |
| `t` | Unix 时间戳 (`truncate (float-time)`) |
| `d` | 计数器增量数组 `(mode command count chars)` |
| `k` | 未绑定命令键数组 `(mode command keys-text count)` |

`d` 与 `k` 中的符号均用 `%S` 打印再反解析，因此 `self-insert-command` 这类异常符号名在 round-trip 后能恢复成统一对象；键值对使用 `hash-table :test 'equal` 以支持模式/命令向量键。

### 追加写入 (`keyfreq--log-append`)

- 目标路径由 `keyfreq-log-file` 决定，默认 `<keyfreq-file>.log`。
- 目录不存在时自动创建；`create-lockfiles=nil`，依赖文件系统原生的 `O_APPEND` + 行级写入粒度保证两个 Emacs 不会互相踩坏——一次 `write-region` 就是一行。
- 成功后复制 `keyfreq-char-table` / `keyfreq-key-table` 到 `keyfreq--char-logged` / `keyfreq--key-logged` 作为本次已落盘的 checkpoint，以便下次 delta 计算。**失败不做任何清理**（no-op + `message`），delta 在下一次 save 重试，不会丢失。

### 读取与合并 (`keyfreq--log-read` / `keyfreq--log-apply`)

- `keyfreq--log-read` 逐行 `string-trim` → `json-parse-string`；**解析失败的行只累加 `damaged` 计数而不清退后续行**，注释明确说明“一个交错的或半写的行不应让整个文件不可读”。
- `keyfreq--log-apply` 把记录的 `d` / `k` 累加进 counters / chars / keys hash 表，是幂等的加法语义。

### 回放与快照 (`keyfreq--log-replay-into` / `keyfreq--log-write-snapshot` / `keyfreq--log-fold`)

- 启动时 `keyfreq--log-replay-into` 会把主日志 + 所有 `*.compacting-*` 旁路文件读入 table，并把被 snapshot header 命名的已吸收文件删除（`;; keyfreq-absorbed: <name>` 一行头）。
- `keyfreq--log-write-snapshot` 写 `keyfreq-file`：首行是 `;; keyfreq-absorbed: ...` 注释，随后是 `(...)` 包裹的 `prin1-to-string` 条目列表；编码由 `keyfreq--writing-coding-system` 控制。
- `keyfreq--log-fold` 负责真正的“压缩”：把 snapshot + `.chars` + `.keys` + 待 replay 日志合并，写出新 snapshot，再把 `.chars` / `.keys` 物化为增量的侧视图；同时从 `keyfreq-key-table` 里扣除已经被 fold 过的未绑定命令计数。注释强调：**sidecar 写入失败不能 abort fold**，否则 counter 会卡住——失败只会打 `message`。

### 归档与压缩 (`keyfreq--archive-logged-deltas` / `keyfreq--compact-*)`

- `keyfreq--archive-logged-deltas` 把“已通过日志确认落盘”的 pending 增量推入每日归档视图（counter / keys），并缓存 `keyfreq--archive-pending` / `keyfreq--archive-keys-pending` 以在下次保存重试，**避免同一条增量被写两次**。
- `keyfreq--log-maintenance` 每个周期执行两件事：若 rollup dirty 则重建，且只在首次触达 `keyfreq-daily-retention` / `keyfreq-monthly-retention` 时才调用 compact（用 `keyfreq--compact-attempt` 对比当天 date，保证每天最多一次）。

### 外部 API 与 `kill-emacs-hook`

- `keyfreq-table-save` 是对外唯一写入口：当 `table` 是 `keyfreq-table` 时先调 `keyfreq--fast-flush` 把整数快路径折叠到 table，再算出 `pending` / `chars` / `keys` 三者 delta，若全零则仅清表并重试 archive；否则先 `keyfreq--log-append`，成功后 `clrhash` 并 `keyfreq--archive-logged-deltas`。
- 返回语义严谨：只有真正到达磁盘才返回 t；nil 表示计数器仍只在内存，调用方不得宣称已保存。当日归档失败不影响返回值。
- `keyfreq-mode` 在启用时向 `kill-emacs-hook` 注册 `keyfreq-mustsave--do`；关闭时移除（除非 `keyfreq-autosave-mode` 还在使用它）。`keyfreq-mustsave--do` 最终走 `keyfreq-table-save`。

### `json.el` 按需加载

顶部注释明确声明：`json.el` 仅为 Emacs 27 及更早版本的 fallback；Emacs 27+ 走 C `json-serialize`，因此用 `(unless (fboundp 'json-serialize) (require 'json))` 延迟加载，避免启动期载入 40 KB 死代码。`json-encode` / `json-encode-string` 用 `declare-function` 声明，`keyfreq-json-encode` 是公开接口（供测试和 bench 校验序列化往返一致性）。

### 相关配置项

- `keyfreq-log-file`：自定义日志路径。
- `keyfreq-log-compact-records`：日志行数阈值，超过后触发 fold。
- `keyfreq-excluded-regexp`：在 `keyfreq--set-excluded-regexp` 中被校验——非法 regexp 会报 `user-error`；匹配空串的 regexp 也会被拒绝（否则每命令都被排除且数月后才显现为“计数停止”）。

## 约束与规则

1. **日志行必须原子**：`keyfreq--log-append` 单次 `write-region` 写入一整个 JSON 对象 + `
`；调用方不得分多次写入同一行。并发追加依赖 OS `O_APPEND` 语义，而非 Emacs 锁文件。
2. **delta 语义**：`keyfreq--log-delta` 比较的是 TABLE vs `logged` checkpoint，增量 ≤ 0 的条目不进入下一行记录；`keyfreq--log-apply` 总是做 `+` 累加。
3. **失败不丢数据**：append 失败不清空 pending；archive 写入失败把左余额留作 `keyfreq--archive-pending`，下次 `keyfreq--archive-logged-deltas nil nil` 也会重试——日志是最终权威，其他文件只是可重新推导的视图。
4. **损坏日志容忍**：`keyfreq--log-read` 用 `condition-case` 包裹逐行解析，只计数 `damaged` 不中断扫描。
5. **fold 不可抛错**：`keyfreq--log-fold` 里的 sidecar 写入包在 `condition-case` 中，注释写明 failure “cannot abort the fold and strand the counters”；`keyfreq--log-maintenance` 的 rollup rebuild 与 compaction 也各自包 `condition-case`，错误只 `message`。
6. **同步点**：`keyfreq--log-line-count` 是判断是否需要 compaction 的唯一外部观测口，用于 `keyfreq-table-save` 末尾的条件分支。
7. **JSON 序列化**：字段手工拼接保证字段名恒为字符串；运行时走 C `json-serialize`/C `json-parse-string`；Lisp encoder 仅在 Emacs 27 下通过 `(require 'json)` 提供，并用 `declare-function` 延迟绑定。
