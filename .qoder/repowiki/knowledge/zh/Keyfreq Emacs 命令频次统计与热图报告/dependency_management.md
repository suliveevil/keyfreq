## 1. 依赖声明方式

keyfreq 是纯 Emacs Lisp 包，不使用 `package.el`/MELPA 元数据仓库外的包清单文件（根目录无 `package.json`、`go.mod`、`Makefile` 等）。依赖通过以下两种方式声明：

- **运行时 `require`**：在模块顶层执行 `(require 'cl-lib)`（`keyfreq.el` 第 78 行）加载 Cl 公共库。
- **包管理器元信息**：`Package-Requires: ((cl-lib "0.5"))` 位于文件头部注释块中（`keyfreq.el` 第 12 行），供依赖解析器使用。

此外，脚本构建产物 `script.js`、`style.css` 由 `docs/state-machines.md` A/B/F 状态机描述，其内容内联进 HTML 报告，随报告一起分发——这是“源码即资产”的自包含发布策略，而非打包期依赖引入。

## 2. JSON 支持的双路径加载

JSON 序列化的加载遵循 **“按需 + 向下兼容”** 约定（`keyfreq.el` 第 79–84、1253–1259、2556–2611 行）：

1. 模块头先用 `(declare-function ...)` 预声明 `json-encode`、`json-encode-string` 和变量 `json-encoding-pretty-print`，避免未找到时的 compile-time warning。
2. 运行时仅当 Emacs 不提供 `json-serialize` 时才真正 `(require 'json)`：
   ```elisp
   (unless (fboundp 'json-serialize) (require 'json))
   ```
3. 序列化入口 `keyfreq--json-quoted` / `keyfreq-json-encode` 优先走内置 C `json-serialize`（Emacs 27+），回退到 Lisp `json-encode`，并通过 `(let ((json-encoding-pretty-print nil)) ...)` 关闭美化输出以保证日志紧凑。

这一设计意味着：**`json` 并非严格启动依赖**——只读/写入计数表时可用，只有触发 HTML 报告（`keyfreq-html-v2`）或显式 JSON 导出（`keyfreq-json`）时才可能加载 `json.el`。相关断言可参见 `test/keyfreq-html-tests.el`。

## 3. 唯一外部 Lisp 依赖：cl-lib ≥ 0.5

除内置扩展外，代码对外部包的引用被收敛为一条 `Package-Requires` 约束。现有实现不再引入任何第三方库（无 MELPA/marmalade/quelpa 配置，也无私有注册表）；README 中的 use-package + quelpa 示例只是用法说明，不属于仓库自身构建配置。

## 4. 浏览器侧依赖

HTML 报告以 self-contained 形式发布：样式与 JS 均内联写入文档，因此没有 NPM/Node 工具链、CDN 引用或缓存层。浏览器端唯一的隐式能力要求是现代浏览器提供 Canvas 及 `prefers-color-scheme`，缺失时热力图不可用（属于运行时特性降级，非安装依赖）。

## 5. 约定总结

| 项目 | 观察到的约定 |
| --- | --- |
| 依赖清单 | 仅在 `keyfreq.el` 头部维护 `Package-Requires: ((cl-lib "0.5"))` |
| 最低版本承诺 | 由 `Package-Requires` 字段陈述，不另有 `version.el` 或 build script 校验 |
| 可选依赖 | `json` 通过 `fboundp('json-serialize')` 探测 + 懒 `require` 降级，不在启动路径强求 |
| 第三方包 | 仓库本身不消费第三方 elpa 包；README 仅给出用户在自有配置文件里使用的方式 |
| 静态资源 | `script.js`、`style.css` 作为源码随模块发布，HTML 生成时内联，无需打包步骤 |
| 日志格式 | 追加式 JSON 日志使用 `json-serialize`（C 实现优先），保证 UTF-8 有效，且与旧版 pipe-delimited 快照兼容（README 对旧格式读取的兼容性说明） |