## 1. 使用的系统/模式

本仓库是纯 Emacs Lisp 项目（单文件包 `keyfreq.el`），没有独立的 `errors/` 目录、自定义错误类型或框架。错误处理完全使用 Elisp 标准原语，在实现中形成三个层次：

- `condition-case err ... (error ...)` —— 捕获并报告具体可恢复错误；
- `ignore-errors ...` —— 静默吞掉任何异常，用于幂等清理或可选操作；
- `user-error` —— 向用户报告的参数/状态类异常。

项目中不存在 panic/recover、middleware 等概念；`pre-command-hook` 等钩子由调用方（Emacs）执行，不包裹条件保护。错误消息统一以字符串形式通过 `error` / `user-error` 抛出，并通过 `error-message-string` 提取正文打印。

## 2. 关键位置

- `keyfreq.el` —— 唯一实现文件，集中体现三类用法；
- `test/keyfreq-tests.el` —— 用 lambda + `error` 模拟磁盘失败、`user-error` 分支等路径；
- `test/keyfreq-html-tests.el` —— 测试框架内部也用 `condition-case err` 收集断言失败。

注意根级不存在 `errors/` 目录（仓库仅有 `assets/`, `test/`, `keyfreq.el`, `script.js`, `style.css`, `README.md`）。

## 3. 架构与约定

### 3.1 `condition-case err` + `(error ...)`：带上下文的持久化/读取报错

对涉及文件系统的关键路径，使用 `err` 变量捕获异常原因，并拼出含文件名或命令名的可读消息。

典型模式（见 `keyfreq.el`）：
- 保存主表（`keyfreq-table-save` 附近，约 L405-L409）：捕获写锁/写入失败，先尝试 `keyfreq--backup-file` 再报 `error "Failed to write file %s: %s"`；
- 备份归档读写（`keyfreq--read-archive`, `keyfreq--write-archive` 附近，L2097-L2112）：读失败报 `keyfreq-file` 相关 message；写失败也报 `cannot write %s`；
- 数据一致性校验（`keyfreq--validate-entry`, `keyfreq--count-entry` 附近，L1955/L1970/L2061/L2019）：文件开头不是 list、缺少括号、条目为空等直接 `error "Keyfreq file does not start with a list"` 等；
- 辅助操作失败（L2126-L2162）：rollup 构建失败、压缩失败、回滚阶段无法删除临时目录，均转成 `message "keyfreq: <reason>: %s"` 后继续运行，不把副作用污染用户。

### 3.2 `ignore-errors`：幂等清理与可选能力

大量出现在“无论成功与否都需结束”的位置：
- 移除 advice（`keyfreq--disable-prompt-advice` L306）；
- 描述按键序列（L317）；
- 回退查询（L539）；
- 删除中间目录（L1045, L1047）；
- 删除上次 HTML 报告临时文件（L1710）；
- 释放文件锁 / 修改文件权限（L1819, L1829, L1852）；
- 临时目录回退到默认值（L1985）。

这些 `ignore-errors` 不记录日志，约定是「非核心副作用」。

### 3.3 `user-error`：用户输入/参数非法

仅用于用户可感知的语义错误，而非 I/O 故障：
- `keyfreq--compact-days` 未指定或天数小于 30（L1128, L1130）；
- 目录无每日归档（L1214）；
- 找不到依赖脚本（L1353）；
- 锁定冲突（`user-error "Keyfreq file is locked by another Emacs"`, L1852）；
- 无法获取锁（`user-error "Could not lock %s"`, L1855）；
- 打开空或不合法的文件（`user-error "No such file: %s"` 等，L2245-L2260）。

### 3.4 文件锁的专用错误流

加锁流程（约 L1833-L1855）：先用 `with-temp-buffer` 读取锁内容判断是否被其他 Emacs 占用 → 若占用抛 `user-error`；再创建锁文件，失败则抛普通 `error`。测试中通过 mock `file-regular-p`、`delete-file` 覆盖此分支（`test/keyfreq-tests.el` L202, L493 模拟「disk is full」）。

### 3.5 测试中的错误驱动断言

- `test/keyfreq-tests.el` 定义了 `kf-ok` / `kf-check-error` 这类宏，内部用 `condition-case err` 捕获预期错误并用 `error-message-string` 比较消息正文；
- 用 `lambda (&rest _) (error "simulated disk full")` 等伪函数替换真实 I/O，验证 I/O 失败时的降级行为；
- 对 `keyfreq--compact-days nil` 和 `29` 分支分别用 `null (ignore-errors ...)` 确认返回 nil。

## 4. 观察到的约定与约束

**约定（描述性，非强制规则）**

1. I/O 失败优先走 `condition-case err` → 构造含文件名 / 工具名 / `error-message-string err` 的 `error` 或 `message`；不可恢复的结构性损坏（文件格式）直接 `error`。
2. “删临时目录、删文件、remove-advice、关闭文件锁”等操作一律用 `ignore-errors` 包裹，不泄露到外层。
3. 用户输入/参数校验（天数、目录存在性、文件格式合法性）使用 `user-error` 而非普通 `error`。
4. 所有错误消息都是英文字符串字面量，没有统一的 error-code 枚举或错误对象类型。
5. 错误传播遵循 Elisp 原语语义：`condition-case` 外的错误直接向调用者冒泡（如 `keyfreq-table-save` 的 `error` 会中断 `save-excursion` 块之外的保存流程），`user-error` 也会被顶层 `C-g` / debug 接管。

**明确的约束（文档化来源）**

- `keyfreq.el` 头部版本注释记录了历史约束：V1.7 「Avoid accumulating key frequency if keyfreq-file-release-lock fails」——表明「解锁失败时不应让计数累加出错」已被作为实现约束固化进代码；
- `defcustom keyfreq-coding-system` 的 docstring 明确声明 `nil` 是「safe default」，避免按用户编码重写已有文件，这是针对编码误配的保护策略，而非错误类型声明。

## 5. 适用性判定

本仓库确实在 `keyfreq.el` 内实现了有层次感的错误处理（条件捕获 / 静默忽略 / 用户报错三分法），但没有独立的错误类型层或框架。由于该方案清晰且有对应测试覆盖，属于 **medium** 强度证据。