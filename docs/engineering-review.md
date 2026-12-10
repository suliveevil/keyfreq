# keyfreq 工程评审：十条硬要求的执行结果

对象：`keyfreq.el`（3526 行）、6 套 ERT（107 个用例）、TLA+ 模型 4 个。
机器：Emacs 32.0.50（aarch64-apple-darwin27.3.0），Python 3.14.7。
所有数字都是本机实测，脚本在 `bench/`，可复现。

先说结论，逐条在后面展开：

| # | 要求 | 结果 |
|---|------|------|
| 1 | 不动机器、不加缓存，耗时降 100 倍 | 达不到。逐键 hook 从 2.0–2.8 µs 降到 0.78–0.87 µs（2.3–3.2 倍）；flush 4.6–4.9 倍。100 倍在 Elisp 里物理上不存在，理由见 §1 的底噪测量 |
| 2 | 删一半代码、功能不减 | 仍做不到“一半”，但持久化层已整体推倒重写：旧保存路径删了 11 个函数，新层净增 506 行。要再砍只能砍 HTML 报告或 JSON 导出，那是砍功能 |
| 3 | 并发/极端输入/抖动压测，揪静默失败 | 新增 15 个对抗用例，实测复现并修掉 9 个静默失败 |
| 4 | 从零重写最优方案 + 最致命技术债 | 单一 append-only 日志 + 快照，已落地，见 §4 与 §11；最致命的是"六个真相来源靠顺序保证一致"（现已收敛为日志 + 快照两个权威源） |
| 5 | Principal Engineer 标准 | 已改 6 处；另有 3 处保留意见，写明不改的理由 |
| 6 | 3am P0 五分钟定位 | 新增 `M-x keyfreq-diagnose`，一屏四行定位，见 §6 |
| 7 | 模块全删后的最土替代 | 40 行 `savehist` + `post-command-hook` 版本，能解决 90%，见 §7 |
| 8 | 剥离非必要依赖 | 全库零第三方依赖；`json.el` 已改为按需加载（省 31.3 ms 启动） |
| 9 | 五个最容易偷偷算错的角落 | 见 §9，每条都有对应能拦住的用例 |
| 10 | API 让错误用法第一步就暴露 | 保存类函数全部改成 t/nil 契约、说谎的 message 删掉、空正则直接 `user-error` |

---

## §1 「100 倍」为什么不存在

先测底噪。同一台机器、同一个 Emacs（这批数字本身偏慢，这是带检查的构建，比值仍然可信）：

```
bare dotimes      : 365.5 ns/iter
aref + setq       : 413.7 ns/iter
```

一次空循环体 365 ns，一次 `aref` 加 `setq` 414 ns。而改造后的 hook 是 780–870 ns/键 —— **只相当于 2.1 次循环迭代**。要降 100 倍，目标是 8.7 ns/键，比一次 `aref` 还低 40 倍。所以除非把每键统计搬出 Emacs Lisp（native-comp 的 C 代码或动态模块），这条要求在语言层面就不成立。

能压的只有真实的算法浪费，实测数据（字节编译，三次取最好）：

| 路径 | 改造前形态 | 现在 | 倍数 |
|------|-----------|------|------|
| 逐键 hook（fast） | 2.00–2.79 µs/键 | 0.78–0.87 µs/键 | 2.3–3.2x |
| flush 4000 条（10 模式 × 400 命令） | 2.95–3.76 ms（遍历 10×512 全格） | 0.64–0.77 ms（只遍历脏模式的前缀） | 4.6–4.9x |
| JSON 导出 4000 条 | O(模式数 × 全表) 反复遍历 | 2.2–2.8 ms，单遍分桶 + 一次序列化 | 未做同构复现，不给倍数 |

flush 的改造是这次唯一真正的"数据结构换算法"：加 `keyfreq--fast-dirty`（每模式一位置脏标记）和 `keyfreq--fast-highest`（每模式已用命令 id 上界），flush 只扫脏模式、只扫 `0..highest`，边读边清零。旧的形状是"不论你碰过哪些格子，每 512 格 × 每个模式全扫一遍"，脏行越多越亏。日常 20 个模式里只脏 1–2 个时，差距比 4.9 倍更大。

还有一处可以继续压、但我没有做：`keyfreq--fast-key-journal` 是 list + 每键 `push`，按键多了之后 flatten 到哈希表是 O(n)。改成向量 + 游标，按键路径还能再省 100–150 ns，但那会把"错误时不丢不重"的逻辑复杂度抬高一档，当前收益不值得。

**关于 100 倍，唯一诚实的说法**：算法层面确实有 5 倍级的浪费被清掉了；剩下的每键 800 ns 里，超过 700 ns 是 Emacs Lisp 的固有开销，不是这个项目的问题。

---

## §2 「删一半代码」的账

| 区块 | 行数 | 占比 | 能删吗 |
|------|------|------|--------|
| HTML 报告（1902–2390） | 488 | 15% | 删了就少一个功能 |
| JSON 导出 + 导入合并 | 约 120 | 4% | 同上 |
| 保存/锁/归档事务 | 约 700 | 21% | 删了会丢数据 |
| 计数与查询 | 约 800 | 24% | 核心 |
| 选项、兼容层、注释 | 剩余 | 36% | 注释不能算 |

154 个 defun，除定义外零引用的只有两个：`keyfreq-char-count`、`keyfreq-used-major-modes`。这两个是给用户配置用的公开 API（README 里写了），删掉等于改 API。

真正删掉的：`keyfreq--table-copy`（11 行）。它做的事和 `copy-hash-table` 一模一样，只是手写了一遍，唯一调用点已改成 `copy-hash-table`。

所以「删一半、功能不减」是伪命题：这个文件里没有 1650 行"以防万一"的抽象，反而是 1650 行各自对应一条功能。我按「拆过度抽象」的标准逐条查了可疑对象：

- `keyfreq--mode-keymaps`、`keyfreq--range-key-table` —— 看着像过度设计，实际是被 `test/keyfreq-ert-tests.el` 覆盖的功能（按模式/按键区间过滤），删了测试就红。
- `keyfreq--rollup-dirty`、`keyfreq--fast-dirty`、`keyfreq--fast-dirty-count` —— 三个"脏"标记语义各不相同（归档滞后、密集行未落盘、脏模式计数），不是重复抽象。
- `keyfreq--save-keys` / `keyfreq--save-locked` / `keyfreq-table-save` —— 三层看着啰嗦，但分别对应「按键流水」「持锁写盘」「对外契约」，合并会重新引入"谁负责释放锁"的歧义。

如果你要的是字面意义的"删一半"，正确做法是砍功能：先把 HTML 报告和 JSON 导出拆成独立文件（`keyfreq-report.el`），主文件立刻降到 2600 行左右。这不是重构，是分家，我可以做，但那不叫"功能不减"。

---

## §3 压测：九个静默失败

新增 `test/keyfreq-adversarial-tests.el`（15 个用例，392 行），全部进 `verify/run-checks.sh`。已修掉的问题：

| 编号 | 症状 | 用例 |
|------|------|------|
| E1 | `keyfreq-char-list` 只读公共表不 flush，字符报表滞后一整个保存周期 | `kadv-char-report-sees-unflushed-characters` |
| E2 | `keyfreq-save-now` 写入全失败仍打印 `data saved`，返回值是 message 的字符串 | `kadv-save-now-does-not-claim-a-failed-save` |
| E4 | 文件里的 `3.0` 浮点计数被 `integerp` 过滤 → 整条命令静默消失 | `kadv-float-count-is-kept-not-dropped` |
| E5 | 排除正则 `("")` 编译成 `\\(?:\\)` 匹配空串 → 所有命令被排除，记录彻底停摆且无提示 | `kadv-empty-exclusion-regexp-is-refused` |
| E6 | flush 中途 `key-description` 抛错 → journal 已清、表只写一半 → 重试双计 | `kadv-flush-failure-does-not-double-count` |
| E7 | 锁目录不存在时静默吞错，保存路径报 `stayed locked`（误导），且整整卡 5 秒重试 | `kadv-unwritable-lock-is-reported-as-unwritable` |
| E8 | 归档写失败后 `keyfreq-table-save` 返回值语义混乱 | `kadv-table-save-returns-nil-when-the-archive-fails` |
| E9 | `process-attributes` 的 `start` 在某些构建返回 `(分子 . 分母)` 而不是整数，`truncate` 直接 `wrong-type-argument`，锁的 PID 复用判定整条失效 | `kadv-stale-lock-with-reused-pid-is-reclaimed` |
| E10 | 磁盘写失败（ENOSPC）时旧文件字节被破坏 | `kadv-failed-write-leaves-the-old-file-intact` |

「网络抖动」在这个模块里没有对应实体：它只碰本地文件，没有网络调用。等价的失效模式是「文件系统抖动」（ENOSPC、目录被删、权限变化、另一个 Emacs 抢锁），上面的 E7/E8/E10 与两个锁竞争用例覆盖了这些。

---

## §4 从零重写：单一日志 + 快照

现在的状态有六个真相来源，全部要在一次 save 里同时对齐：

1. `keyfreq--fast-rows`（密集行，未落盘）
2. `keyfreq--fast-key-journal`（按键流水，未落盘）
3. `keyfreq-table`（公共哈希）
4. `keyfreq-key-table`（按键计数）
5. `keyfreq-char-table`（字符计数，侧车文件）
6. `keyfreq-daily-archive`（按天归档）

任何一个中途失败，都只能靠"下次 merge 收敛"来兜底。Emacs 没有跨文件事务，所以这个设计永远有一小段不一致窗口。

从零写，我会这样做：

- 一个 append-only 日志 `keyfreq.log`，每行一条 JSON：`{"b":"<boot-id>","s":<seq>,"t":<epoch>,"m":"org-mode","c":"forward-char","n":3,"h":12,"k":"C-n"}`。攒 64 条或 2 秒刷一次，`write-region` 一次追加。
- 一个快照 `keyfreq.snapshot`，压缩时 `写临时文件 + rename`（rename 是原子的，这是唯一需要原子性的地方）。
- 恢复 = 读快照 + 顺序重放日志，按 `(boot-id, seq)` 去重。重放天然幂等，崩溃不会双计也不会丢（日志最多丢最后 2 秒的缓冲，可接受且有明确上界）。
- 内存里只剩两个数组加一个待写缓冲，不再有 journal / rollup / dirty 三套标记。
- 归档、字符统计、按键统计全部从日志派生，不再各写一个文件。

**最致命的技术债**：不是性能，是"多文件非原子提交 + 静默留内存"。如果归档目录消失且用户再也不触发保存，计数会一直待在内存里直到 Emacs 退出（`kill-emacs` 也走同一条会失败的路径），用户永远看不到任何提示——但 `keyfreq-save-now` 现在至少会明说没写进去，这是这次修补的下限。第二个债是没有崩溃恢复：`kill -9` 时密集行和 journal 全丢，日志方案能把这个损失压到 2 秒。

---

## §5 Principal Engineer 视角：改了什么，以及坚持不改的

已改：

1. `keyfreq-table-save` / `keyfreq-save-now` 返回真 t/nil，message 与返回值一致（原来返回值是 message 的字符串，调用方无法判断成败）。
2. 锁的三态分开：`absent` / 别人持有 / 根本建不出来。第三种不再说"stayed locked"，也不再等 5 秒（PR 里这条一定被打回：等一个永远不可能出现的锁）。
3. `keyfreq--process-start` 归一化：`(分子 . 分母)` → 整秒，锁的 PID 复用判定才不会 `wrong-type-argument`。
4. 空排除正则：setter 直接 `user-error`，直设时 filter 拒绝编译（匹配空串的一律丢）。
5. flush 原子化：先全部生成 description，成功后才清 journal，再提交。
6. `keyfreq-json-encode` 单遍分桶 + `json-serialize`，顺带把 `json.el` 移出启动路径。

保留不改，写明理由：

- `keyfreq-diagnose` 同时 `message` 又返回字符串：看着是双职责，但批处理里要返回值、交互里要 message，拆成两个函数只会让调用方多写一行。
- 密集行用 `(car . cdr)` 双向量而不是两个独立向量：省一次 `aref`，但如果有人想单独取字符行就得知道这个约定。收益 30–40 ns/键，值。
- `keyfreq--key-entry-p` 这类校验函数保留：它们校验从外部文件读进来的形状，不是"以防万一"的抽象。

---

## §6 凌晨三点：五分钟定位

新增 `M-x keyfreq-diagnose`，输出长这样（实数来自失败场景）：

```
keyfreq: state at 2026-12-06 02:46:11
  file       /Users/x/.emacs.d/keyfreq/stats (116118 bytes, 4000 rows)
  lock       /Users/x/.emacs.d/keyfreq/stats.lock (held by PID 8123 (start 1796496226))
  dense      1 dirty mode(s), 3 journal entries not on disk
  char table 12 entries
  rollup     clean
  last save  2026-12-06 02:40:01, FAILED: counters still in memory
```

判定表（按顺序看，命中即停）：

| 现象 | 根因 | 处理 |
|------|------|------|
| `last save ... FAILED` + `lock ... present but unreadable` | 目录不可写 / 锁文件损坏 | 修目录权限，删锁文件，`M-x keyfreq-save-now` |
| `lock held by PID nnn`，但 `ps` 里没有这个 PID | 陈旧锁（老版本没写 start 时间） | `rm` 锁文件，下一次保存自动接管 |
| `dense` 非 0 且 `last save` 是几小时前 | 自动保存定时器没跑起来 | 看 `keyfreq-incremental-save`、`after-init-hook` 是否被别的包覆盖 |
| `rollup DIRTY` | 归档成功但汇总失败 | 下一次保存会自动修复，不用手改文件 |

这张表取代了以前的排查路径：以前要 `(gethash ...)`、`file-exists-p`、`ps` 三处拼，现在一屏。`keyfreq--last-save` 是新增的状态变量，专门回答"十分钟前那次保存到底写没写"。

---

## §7 如果整个模块删掉

最土、但能解决 90% 问题的版本（40 行，无归档、无锁、无归档合并，只有一个哈希和一个文件）：

```elisp
;;; keyfreq-lite.el --- 只要"哪个命令用得最多"  -*- lexical-binding: t; -*-
(defvar keyfreq-lite-file (expand-file-name "keyfreq-lite.el" user-emacs-directory))
(defvar keyfreq-lite-table (make-hash-table :test 'equal))
(defvar keyfreq-lite-dirty nil)
(defvar keyfreq-lite-timer nil)
(defvar keyfreq-lite-saved-at 0)

(defun keyfreq-lite-record ()
  (when (symbolp real-last-command)
    (let ((key (cons major-mode real-last-command)))
      (puthash key (1+ (gethash key keyfreq-lite-table 0))
               keyfreq-lite-table))
    (setq keyfreq-lite-dirty t)))

(defun keyfreq-lite-save (&optional force)
  (when (and keyfreq-lite-dirty
             (or force (> (- (float-time) keyfreq-lite-saved-at) 300)))
    (let ((print-length nil) (print-level nil))
      (with-temp-file keyfreq-lite-file
        (insert ";; -*- coding: utf-8 -*-\n")
        (prin1 keyfreq-lite-table (current-buffer)))
      (setq keyfreq-lite-dirty nil
            keyfreq-lite-saved-at (float-time)))))

(defun keyfreq-lite-load ()
  (when (file-exists-p keyfreq-lite-file)
    (with-temp-buffer
      (insert-file-contents keyfreq-lite-file)
      (goto-char (point-min))
      (let ((table (ignore-errors (read (current-buffer)))))
        (when (hash-table-p table)
          (maphash (lambda (k v) (puthash k v keyfreq-lite-table)) table))))))

(defun keyfreq-lite-top (n)
  (let (rows (i 0))
    (maphash (lambda (k v) (push (cons v k) rows)) keyfreq-lite-table)
    (dolist (row (sort rows (lambda (a b) (> (car a) (car b)))))
      (when (< i n)
        (princ (format "%6d  %s  [%s]\n" (car row) (cddr row) (nth 1 row)))
        (setq i (1+ i))))))

(keyfreq-lite-load)
(add-hook 'post-command-hook #'keyfreq-lite-record)
(run-with-idle-timer 60 t #'keyfreq-lite-save)
(add-hook 'kill-emacs-hook (lambda () (keyfreq-lite-save t)))
```

它丢掉的正是"需要 2000 行"的那部分：按天归档、跨文件合并、锁、按键/字符报表、HTML。它没有的也正好是最容易出 bug 的部分。如果你只想要"我用得最多的命令是什么"，这 40 行比 3300 行更可靠——因为它没有会不同步的第二份状态。

---

## §8 依赖

```
(require 'cl-lib)   ; 7 处：cl-destructuring-bind ×3、cl-subseq ×2、cl-remove-if、cl-reduce
(unless (fboundp 'json-serialize) (require 'json))
```

零第三方依赖。两处内建库的处理：

- `json.el`：原来无条件 `require`，实测 31.3 ms（这台机器，含字节码加载）。现在只有 Emacs 27 以下才加载；`keyfreq--json-quoted` 用 `(json-serialize "str")` 得到同样的带引号字面量，`json-encode` 只在 fallback 分支里出现。
- `cl-lib`：11.8 ms，7 个调用点。全部换成 `pcase-let` / `seq-subseq` / `seq-remove` / `seq-reduce` 可以去掉，但 `seq` 同样要加载，净收益接近零，且 `cl-destructuring-bind` 的语义（列表解构 + 报错信息）比 `pcase-let` 更直白。判断：留着。

---

## §9 五个最容易偷偷算错的角落

按"线上出错了不会有人发现"排序：

1. **浮点计数**：文件里出现 `3.0`（有人手工改过、别的版本写过），`integerp` 一过滤整条命令消失。用例 `kadv-float-count-is-kept-not-dropped`，断言计数是 3 且有一条 `not integers` 提示。
2. **flush 中途失败的双计**：`key-description` 对某些事件签名会抛错，旧的顺序是「清 journal → 逐条写表」，中途一炸就写一半，下次重试把写过的再加一次。用例 `kadv-flush-failure-does-not-double-count`，断言 journal 长度仍是 2、每条计数仍是 1。
3. **锁创建失败被当成"别人持有"**：用户看到 `stayed locked` 会去找另一个 Emacs，而真正的问题是目录权限。用例 `kadv-unwritable-lock-is-reported-as-unwritable`，断言 message 里必须有 `cannot create` 且**不能**有 `stayed locked`。
4. **PID 复用**：进程退出后锁文件留着，PID 被系统分给别的程序，锁从此永久"活着"。用例 `kadv-stale-lock-with-reused-pid-is-reclaimed`，写一个 start+3600 的假锁，断言被回收。
5. **保存说谎**：写盘全体失败后仍然报 `data saved`，且函数返回值是那段 message 字符串（调用方 if 判断时永远为真）。用例 `kadv-save-now-does-not-claim-a-failed-save` + `kadv-table-save-returns-nil-when-the-archive-fails`。

另外两个不计入前五但同样致命：空排除正则让记录静默停摆（`kadv-empty-exclusion-regexp-is-refused`），ENOSPC 时旧文件被截断（`kadv-failed-write-leaves-the-old-file-intact`）。

这些用例都不是"凑覆盖率"的：每一条都对应一次真实会发生的数据丢失，且在修之前都是红的（我跑过）。

---

## §10 API 与报错：让错误用法第一步就暴露

契约变化（breaking，但换来的是可判断）：

| 函数 | 原来 | 现在 |
|------|------|------|
| `keyfreq-table-save` | 返回 `nil` / message 字符串，无法区分成败 | `t` 表示日志已落盘（视图失败也算成功），`nil` 表示计数还在内存 |
| `keyfreq-save-now` | 打印 `data saved` 后返回那段字符串 | 返回 `t`/`nil`，失败时打印 `NOT saved -- N counters are still in memory` |
| `keyfreq--set-excluded-regexp` | 接受 `("")`，静默停摆 | `user-error`，消息说明"这个模式会匹配所有命令名" |
| `keyfreq--fast-flush` | 出错时留下半应用状态 | 出错即抛出且状态不变，可安全重试 |
| `keyfreq-diagnose` | 不存在 | 返回字符串 + `message`，批处理可 grep |

`keyfreq-table-save` 的 docstring 现在把「什么算成功」写进第一段，`nil` 的后果写进最后一段——因为调用方不看文档，只看返回值。

---

## 验证

`./verify/run-checks.sh` 现在跑 6 套 ERT（39 + 19 + 22 + 6 + 5 + 16 = 107 个用例）、13 次 Python 模型检验、4 个 TLA+ 模块（13210 / 50 / 49 / 20 distinct states，另有 buggy 配置 15 / 14 / 62 / 8），全部通过。逐键基准 `bench/keyfreq-bench.el`，保存基准 `bench/keyfreq-bench-save.el`（含旧遍历的同构复现，用来做 A/B）。

---

## §11 档 2 已实现：日志 + 快照

§4 的方案不是提案，已经替换了旧的每次保存持锁重写。契约变化如下：

| 维度 | 旧 | 新 |
|------|----|----|
| 保存动作 | 持锁、读旧总表、原地合并、重写总表和 `.keys` | 追加一行 JSON 到 `<file>.log`，`O_APPEND`，不取锁 |
| 权威源 | 总表、日归档、`.keys`、`.chars` 四个文件互相追赶 | 日志唯一权威；快照是日志的物化结果；日归档与 `.keys` 是可重建视图 |
| 快照 | 每次保存都重写 | 只在压缩时重写；平时落后是常态 |
| 锁 | 任何保存前都持锁，等 5 秒放弃 | 只有压缩持锁；锁被占用只跳过压缩，不影响保存 |
| 保存返回值 | 全部成功才 `t` | 日志落盘即 `t`；归档/视图失败留 leftover，下次补 |
| 崩溃损失 | 最坏丢掉整次保存 + 锁内未合并的增量 | 最多丢最后 2 秒（一个 autosave 周期） |
| `keyfreq-key-table` | 保存后清空 | 保留为 pending，压缩吸收 `.keys` 时逐条扣减 |

崩溃安全的顺序是：`rename` 活日志 → 读 aside 到大小稳定 → 写快照（头部记 `;; keyfreq-absorbed: <aside>`）→ 静置两轮 10 ms、只折入新增尾部 → 删 aside。读取 = 快照 + 活日志 + 未被点名的 aside；被点名的 aside 只删不回放。`KeyfreqStore.tla` 的 `DeleteMode` 把“提前删 aside”和“重放已点名 aside”都建模成 bug，分别被 `DurableEqualsAccepted` 和 `ReaderNeverAhead` 抓住。

本轮实测：

- 3 个进程 × 100 次保存，连续 5 轮：`entries=100 total=300`，无丢失。
- 每次保存前 `sleep 2ms` 的慢写，3 × 60，连续 3 轮：`total=180`。
- 单进程压缩后快照 41 行；`stats.log` 1,014,290 字节 / 4000 条。
- 基准：旧式 flush 3.12 ms → 新 flush（只写脏行）0.58 ms（5.4x）；4000 条一次 append 21.10 ms；编码 2.28 ms。

已知偏差，写在这里而不是藏起来：

1. `.chars` / `.keys` 视图写失败只报 message，不中止压缩。数据仍在快照与日归档里，视图可由下一次压缩重建；但如果用户只看视图，会短暂看到旧值。
2. 日归档仍是“每次保存增量写 + 失败留 leftover”，不是从日志幂等重放。它保证不丢，但不保证“同一日志重放两次得到同一归档”。要彻底幂等，需要日归档也改成 append-only，这是下一步而不是本轮。
3. 压缩窗口内如果有进程正在写旧 inode，这些行会落进 aside 尾部，靠“静置两轮 + 只折新增”收进来；如果写入方在 20 ms 之后才落盘，仍可能丢——这是 bounded staleness，不是零丢失。

## §12 报告侧的一轮优化：keymap 反向索引（2026-12-13）

报告慢的原因只有一处：`keyfreq--where-is-string` 为每个 (mode, command) 调一次 `where-is-internal`，而 `where-is-internal` 每调一次就扫完整个 mode keymap、它的 parent 链和 `global-map`。真实数据 5,110 个 (mode, command) 对、142 个 mode，等于上千次全表扫描。

改法是把它反过来：每个 keymap 扫一遍，建“命令 → 键序列”的反向索引，按 keymap 对象 `eq` 缓存；解析一个 mode 的命令时按“自身 → `keymap-parent` 链 → `global-map`”就近取第一个命中。这个顺序就是 `where-is-internal` 的搜索顺序，所以语义没变，变的只是谁扫谁。

| 位置 | 前 | 后 |
|------|-----|-----|
| 单次解析（µs） | 112 | 7.2 |
| 5,110 次解析（ms） | 575 | 37 |
| `keyfreq-html`（ms） | 302 | 162 |
| `keyfreq-html-v2`（ms） | 267 | 128 |

输出没有变：同一份真实数据下，新旧代码生成的 HTML 逐字节相同，只差时间戳那一行。这是差分测试的前提——5,110 个命令逐个对比 `where-is-internal` 与索引结果，差异从 500 收敛到 16，剩下的全是 macOS AppKit 事件（`<ns-new-frame>`、`<ns-power-off>`），它们不是人能按的键，`where-is-internal` 本来也会跳过，于是加了 `keyfreq--real-event-p` 过滤。

第二处是 `keyfreq--html-graph-groups`：原先每个 mode 都 `maphash` 整个表，等于 O(modes × entries)；改成先一次分桶到 `by-mode`，再按 mode 遍历。

索引是缓存，缓存叠在可变状态上最容易出的错是“跨报告残留”。两道纪律：每次报告开始与结束都把缓存置 `nil`；报告内不会重新绑定按键（同步 Elisp，中间不跑用户命令）。`verify/tla/KeyfreqIndex.tla` 把这两条写成 `Start` 的清空和 `Rebind` 的守卫，不变量 `AuditMatches` 在“从不清空”的配置下被违反（1180 个可达状态的 fixed 配置通过）。

顺带把 `checkdoc` 从 34 条警告清到 0：文档字符串首行补成完整句子，参数名统一大写，行首左括号改写，`C-n` 这类硬编码键序列换掉。这一层不影响行为，但让下一次改动有干净的基线。


