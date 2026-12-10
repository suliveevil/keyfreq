## 1. 使用的系统/模式

本仓库为纯 Emacs Lisp 项目（主实现 `keyfreq.el`，配套测试位于 `test/`）。没有自定义错误类型层、error-code 枚举或中间件框架。错误处理完全使用 Elisp 标准原语，并在本次提交引入的“追加式 JSON 日志”持久化上扩展为「记录可恢复故障 → 容错回放」的新分支。

三个层次仍然成立：
- `condition-case err ... (error ...)` —— 捕获并报告具体可恢复错误；
- `ignore-errors ...` —— 静默吞掉任何异常，用于幂等清理或可选操作；
- `user-error` —— 向用户报告的参数/状态类异常。

新增的 JSON 日志路径（`keyfreq--log-append` / `keyfreq--log-read`）以 `condition-case` 包裹写文件与解析行，把写入失败降级为 `message "keyfreq: cannot append to %s: %s; the counters stay in memory"`（返回 nil 表示未落盘，由外层决定是否重试），并以 `(condition-case nil ... (error (setq damaged (1+ damaged))))` 跳过无法解析的行，保证交错或半写行不阻断回放——这与旧版每次全量改写主表时的语义明显不同。

`json.el` 仅在需要时被按需加载：`\\`(declare-function json-encode ...) \\[L82-L84] 加 `(unless (fboundp 'json-serialize) (require 'json))`，且所有 JSON 序列化的调用点都用 `json-serialize`（内置 C，Emacs 27+）优先，仅回落到 Lisp 编码，避免在正常计数路径加载 json 包。

不存在 panic/recover；钩子（`pre-command-hook`、`kill-emacs-hook`、`post-command-hook`）由 Emacs 调用方执行，不在 hook 函数内用条件保护包裹。

## 2. 关键位置

- `keyfreq.el` —— 唯一实现文件，集中体现三类用法及新增的日志容错；
- `test/keyfreq-tests.el` —— lambda + `error` 模拟磁盘失败、`user-error` 分支等；
- `test/keyfreq-adversarial-tests.el` —— 针对 flush 中途失败、归档目录消失、ENOSPC 注入错误的用例；其中 L301 断言空正则触发 `user-error :type 'user-error`；
- `test/keyfreq-property-tests.el` —— 用 ERT property-based 方式对 round-trip、merge 是加法、JSON 保留计数等属性做多次验证；
- `test/keyfreq-fast-tests.el` —— 验证快速计数路径（`keyfreq-fast-counting`、`keyfreq--fast-command-ids`、`keyfreq--fast-mode-ids`、`keyfreq--fast-dirty` 脏位向量）的行为；
- `test/keyfreq-html-tests.el` —— 测试框架内部也用 `condition-case err` 收集断言失败。

## 3. 架构与约定

### 3.1 `condition-case err` + `(error ...)`：带上下文的持久化 / 读取报错

旧版 I/O 路径：
- 保存主表附近：捕获写锁/写入失败，先尝试 `keyfreq--backup-file` 再报 `error "Failed to write file %s: %s"`；
- 备份归档读写：读失败报 `keyfreq-file` 相关 message，写失败报 `cannot write %s`；
- 数据一致性校验：文件开头不是 list、缺少括号、条目为空等直接 `error "Keyfreq file does not start with a list"`。

新版追加式日志路径（`keyfreq--log-append`, L2864–L2900 附近）：
- 写日志时统一走 `condition-case err`，捕获后只输出 `message "keyfreq: cannot append to %s: %s; the counters stay in memory" file (error-message-string err)` 并返回 nil，不清理计数器，让调用者知道本轮计数未落盘；
- 读日志时 `keyfreq--log-read` 对单行以 `condition-case nil ... (error (setq damaged (1+ damaged)))` 跳过损坏行，最终返回 `(RECORDS . DAMAGED)` 元组而非抛出错误。
- HTML 生成失败、compaction 失败等副作用也采用“message 继续运行”的降级策略（例如 L3141 `message "keyfreq: compaction failed: %s"`）。

### 3.2 `ignore-errors`：幂等清理与可选能力

大量出现在“无论成功与否都需结束”的位置，包括但不仅限于：
- 移除 advice（`keyfreq--disable-prompt-advice`）、描述按键序列、回退查询；
- 删除中间目录、删除上次 HTML 报告临时文件；
- 释放文件锁 / 修改文件权限；
- 删除 log 侧文件（L2685 附近 `delete-file (keyfreq--log-path)` 等）；
- 获取进程属性（L2739 `process-attributes pid`）。

这些 `ignore-errors` 不记录日志，约定仍是「非核心副作用」。

### 3.3 `user-error`：用户输入/参数非法

用于用户可感知的语义错误，涵盖新增的输入校验：
- `keyfreq-excluded-regexp` 设置时：无效 regexp（L109）或匹配空串（L112）抛 `user-error`；
- compact：未指定天数 / 小于 30 天、无每日归档、找不到脚本；
- 锁定冲突（`user-error "Keyfreq file is locked by another Emacs"`）、无法获取锁、打开空或不合法的文件；
- HTML 的 Exclude 面板传回的数据亦受此分支约束。

### 3.4 文件锁与 kill-emacs-hook 落盘

- 加锁流程先用 `with-temp-buffer` 读取锁内容判断是否被其他 Emacs 占用 → 若占用抛 `user-error`；再创建锁文件，失败则抛普通 `error`。L3218 附近把失败原因记入 `keyfreq--lock-failure`；L3249/L3262 在 `kill-emacs-hook` 触发处用 `ignore-errors` 清锁文件。
- `kill-emacs-hook` 挂载 `keyfreq-mustsave--do`（L166、L3807 附近），保证退出前落盘，其内部仍遵循“失败不中断退出”的 `ignore-errors` 约定。

### 3.5 JSON 序列化按版本兜底

L79–L85 注释明确声明 `json.el` 仅是低于 27 的 Emacs 的后备：优先走 `json-serialize`（C 实现），否则 `require 'json` 并使用 `json-encode`；`keyfreq--json-quoted`、`keyfreq-json-encode` 等调用点均以同样模式选择分支，避免在计数热路径里加载 Lisp 版 json 包。

## 4. 观察到的约定与约束

**约定（描述性，非强制规则）**

1. I/O 失败优先走 `condition-case err` → 构造含文件名 / 工具名 / `error-message-string err` 的 `error` 或 `message`；不可恢复的结构性损坏（文件格式）直接 `error`。
2. “删临时目录、删文件、remove-advice、关闭文件锁、读单行 JSON、获取进程属性”等操作一律用 `ignore-errors` 包裹，不泄露到外层。
3. 用户输入/参数校验（regexp 合法性、天数、目录存在性、文件格式合法性）使用 `user-error` 而非普通 `error`。
4. 所有错误消息都是英文字符串字面量，没有统一的 error-code 枚举或错误对象类型。
5. 错误传播遵循 Elisp 原语语义：`condition-case` 外的错误直接向调用者冒泡，`user-error` 也会被顶层 `C-g` / debug 接管。
6. JSON 序列化统一走 `(if (fboundp 'json-serialize) json-serialize ... (require 'json) ...)`，避免在热路径中加载 json.el。
7. 日志追加失败不抛异常，而是 `message` + 返回 nil 表示未落盘，由调用者决定是否在 flush 时重放；解析失败行计入 damaged 计数，保证回放不中断。

**明确的约束（文档化来源）**

- `keyfreq.el` 头部版本注释记录了历史约束：V1.7 「Avoid accumulating key frequency if keyfreq-file-release-lock fails」——解锁失败时不应让计数累加出错；
- `defcustom keyfreq-coding-system` 的 docstring 明确声明 `nil` 是「safe default」，避免按用户编码重写已有文件；
- `test/keyfreq-adversarial-tests.el` L301 以 `should-error :type 'user-error` 的形式强制要求空正则必须触发 `user-error`，即该分支的异常类型属于受测契约。

## 5. 适用性判定

仓库在 `keyfreq.el` 内实现了有层次感的错误处理（条件捕获 / 静默忽略 / 用户报错三分法），并把 `condition-case` 容错扩展到了新增的 JSON 追加日志与回放语义上，对应测试覆盖了 I/O 失败、ENOSPC、归档目录消失、flush 中途失败等路径。但没有独立的错误类型层或框架；证据集中在单一实现文件及其测试套件中，属于 **medium** 强度证据。