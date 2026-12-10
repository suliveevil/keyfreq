## 概览

本仓库是 Keyfreq，一个记录 Emacs 命令/按键使用频次的 minor mode。它没有独立的 `config/`、`*.yaml` / `*.toml` / `.env*` 或 `application.properties` 形式的配置文件目录；面向用户的配置面完全基于 **Emacs Lisp 的 customization system** (`defgroup` + `defcustom`)，集中定义在 `keyfreq.el` 中并通过自定义组 `:group 'keyfreq`（`:prefix "keyfreq"`）暴露，由 `M-x customize-group RET keyfreq` 统一编辑，最终落盘到用户的 Emacs customizations 目标文件。当前共约 19 个 `defcustom`。

同时，模块自身维护一套“运行态持久化契约”，以 JSON 追加式日志 + 原子快照 + 每日归档的形式存放计数数据，而非传统意义上的应用配置。

## 核心机制：Emacs Customization System

所有可被用户修改的行为都通过 `defcustom` 暴露，集中在 `keyfreq.el` 顶部。已验证的 19 个配置项如下：

- 记录开关：`keyfreq-record-prompts` (boolean, t)、`keyfreq-record-keys` (boolean, t)、`keyfreq-fast-counting` (boolean, t)。
- 输出/展示：`keyfreq-buffer` (string, `*frequencies*`)、`keyfreq-html-history` (boolean)。
- 文件路径：`keyfreq-file` (file, `~/.emacs.keyfreq`)、`keyfreq-file-lock` (file, `~/.emacs.keyfreq.lock`)、`keyfreq-key-file` (choice file | derive from keyfreq-file)、`keyfreq-folder` (string, `(file-name-directory (or load-file-name buffer-file-name))`)、`keyfreq-log-file` (choice file | `<keyfreq-file>.log`)。
- 筛选：`keyfreq-excluded-regexp` (repeat string)，带专用 `:set` `keyfreq--set-excluded-regexp` 做校验。
- 编码：`keyfreq-coding-system` (choice detect | coding-system)。
- 归档策略：`keyfreq-daily-archive` (boolean)、`keyfreq-daily-directory` (directory or next to file)、`keyfreq-daily-retention` (整数 days / keep every day)、`keyfreq-monthly-retention` (integer months / keep every month)。
- 日志层：`keyfreq-log-compact-records` (integer, 32)。
- 并发与调度：`keyfreq-lock-retries` (integer, 50)、`keyfreq-autosave-timeout` (number, 600s)。

这些变量由 `customize` 保存为用户 customizations，而不是被本仓库自身的脚本读取。`json.el` 通过 `(declare-function ...)` 延迟引入：只有当 `fboundp 'json-serialize` 为假时（低于 Emacs 27 才走 Lisp 实现），`(require 'json)` 才会真正加载，注释明确说明 “the Lisp encoder would otherwise be 40 KB of dead code loaded at startup”。

## 新增快速计数路径（整数行 + run 折叠）

从 commit 基线开始，`keyfreq.fast-counting` 打开时进入全新热路径：

- 每个 command/major-mode symbol 先被映射成整数 id（`keyfreq--fast-command-ids` / `keyfreq--fast-mode-ids`）；
- 按 mode id 分配稠密行（`keyfreq--fast-rows`，初始容量 32，自动 `vconcat` 扩容），每行存 `(invocations . chars)` fixnum 对；
- `keyfreq--fast-dirty` 向量仅标记发生变化的行，`keyfreq--fast-dirty-count` 统计脏行数，flush 时只遍历脏行；
- `keyfreq--fast-highest` 记录每行最高命令 id，避免遍历整条容量；`keyfreq-capacity` 初始 256；
- `self-insert-command`（及其 `-self-insert-command` 后缀变体，见 `keyfreq--self-insert-command-p`）连续调用被压缩成一次 run；
- 字符串键（命令名、模式名、键描述）、公共哈希表和磁盘格式都在 flush 时才生成——这是代码注释强调的设计约束：“Everything that needs a string … is produced when the run is flushed, not per key。”

该路径默认开启，关闭后回退到历史的 per-command hash 表路径（`keyfreq-table` 直接作为哈希表）。`keyfreq--fast-standard-table` 用于把 fast path 注入到标准的 `keyfreq-table` 上，若绑定到一个新表则走历史路径——这让公开变量仍可当作普通哈希表使用。reset 逻辑 `keyfreq--fast-reset`（见 `bench/keyfreq-bench.el`）重置上述 id 表、行列与 dirty 状态。

## 持久化层：log-backed storage

commit 03a01f8 重写了持久化层，不再每次全量改写主表：

- **append-only JSON 日志**：`keyfreq-table-save` 每次只做 `O_APPEND` 写一行 JSON，返回 nil 表示计数器仍在内存，不得声称已保存；append 不需要锁（两个 Emacs 可以交错写入整行）。
- **materialise-before-read/save**：读和 save 前会先把 hot-path 计数器物化为 `keyfreq-table` / `keyfreq-key-table`，因此 public API 语义不变。
- **delta tracking**：`keyfreq--log-delta` 用 `logged` 副本计算差值，未落盘的 record 不会被丢失也不会写两遍；`keyfreq--char-logged` 与 `keyfreq--key-logged` 分别对应字符表和按键表。
- **compaction**：超过 `keyfreq-log-compact-records`（默认 32）条记录后 `keyfreq--log-compact` 把日志折叠进 snapshot；snapshot 携带被吸收的日志基名（`keyfreq--log-absorbed`），crash 时 replay aside 文件，既不丢记录也不重复。
- **atomic rename**：snapshot 更新走原子替换，使崩溃成本最多落在最近两条记录。
- **daily/monthly archives**：`keyfreq--archive-logged-deltas` 按 `keyfreq-daily-retention` / `keyfreq-monthly-retention` 进行分层归档（day → month → year），失败时 delta 留在 `keyfreq--archive-pending` 等下次重试，不影响本次 append 的成功。

## 侧文件：键序列与未绑定命令图

- `keyfreq-key-file`（默认 `<keyfreq-file>.keys`）：当 `keyfreq-record-keys` 启用时，以 `(MAJOR-MODE COMMAND KEY-DESCRIPTION)` 为 key 的哈希表保存实际按下键；save 阶段才过滤（README 注明 deliberate design decision）。
- `keyfreq-char-table`：侧表的“已键入字符”统计表，供 HTML 报告中的 Top keys 图表与独立按键图表使用。
- 未绑定命令图由脚本端结合 key 计数驱动；`script.js` 内联到单一 HTML 报告的 `data-count` 列中，配合 `docs/state-machines.md` 的 A/B/F 状态机与 `verify/tla/` 下的 `KeyfreqCapture.tla`、`KeyfreqCompact.tla`、`KeyfreqStore.tla`、`KeyfreqLock.tla` 模型提供形式化保障。

## `kill-emacs-hook` 落盘与钩子管理

`keyfreq-mode` 在 activate 时向 `kill-emacs-hook` 注册 `keyfreq-mustsave--do`，保证退出前 flush 计数（因为 pre-command-hook 在退出时不再触发）；`keyfreq-log-boot-id` 用 `(emacs-pid)` + `keyfreq--process-start` 生成稳定的 run identifier，每条日志记录都带上它以便追踪归属进程。autosave 模式下会在 `keyfreq-autosave-timeout`（默认 600s）定时触发，而 mode 本身已经承担最后的必发点。

## `keyfreq-excluded-regexp` 校验约束

`keyfreq--set-excluded-regexp` 是 `defcustom :set`：

- 逐项 `string-match-p regexp ""` 编译正则，非法者抛出 `user-error`；
- 匹配空串的正则也被拒绝，因为它会匹配每个命令名导致 keyfreq 看起来完全停止工作——注释称 failure 会在数月后才显现；
- 非定制途径设置的无效条目会被忽略（`keyfreq--excluded-filter` 中捕获错误并打一条 message），因为 “this runs on every keystroke, so the filter is cached”。

## HTML 的 Exclude 面板

`keyfreq--html-exclude-panel`（被 `keyfreq--show-in-buffer` 通过 `keyfreq-show` 插入）生成 `<details class="exclude-panel" id="exclude-panel">`，允许用户在 HTML 报告中动态设置 `keyfreq-excluded-regexp`，无需手工编辑 `.emacs`。

## 设计决策与约束（基于代码证据）

- 无外部 YAML/TOML/`.env` 配置层；唯一的外部入口是用户的 Emacs customizations。
- `keyfreq-folder` 依赖 `load-file-name` / `buffer-file-name` 推断，使 `script.js`、`style.css` 和内联 HTML 可在任意安装位置工作。
- `keyfreq--excluded-filter` 缓存构建好的正则，避免每次按键都编译。
- 记录与过滤阶段的不对称：命令计数器在 record 时即应用 `keyfreq-excluded-regexp`，key 计数器在 save 时过滤。
- `keyfreq-file-lock` 写入失败时禁止继续累积计数（header version notes v1.7），防止多进程污染数据。
- `keyfreq-html-v2` 样式与脚本内联至单一 HTML 报告，报告可移动、邮件发送或被提交。
- `keyfreq-coding-system=nil` 检测文件原有编码，是官方文档声明的 safe default，不会悄悄转码已有数据。
- `keyfreq-log-compact-records` 控制日志压缩阈值；`keyfreq--log-absorbed` + atomic rename 保证 crash 不丢记录。

## 适用性说明

严格来说这是一个“Emacs Lisp 插件的配置模式 + 自有 append-only 日志存储格式”，不是跨语言/框架的标准配置文件体系。本卡将其视为本仓库的 configuration_system，因为它是该模块唯一面向用户的配置面，并决定了数据存储路径、归档策略、行为开关与持久化形态。