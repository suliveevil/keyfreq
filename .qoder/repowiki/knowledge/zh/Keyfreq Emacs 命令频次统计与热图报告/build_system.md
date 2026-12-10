# 构建与验证流水线（build_system）

本仓库没有 `Makefile`、`.github/workflows`、`.gitlab-ci.yml`、`Dockerfile` 或统一的顶层打包脚本；所有构建/测试入口都集中在 `verify/` 目录的两个 shell 脚本中，并依赖 Emacs、Python 3 与可选的 Java/TLC。

## 1. 构建产物与加载约定

- 主包为单文件 `keyfreq.el`，通过 `M-x package-install` / MELPA 发布；源码树不产生中间 `.elc`，运行方式为直接以 `-L . -l keyfreq.el` 加载。
- `bench/keyfreq-bench.el` 注释明确记录基准命令：`emacs -Q --batch -L . -l bench/keyfreq-bench.el`，并以 `(require 'cl-lib)` + `(require 'keyfreq)` 载入待测目标。`--fast-mode-ids`、`--fast-command-ids`、`--fast-rows`、`--fast-dirty` 等命令行参数由该基准文件驱动 fast counting 路径（见 `keyfreq-el` 内部 `keyfreq--fast-reset` / run 折叠 / flush 物化逻辑）。
- HTML 报告生成依赖 `script.js` + `style.css` 与数据源 JSON，无构建步骤，`docs/state-machines.md` 中的函数-行号锚点需靠 `verify/py/check_anchors.py` 校验同步。

## 2. 测试入口与分层策略

`verify/run-checks.sh` 是**唯一官方验证入口**（shebang `#!/usr/bin/env bash`），其职责顺序固定为：

1. 依次启动六套 ERT 套件（`test/keyfreq-tests.el`、`test/keyfreq-html-tests.el`、`test/keyfreq-ert-tests.el`、`test/keyfreq-property-tests.el`、`test/keyfreq-fast-tests.el`、`test/keyfreq-adversarial-tests.el`），每个都以 `emacs -Q --batch -l <suite> -f ert-run-tests-batch-and-exit` 运行，任一非零退出码即记入最终 status。
2. 运行 `python3 verify/py/check_anchors.py` 核对文档锚点。
3. 运行 `python3 verify/py/modelcheck.py`（纯 Python 显式状态模型检验器，零依赖）。
4. 仅在存在 `$TLA_JAR`（默认 `/tmp/tla2tools.jar`）时调用 `./verify/run-tlc.sh`；找不到 jar 时打印跳过提示并**不算失败**（“its absence is not a failure”）。

`run-checks.sh` 头部注释把这套组合定义为 “Everything that does not need Java”，而 TLA+ 属于附加层。

## 3. TLA+ 模型验证子流程

`verify/run-tlc.sh` 使用 `tla2.TLC` 逐模块跑两组配置：

- **fixed 配置**：期望输出包含 `No error has been found`；失败则 `FAILED: ... fixed configuration did not pass`。
- **buggy 配置**：期望输出匹配 `Invariant X is violated\|Temporal property X was violated`；未能触发指定不变量违规同样判错。

固定调用的四组模型按此顺序执行：`KeyfreqCapture`、`KeyfreqStore`、`KeyfreqCompact`、`KeyfreqLock`，每组一个 fixed + 两个 buggy（prompt-count 与 mode-attribute 两条 bug 分支）；最后清理 `states/` 与 `*_TTrace_*.tla/_TTrace_*.bin`。`-deadlock` 参数被显式传入，因为规范允许在保存完成后不再发生动作。环境变量 `$TLA_JAR` 可覆盖默认位置，README 要求 Java 11+。

`verify/py/modelcheck.py` 是同一套 `.tla` 的 Python 移植版，断言四个 fixed 配置的可达状态数必须分别为 `13210 / 50 / 49 / 20`（以及两个 buggy 配置的 `15 / 14`），以此保证移植“没有走样”；它与 TLC 在九次运行上结论一致。

## 4. 文档锚点校验

`verify/py/check_anchors.py` 解析 `docs/state-machines.md` 中两类定义：`keyfreq.el` 的 `(defun...)`（以及 `define-minor-mode`、`defmacro`、`defsubst`、`cl-defun`、`cl-defmacro`）和 `script.js` 的 `function NAME(...)`，并把每行“代码锚点”上的裸符号回查工作树，只有该行存在的符号才计入约束。它同时检查自身文件；`--fix` 原地重写数字但不为不存在的名字编造位置。

## 5. 版本与发布

- 版本号取自 `keyfreq.el` 头部元信息（package 声明），由 MELPA 拉取；仓库不维护独立的 version 文件。
- 发布工件即 `keyfreq.el`、`script.js`、`style.css` 三个运行时文件。
- 持久化层采用追加式 JSON 日志 + 原子重命名快照（log-backed storage），每次保存只追加一行而非全量改写主表；压缩阶段先活日志改名为 aside、再写快照点名 aside、最后删除已吸收的 aside，并通过 `kill-emacs-hook` 在退出时落盘。
- `keyfreq-excluded-regexp` 在设置时为合法正则且非空串做校验，非法值抛出 `user-error`（含原始 regexp 文本与错误原因）。