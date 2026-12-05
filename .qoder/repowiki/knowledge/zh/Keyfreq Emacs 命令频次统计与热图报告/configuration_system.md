## 概览

本仓库是 Keyfreq 的一个 fork，用于统计 Emacs 各命令/按键的使用频次。该模块本身没有独立的配置文件目录、`*.yaml` / `*.toml` / `.env*` 或 `application.properties` 形式的运行时配置；它的“配置系统”完全建立在 **Emacs Lisp 的 customization system** (`defcustom`) 之上，并通过用户磁盘上的数据文件（计数器 + 每日归档 + lock 文件 + keys 侧文件）作为持久化状态。

## 核心机制：Emacs Customization System

所有可被用户修改的行为都通过 `defcustom` 暴露，集中定义在 `keyfreq.el` 中，并被归入自定义组 `:group 'keyfreq`（同时标记 `:prefix "keyfreq"`），从而可由 `M-x customize-group RET keyfreq` 统一编辑。已验证共约 18 个 `defcustom`，包括：

- 计数开关：`keyfreq-record-prompts` (boolean, 默认 t)、`keyfreq-record-keys` (boolean, 默认 t)。
- 输出/展示：`keyfreq-buffer` (string, `*frequencies*`)、`keyfreq-html-history` (boolean)、`keyfreq-incremental-save` (boolean)。
- 文件路径：`keyfreq-file` (file, 默认 `~/.emacs.keyfreq`)、`keyfreq-file-lock` (file, 默认 `~/.emacs.keyfreq.lock`)、`keyfreq-key-file` (choice file | derive from keyfreq-file)、`keyfreq-folder` (string, 用 `(file-name-directory (or load-file-name buffer-file-name))` 推导加载目录)。
- 筛选：`keyfreq-excluded-regexp` (repeat string)、`keyfreq-coding-system` (choice detect | coding-system)。
- 归档策略：`keyfreq-daily-archive` (boolean)、`keyfreq-daily-directory` (directory or next to file)、`keyfreq-daily-retention` (整数 days / keep every day)、`keyfreq-monthly-retention`。
- 并发与调度：`keyfreq-lock-retries` (integer, 50)、`keyfreq-autosave-timeout` (number, 600s)。

这些变量由 `customize` 保存为自定义设置，因此最终落盘到用户的 Emacs customizations 目标文件中，而不是被本仓库自身的脚本读取。

## 数据文件约定（而非传统配置文件）

虽然不算“应用配置”，但这些文件的位置和格式由配置项共同决定，是运行态的关键契约：

- `keyfreq-file`：主计数器哈希表 (`keyfreq-table`) 的 save/load 目标，由 `keyfreq-table-save` / `keyfreq-table-load` 读写。
- `keyfreq-file-lock`：防止多进程覆盖的锁文件，写失败时不会累积键频次（见头部版本注释）。
- `keyfreq-key-file`：当 `keyfreq-record-keys` 开启时，以 `<keyfreq-file>.keys` 命名保存实际按下的键序列。
- 每日归档：`keyfreq-daily-directory=nil` 时与计数器并存，一天一个文件；配合 `keyfreq-daily-retention` 做保留裁剪。

编码方面 `keyfreq-coding-system=nil` 会沿用 `detect it from the file`，即现有文件的原有编码不被改写——这是实现中明确标注为 safe default 的规则。

## 设计决策与约束（基于代码与注释的证据）

- 无外部 YAML/TOML/`.env` 配置层；唯一的外部入口是用户在 Emacs customizations 中设置的上述变量。
- `keyfreq-folder` 依赖 `load-file-name` / `buffer-file-name` 推断，使 `script.js`、`style.css` 和内联 HTML 能在任何安装位置工作。
- `keyfreq-match-p` 使用缓存的 `keyfreq--excluded-filter` 构建正则（带注释说明 “this runs on every keystroke, so the filter is cached”），这是对高频路径做的具体优化约束。
- 记录阶段与过滤阶段的不对称：命令计数器在 record 时即应用 `keyfreq-excluded-regexp`；而 key 计数器在 save 时才过滤（README 中注明这是 deliberate design decision）。`keyfreq--excluded-filter-for` 用于校验缓存是否仍有效。
- `keyfreq-file-lock` 写入失败时禁止继续累积计数，避免在多进程场景污染数据（见 header version notes 对 v1.7 的说明）。
- `keyfreq-html-v2` 将样式和脚本内联进单一 HTML 报告，因此报告文件可以移动、邮件发送或被提交——这是 README 明确描述的约束/约定。

## 适用性说明

严格来说这是一个“Emacs Lisp 插件的配置模式”，不是跨语言/框架的标准配置文件体系。本卡将其视为本仓库的 configuration_system，因为它是该模块唯一面向用户的配置面，并决定了数据存储路径、归档策略和行为开关。