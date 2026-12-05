;;; keyfreq-tests.el --- ERT suite for keyfreq persistence  -*- lexical-binding: t -*-
;;
;; Run with:
;;
;;   emacs -Q --batch -l test/keyfreq-tests.el -f ert-run-tests-batch-and-exit
;;
;; It builds its own fixtures in a temporary directory and never touches
;; your real `keyfreq-file'.

(require 'ert)
;; keyfreq.el is loaded when the tests run, so the byte compiler cannot know
;; the functions they call; the calls are dynamic and work all the same, and
;; a wrong name still fails loudly at run time.
(eval-when-compile
  (when (boundp 'byte-compile-warnings)     ; only while compiling
    (setq byte-compile-warnings
          (remq 'unresolved
                (if (eq byte-compile-warnings t)
                    byte-compile-warning-types
                  byte-compile-warnings)))))
;; The keyfreq options and internals these tests rebind are special
;; variables.  Declaring them here lets the byte compiler bind them
;; dynamically in a compiled copy of this file; keyfreq.el is only
;; loaded when the tests run, which is too late for the compiler.
(defvar keyfreq--compact-attempt)
(defvar keyfreq--last-keys)
(defvar keyfreq--prompt-advised)
(defvar keyfreq--rollup-dirty)
(defvar keyfreq-daily-archive)
(defvar keyfreq-daily-directory)
(defvar keyfreq-daily-retention)
(defvar keyfreq-excluded-commands)
(defvar keyfreq-file)
(defvar keyfreq-file-lock)
(defvar keyfreq-incremental-save)
(defvar keyfreq-key-file)
(defvar keyfreq-key-table)
(defvar keyfreq-lock-retries)
(defvar keyfreq-mode)
(defvar keyfreq-prompt)
(defvar keyfreq-record-keys)
(defvar keyfreq-record-prompts)
(defvar keyfreq-table)

(require 'cl-lib)

(defvar kf-el (expand-file-name "../keyfreq.el"
                              (file-name-directory
                               (expand-file-name (or load-file-name buffer-file-name)))))

(defvar kf-tmp (make-temp-file "keyfreq-tests-" t))

(defun kf-make-table (entries)
  "Build a keyfreq table from ENTRIES, a list of (MODE CMD COUNT)."
  (let ((h (make-hash-table :test 'equal)))
    (dolist (e entries h)
      (puthash (cons (nth 0 e) (nth 1 e)) (nth 2 e) h))))

(defun kf-fixture (&optional entry-count)
  "Write a synthetic keyfreq log and return its path."
  (let* ((path (make-temp-file (expand-file-name "log-" kf-tmp)))
         (n (or entry-count 300))
         (text
          (with-temp-buffer
            (insert "(")
            (dotimes (i n)
              (prin1 (cons (cons (if (zerop (mod i 3)) 'org-mode 'fundamental-mode)
                                 (intern (format "cmd-%d" i)))
                           (1+ i))
                     (current-buffer))
              (insert "\n"))
            (insert ")")
            (buffer-string))))
    (with-temp-file path (insert text))
    path))

(defun kf-read-entries (file)
  "Independent parser: return the raw entry list of FILE."
  (when (file-exists-p file)
    (with-temp-buffer
      (let ((coding-system-for-read 'utf-8-unix))
        (insert-file-contents file))
      (condition-case nil
          (let ((form (read (current-buffer))))
            (cl-remove-if-not
             (lambda (e) (and (consp e) (consp (car e)) (integerp (cdr e))))
             form))
        (error nil)))))

(defun kf-totals (file)
  (let ((h (make-hash-table :test 'equal)))
    (dolist (e (kf-read-entries file))
      (puthash (car e) (+ (gethash (car e) h 0) (cdr e)) h))
    h))

(defun kf-get (file key) (gethash key (kf-totals file)))

(defun kf-lines (file)
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix)) (insert-file-contents file))
    (split-string (buffer-string) "\n")))

(defun kf-git-diff-size (a b)
  "Real git diff size between A and B, as (insertions . deletions)."
  (with-temp-buffer
    (call-process "git" nil t nil "diff" "--no-index" "--numstat" "--" a b)
    (goto-char (point-min))
    (let ((line (buffer-substring-no-properties
                 (line-beginning-position) (line-end-position))))
      (if (string-match "^\\([0-9]+\\)\t\\([0-9]+\\)" line)
          (cons (string-to-number (match-string 1 line))
                (string-to-number (match-string 2 line)))
        (cons 0 0)))))

(defun kf-save (file table &optional mustsave)
  (let ((keyfreq-file file)
        (keyfreq-file-lock (concat file ".lock")))
    (keyfreq-table-save table mustsave)))

(load kf-el nil t)

(unless (fboundp 'keyfreq--merge-in-place)
  (error "keyfreq.el did not load from %s" kf-el))

(ert-deftest keyfreq-persist-existing-counters-rewritten-in-place ()
  "existing counters are rewritten in place"
  (let*
      ((file (kf-fixture)) (orig (kf-fixture)) (before (kf-totals file))
       (nlines (length (kf-lines file))))
    (copy-file file orig t)
    (kf-save file
             (kf-make-table
              '((org-mode cmd-0 5) (org-mode cmd-3 12)
                (fundamental-mode cmd-1 1)))
             t)
    (should
     (= (+ 5 (gethash '(org-mode . cmd-0) before))
        (kf-get file '(org-mode . cmd-0))))
    (should
     (= (+ 12 (gethash '(org-mode . cmd-3) before))
        (kf-get file '(org-mode . cmd-3))))
    (should
     (= (+ 1 (gethash '(fundamental-mode . cmd-1) before))
        (kf-get file '(fundamental-mode . cmd-1))))
    (should (equal (cons 3 3) (kf-git-diff-size orig file)))
    (should (= nlines (length (kf-lines file))))
    (should
     (equal (mapcar #'car (kf-read-entries orig))
            (mapcar #'car (kf-read-entries file))))
    (delete-file file) (delete-file orig))
)

(ert-deftest keyfreq-persist-unknown-keys-are-appended ()
  "unknown keys are appended, nothing else moves"
  (let* ((file (kf-fixture)) (orig (kf-fixture)))
    (copy-file file orig t)
    (kf-save file
             (kf-make-table
              '((org-mode brand-new-a 3) (prog-mode brand-new-b 1)))
             t)
    (should (= 3 (kf-get file '(org-mode . brand-new-a))))
    (should (= 1 (kf-get file '(prog-mode . brand-new-b))))
    (should (equal (cons 2 0) (kf-git-diff-size orig file)))
    (let ((new (kf-lines file)) (old (kf-lines orig)))
      (should
       (cl-every
        (lambda (l) (or (not (string-prefix-p "((" l)) (member l new)))
        old))
      (should (string= ")" (car (last (kf-lines file)))))
      (should
       (= (length (kf-read-entries file))
          (hash-table-count (kf-totals file)))))
    (delete-file file) (delete-file orig))
)

(ert-deftest keyfreq-persist-no-drift-over-many-saves ()
  "no drift over many incremental saves"
  (let*
      ((file (kf-fixture)) (expected (kf-totals file))
       (keys
        (let (ks) (maphash (lambda (k _v) (push k ks)) expected) ks)))
    (dotimes (i 30)
      (let*
          ((key (nth (mod (* i 37) (length keys)) keys)) (delta (1+ i)))
        (puthash key (+ (gethash key expected 0) delta) expected)
        (kf-save file
                 (kf-make-table (list (list (car key) (cdr key) delta)))
                 t)))
    (let ((actual (kf-totals file)) (bad nil))
      (maphash
       (lambda (k v)
         (unless (equal v (gethash k actual :missing))
           (setq bad (cons k bad))))
       expected)
      (should (null bad))
      (should (= (hash-table-count expected) (hash-table-count actual))))
    (delete-file file))
)

(ert-deftest keyfreq-persist-unicode-survives-byte-for-byte ()
  "unicode symbols survive byte for byte"
  (let*
      ((file (make-temp-file (expand-file-name "uni-" kf-tmp)))
       (orig (make-temp-file (expand-file-name "uni0-" kf-tmp)))
       (weird (intern "hippie-expand​")))
    (with-temp-file file
      (insert "(")
      (prin1 (cons (cons 'fundamental-mode weird) 7) (current-buffer))
      (insert "\n")
      (prin1 (cons (cons 'org-mode 'org-return) 11) (current-buffer))
      (insert "\n)"))
    (copy-file file orig t)
    (kf-save file
             (kf-make-table (list (list 'fundamental-mode weird 1))) t)
    (should (= 8 (kf-get file (cons 'fundamental-mode weird))))
    (should (equal (cons 1 1) (kf-git-diff-size orig file)))
    (should
     (with-temp-buffer
       (let ((coding-system-for-read 'utf-8-unix))
         (insert-file-contents file))
       (string-match-p "​" (buffer-string))))
    (delete-file file) (delete-file orig))
)

(ert-deftest keyfreq-persist-failed-write-keeps-the-deltas ()
  "a failed write keeps the deltas and does not duplicate them"
  (let*
      ((file (kf-fixture)) (orig (kf-fixture))
       (table (kf-make-table '((org-mode cmd-0 5)))))
    (copy-file file orig t)
    (cl-letf
        (((symbol-function 'keyfreq--write-file)
          (lambda (&rest _) (error "simulated disk full"))))
      (kf-save file table t))
    (should (equal 0 (car (kf-git-diff-size orig file))))
    (should (= 5 (gethash '(org-mode . cmd-0) table)))
    (kf-save file table t)
    (should
     (= (+ 5 (kf-get orig '(org-mode . cmd-0)))
        (kf-get file '(org-mode . cmd-0))))
    (delete-file file) (delete-file orig))
)

(ert-deftest keyfreq-persist-live-lock-blocks-a-non-mandatory-save ()
  "a live lock blocks a non-mandatory save"
  (let
      ((file (kf-fixture)) (table (kf-make-table '((org-mode cmd-0 5)))))
    (let ((keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
      (write-region "1" nil keyfreq-file-lock nil 'nomessage)
      (keyfreq-table-save table nil)
      (should (= 5 (gethash '(org-mode . cmd-0) table)))
      (should (= 1 (kf-get file '(org-mode . cmd-0))))
      (ignore-errors (delete-file keyfreq-file-lock)))
    (delete-file file))
)

(ert-deftest keyfreq-persist-empty-or-unparsable-file-is-regenerated ()
  "an empty or unparsable file is regenerated"
  (let ((file (make-temp-file (expand-file-name "empty-" kf-tmp))))
    (kf-save file (kf-make-table '((org-mode cmd-0 4))) t)
    (should (= 4 (kf-get file '(org-mode . cmd-0))))
    (with-temp-file file (insert "garbage\n"))
    (kf-save file (kf-make-table '((org-mode cmd-0 2))) t)
    (should (= 2 (kf-get file '(org-mode . cmd-0)))) (delete-file file))
)

(ert-deftest keyfreq-persist-full-rewrite-is-a-fixed-point ()
  "full rewrite (incremental disabled) is a fixed point too"
  (let*
      ((file (kf-fixture)) (orig (kf-fixture))
       (prev (make-temp-file (expand-file-name "prev-" kf-tmp)))
       (keyfreq-incremental-save nil))
    (copy-file file orig t)
    (kf-save file (kf-make-table '((org-mode cmd-0 5))) t)
    (should (= 6 (kf-get file '(org-mode . cmd-0))))
    (should
     (< (let ((d (kf-git-diff-size orig file))) (+ (car d) (cdr d))) 20))
    (copy-file file prev t)
    (kf-save file (kf-make-table '((org-mode cmd-3 7))) t)
    (should
     (< (let ((d (kf-git-diff-size prev file))) (+ (car d) (cdr d))) 20))
    (delete-file file) (delete-file orig) (delete-file prev))
)

(ert-deftest keyfreq-persist-sort-file-keeps-every-entry ()
  "keyfreq-sort-file keeps every entry"
  (let ((file (kf-fixture)))
    (let ((keyfreq-file file)) (keyfreq-sort-file))
    (should (= 300 (length (kf-read-entries file))))
    (should
     (let
         ((s
           (mapcar (lambda (e) (prin1-to-string (car e)))
                   (kf-read-entries file))))
       (equal s (sort (copy-sequence s) #'string<))))
    (delete-file file))
)

(ert-deftest keyfreq-persist-excluded-commands-are-not-written ()
  "excluded commands are not written"
  (let* ((file (kf-fixture)) (keyfreq-excluded-commands '(cmd-0)))
    (kf-save file (kf-make-table '((org-mode cmd-0 9))) t)
    (should (= 1 (kf-get file '(org-mode . cmd-0)))) (delete-file file))
)

(ert-deftest keyfreq-persist-truncated-file-is-salvaged ()
  "a truncated file is salvaged, not wiped"
  (let*
      ((file (make-temp-file (expand-file-name "trunc-" kf-tmp)))
       (size nil))
    (with-temp-file file
      (insert "(")
      (dotimes (i 500)
        (prin1 (cons (cons 'org-mode (intern (format "c%d" i))) (1+ i))
               (current-buffer))
        (insert "\n"))
      (insert "(("))
    (setq size (file-attribute-size (file-attributes file)))
    (kf-save file (kf-make-table '((org-mode c0 5))) t)
    (should (consp (kf-read-entries file)))
    (should (= 500 (length (kf-read-entries file))))
    (should (= 6 (kf-get file '(org-mode . c0))))
    (should
     (> (file-attribute-size (file-attributes file)) (* size 0.8)))
    (should
     (consp
      (directory-files (file-name-directory file) t
                       (concat
                        (regexp-quote (file-name-nondirectory file))
                        "\\.corrupt"))))
    (dolist
        (b
         (directory-files (file-name-directory file) t
                          (concat
                           (regexp-quote (file-name-nondirectory file))
                           "\\.corrupt")))
      (delete-file b))
    (delete-file file))
)

(ert-deftest keyfreq-persist-unterminated-file-is-repaired ()
  "a file without a closing paren is repaired, nothing is written outside the list"
  (let ((file (make-temp-file (expand-file-name "noclose-" kf-tmp))))
    (with-temp-file file
      (insert "(\n((org-mode . org-return) . 10)\n;; trailing comment\n"))
    (kf-save file
             (kf-make-table
              '((org-mode brand-new 3) (org-mode org-return 1)))
             t)
    (should (consp (kf-read-entries file)))
    (should (= 3 (kf-get file '(org-mode . brand-new))))
    (should (= 11 (kf-get file '(org-mode . org-return))))
    (dolist
        (b
         (directory-files (file-name-directory file) t
                          (concat
                           (regexp-quote (file-name-nondirectory file))
                           "\\.corrupt")))
      (delete-file b))
    (delete-file file))
)

(ert-deftest keyfreq-persist-file-modes-are-preserved ()
  "file modes: new files get 0644, existing modes are preserved"
  (let
      ((new
        (expand-file-name (format "mode-new-%d.log" (random 100000))
                          kf-tmp))
       (old
        (expand-file-name (format "mode-old-%d.log" (random 100000))
                          kf-tmp)))
    (ignore-errors (delete-file new))
    (kf-save new (kf-make-table '((org-mode cmd-0 1))) t)
    (should (= 420 (logand 511 (file-modes new))))
    (with-temp-file old (insert "(\n((org-mode . org-return) . 1)\n)"))
    (set-file-modes old 384)
    (kf-save old (kf-make-table '((org-mode org-return 1))) t)
    (should (= 384 (logand 511 (file-modes old)))) (delete-file new)
    (delete-file old))
)

(ert-deftest keyfreq-persist-every-save-writes-the-daily-file ()
  "每一笔保存同时写入当天的日文件"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . cmd-0) . 100)\n)"))
    (keyfreq-table-save
     (kf-make-table '((org-mode cmd-0 7) (org-mode cmd-new 2))) t)
    (should (file-exists-p (keyfreq--daily-file)))
    (should (file-exists-p (keyfreq--daily-baseline)))
    (should (= 7 (kf-get (keyfreq--daily-file) '(org-mode . cmd-0))))
    (should (= 2 (kf-get (keyfreq--daily-file) '(org-mode . cmd-new))))
    (should (= 107 (kf-get file '(org-mode . cmd-0))))
    (should (= 7 (gethash '(org-mode . cmd-0) (keyfreq--range-table 1))))
    (should
     (= 7 (gethash '(org-mode . cmd-0) (keyfreq--range-table 30))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-rollup-rebuilt-from-baseline-and-days ()
  "汇总可以从基线加日文件重建"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . cmd-0) . 100)\n)"))
    (keyfreq-table-save (kf-make-table '((org-mode cmd-0 7))) t)
    (with-temp-file file (insert "()))")) (keyfreq-rebuild-rollup)
    (should (= 107 (kf-get file '(org-mode . cmd-0))))
    (should (integerp (cdr (car (kf-read-entries file)))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-no-daily-archive-behaves-as-before ()
  "关闭日归档时行为与以前一致"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-daily-archive nil) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock")))
    (setq keyfreq--rollup-dirty nil) (with-temp-file file (insert "()"))
    (keyfreq-table-save (kf-make-table '((org-mode cmd-0 4))) t)
    (should (not (file-exists-p keyfreq-daily-directory)))
    (should (= 4 (kf-get file '(org-mode . cmd-0))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-no-daily-archive-failed-rollup-keeps-deltas ()
  "关闭日归档且汇总写入失败时保留增量"
  (let*
      ((dir (make-temp-file "keyfreq-no-archive-" t))
       (file (expand-file-name "keyfreq-log" dir)) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-daily-archive nil)
       (table (kf-make-table '((org-mode cmd-0 4)))))
    (setq keyfreq--rollup-dirty nil) (with-temp-file file (insert "()"))
    (cl-letf
        (((symbol-function 'keyfreq--write-rollup)
          (lambda (_pending) nil)))
      (keyfreq--save-locked table))
    (should (= 4 (gethash '(org-mode . cmd-0) table)))
    (keyfreq-table-save table t)
    (should (= 4 (kf-get file '(org-mode . cmd-0))))
    (should (zerop (hash-table-count table))) (delete-directory dir t))
)

(ert-deftest keyfreq-persist-keys-are-recorded-and-merged-in-place ()
  "按键会被单独记录，且第二次保存原地合并"
  (let*
      ((dir (make-temp-file "keyfreq-keys-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-record-keys t) (keyfreq-key-file nil)
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . org-return) . 100)\n)"))
    (dotimes (_ 2)
      (setq major-mode 'org-mode real-last-command 'org-return
            keyfreq--last-keys "RET")
      (keyfreq--record-keys))
    (should
     (= 2 (gethash (list 'org-mode 'org-return "RET") keyfreq-key-table)))
    (keyfreq-table-save (kf-make-table '((org-mode org-return 2))) t)
    (should (file-exists-p (concat file ".keys")))
    (should
     (= 2
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--read-file-entries (concat file ".keys")))))
    (let ((lines (kf-lines (concat file ".keys"))))
      (setq major-mode 'org-mode real-last-command 'org-return
            keyfreq--last-keys "RET")
      (keyfreq--record-keys)
      (keyfreq-table-save (kf-make-table '((org-mode org-return 1))) t)
      (should
       (= (length lines) (length (kf-lines (concat file ".keys")))))
      (should
       (= 3
          (gethash (list 'org-mode 'org-return "RET")
                   (keyfreq--read-file-entries (concat file ".keys"))))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-keys-are-archived-per-day-with-counters ()
  "按键与计数一起按天归档"
  (let*
      ((dir (make-temp-file "keyfreq-keydays-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-record-keys t) (keyfreq-key-file nil)
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . org-return) . 100)\n)"))
    (setq major-mode 'org-mode real-last-command 'org-return
          keyfreq--last-keys "RET")
    (keyfreq--record-keys)
    (keyfreq-table-save (kf-make-table '((org-mode org-return 1))) t)
    (should (file-exists-p (keyfreq--key-daily-file)))
    (should
     (equal (file-name-base (keyfreq--daily-file))
            (file-name-base (keyfreq--key-daily-file))))
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--read-file-entries (keyfreq--key-daily-file)))))
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--read-file-entries (concat file ".keys")))))
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--range-key-table 1))))
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--range-key-table 30))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-failed-key-archive-keeps-deltas-in-memory ()
  "日按键归档失败时增量留在内存里"
  (let*
      ((dir (make-temp-file "keyfreq-keydays-fail-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-record-keys t) (keyfreq-key-file nil)
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . org-return) . 1)\n)"))
    (setq major-mode 'org-mode real-last-command 'org-return
          keyfreq--last-keys "RET")
    (keyfreq--record-keys)
    (cl-letf
        (((symbol-function 'keyfreq--archive-day-keys)
          (lambda (_pending) (error "disk is full"))))
      (keyfreq--save-locked (kf-make-table '((org-mode org-return 1)))))
    (should
     (= 1 (gethash (list 'org-mode 'org-return "RET") keyfreq-key-table)))
    (should (not (file-exists-p (concat file ".keys"))))
    (keyfreq-table-save (kf-make-table '((org-mode org-return 1))) t)
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--read-file-entries (concat file ".keys")))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-no-key-file-when-recording-is-off ()
  "关闭记录时不会产生按键文件"
  (let*
      ((dir (make-temp-file "keyfreq-nokeys-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-record-keys nil)
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil) (with-temp-file file (insert "()"))
    (setq major-mode 'org-mode real-last-command 'org-return
          keyfreq--last-keys "RET")
    (keyfreq--record-keys)
    (should (zerop (hash-table-count keyfreq-key-table)))
    (keyfreq-table-save (kf-make-table '((org-mode org-return 1))) t)
    (should (not (file-exists-p (concat file ".keys"))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-prompt-keys-are-recorded ()
  "提示符里直接读的键也会被记下"
  (let
      ((keyfreq-record-keys t) (keyfreq-record-prompts t)
       (keyfreq-table (make-hash-table :test 'equal))
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (with-temp-buffer
      (setq major-mode 'org-mode) (keyfreq--enable-prompt-advice)
      (dolist
          (pair '((read-event . 121) (read-char . 110) (read-key . 121)))
        (setq unread-command-events (list (cdr pair)))
        (funcall (car pair) "p: "))
      (keyfreq--disable-prompt-advice)
      (should
       (= 3 (gethash (cons 'org-mode 'keyfreq-prompt) keyfreq-table)))
      (should
       (= 2
          (gethash (list 'org-mode 'keyfreq-prompt "y")
                   keyfreq-key-table)))
      (should
       (= 1
          (gethash (list 'org-mode 'keyfreq-prompt "n")
                   keyfreq-key-table)))))
)

(ert-deftest keyfreq-persist-prompt-keys-stop-when-turned-off ()
  "关掉后不再记录提示符按键"
  (let
      ((keyfreq-record-keys t) (keyfreq-record-prompts t)
       (keyfreq-table (make-hash-table :test 'equal))
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (with-temp-buffer
      (setq major-mode 'org-mode) (keyfreq--enable-prompt-advice)
      (keyfreq--disable-prompt-advice)
      (setq unread-command-events (list 121)) (read-event "p: ")
      (should (zerop (hash-table-count keyfreq-table)))))
)

(ert-deftest keyfreq-persist-disabling-the-mode-removes-prompt-advice ()
  "关掉 keyfreq-mode 会一并卸下提示符 advice"
  (let
      ((keyfreq-record-prompts t)
       (keyfreq-table (make-hash-table :test 'equal))
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (with-temp-buffer
      (setq major-mode 'org-mode) (keyfreq-mode 1)
      (should keyfreq--prompt-advised) (keyfreq-mode 0)
      (should (not keyfreq--prompt-advised))
      (setq unread-command-events (list 121)) (read-event "p: ")
      (should (zerop (hash-table-count keyfreq-table)))))
)

(ert-deftest keyfreq-persist-reset-clears-keys-and-archives ()
  "reset 会同时清掉按键文件与日归档"
  (let*
      ((dir (make-temp-file "keyfreq-reset-" t))
       (file (expand-file-name "keyfreq-log" dir)) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-key-file nil)
       (keyfreq-table (make-hash-table :test 'equal))
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . cmd-0) . 5))"))
    (with-temp-file (concat file ".keys")
      (insert "(((org-mode cmd-0 \"RET\") . 2))"))
    (make-directory (keyfreq--daily-dir) t)
    (with-temp-file (keyfreq--daily-file)
      (insert "(((org-mode . cmd-0) . 3))"))
    (with-temp-file (keyfreq--daily-baseline)
      (insert "(((org-mode . cmd-0) . 2))"))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (keyfreq-reset))
    (should (not (file-exists-p keyfreq-file)))
    (should (not (file-exists-p (concat file ".keys"))))
    (should (not (file-directory-p (keyfreq--daily-dir))))
    (should (zerop (hash-table-count keyfreq-table)))
    (should (zerop (hash-table-count keyfreq-key-table)))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-damaged-key-file-is-backed-up-and-rewritten ()
  "损坏的按键文件会被备份并重写，而不是永远失败"
  (let*
      ((dir (make-temp-file "keyfreq-keysbad-" t))
       (file (expand-file-name "keyfreq-log" dir)) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock")) (keyfreq-record-keys t)
       (keyfreq-key-file nil)
       (keyfreq-key-table (make-hash-table :test 'equal)))
    (setq keyfreq--rollup-dirty nil) (with-temp-file file (insert "()"))
    (with-temp-file (concat file ".keys") (insert "not-a-list"))
    (setq major-mode 'org-mode real-last-command 'org-return
          keyfreq--last-keys "RET")
    (keyfreq--record-keys)
    (keyfreq-table-save (kf-make-table '((org-mode org-return 1))) t)
    (should
     (= 1
        (gethash (list 'org-mode 'org-return "RET")
                 (keyfreq--read-file-entries (concat file ".keys")))))
    (should
     (consp
      (directory-files (file-name-directory file) t
                       (concat
                        (regexp-quote
                         (file-name-nondirectory (concat file ".keys")))
                        "\\.corrupt"))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-mustsave-gives-up-on-a-live-lock ()
  "mustsave 遇到活锁会按时放弃，不再无限等待"
  (let*
      ((file (kf-fixture)) (table (kf-make-table '((org-mode cmd-0 5))))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (holder (start-process "keyfreq-test-lock" nil "sleep" "5")))
    (write-region (number-to-string (process-id holder)) nil
                  keyfreq-file-lock nil 'nomessage)
    (let ((keyfreq-lock-retries 2)) (keyfreq-table-save table t))
    (should (= 5 (gethash '(org-mode . cmd-0) table)))
    (should (= 1 (kf-get file '(org-mode . cmd-0))))
    (delete-process holder)
    (ignore-errors (delete-file keyfreq-file-lock)) (delete-file file))
)

(ert-deftest keyfreq-persist-rebuild-and-sort-hold-the-lock ()
  "重建与排序在读写期间持锁并校验所有权"
  (let*
      ((dir (make-temp-file "keyfreq-maintenance-" t))
       (file (expand-file-name "keyfreq-log" dir)) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-daily-directory (expand-file-name "days" dir)))
    (setq keyfreq--rollup-dirty nil)
    (with-temp-file file (insert "(((org-mode . old) . 9))"))
    (make-directory keyfreq-daily-directory)
    (with-temp-file (keyfreq--daily-baseline)
      (insert "(((org-mode . rebuilt) . 3))"))
    (write-region (number-to-string (emacs-pid)) nil keyfreq-file-lock
                  nil 'silent)
    (should
     (condition-case nil (progn (keyfreq-rebuild-rollup) nil)
       (user-error t)))
    (should (= 9 (kf-get file '(org-mode . old))))
    (should
     (condition-case nil (progn (keyfreq-sort-file) nil) (user-error t)))
    (should
     (and (file-exists-p keyfreq-file-lock)
          (eq (keyfreq-file-owner) (emacs-pid))))
    (delete-file keyfreq-file-lock) (keyfreq-rebuild-rollup)
    (should
     (and (= 3 (kf-get file '(org-mode . rebuilt)))
          (not (file-exists-p keyfreq-file-lock))))
    (keyfreq-sort-file) (should (not (file-exists-p keyfreq-file-lock)))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-sort-does-not-overwrite-damaged-data ()
  "排序遇到损坏文件时不覆盖原数据"
  (let*
      ((dir (make-temp-file "keyfreq-sort-damaged-" t))
       (file (expand-file-name "keyfreq-log" dir)) (keyfreq-file file)
       (keyfreq-file-lock (concat file ".lock"))
       (before "(((org-mode . keep) . 7)\n") (failure nil))
    (with-temp-file file (insert before))
    (condition-case err (keyfreq-sort-file) (error (setq failure err)))
    (should (not (null failure)))
    (should
     (equal before
            (with-temp-buffer
              (insert-file-contents file) (buffer-string))))
    (should (not (file-exists-p keyfreq-file-lock)))
    (delete-directory dir t))
)

(defun kf-day (dir date count)
  "Write a day archive for DATE holding COUNT, counters and keys alike."
  (let ((log (make-hash-table :test 'equal))
        (key (make-hash-table :test 'equal)))
    (puthash '(org-mode . next-line) count log)
    (puthash (list 'org-mode 'next-line "C-n") count key)
    (keyfreq--write-table log (expand-file-name (concat date ".log") dir))
    (keyfreq--write-table key (expand-file-name (concat date ".keys") dir))))

(defun kf-archive-total ()
  "Sum every counter archive, the way the All time view does."
  (let ((h (make-hash-table :test 'equal)))
    (dolist (f (keyfreq--archive-files))
      (maphash (lambda (k c) (puthash k (+ c (gethash k h 0)) h))
               (keyfreq--read-file-entries f)))
    (gethash '(org-mode . next-line) h)))

(defun kf-archive-key-total ()
  "Sum every recorded-key archive, the way the All time view does."
  (let ((h (make-hash-table :test 'equal)))
    (dolist (f (keyfreq--archive-key-files))
      (maphash (lambda (k c) (puthash k (+ c (gethash k h 0)) h))
               (keyfreq--read-file-entries f)))
    (gethash (list 'org-mode 'next-line "C-n") h)))

(defun kf-months (file)
  "Return (PERIOD . COUNT) for the month snapshots of FILE."
  (mapcar (lambda (snapshot)
            (cons (car snapshot)
                  (gethash '(org-mode . next-line)
                           (keyfreq--snapshot-count snapshot))))
          (keyfreq--archive-snapshots file)))

(ert-deftest keyfreq-persist-compaction-folds-days-into-months ()
  "压缩把旧日文件折进月文件，总数不变"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 200) 5)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 150) 7)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 100) 3)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 1) 100)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (let*
        ((before (kf-archive-total))
         (keys-before (kf-archive-key-total))
         (result (keyfreq--compact-locked 90 nil)))
      (should (= before (kf-archive-total)))
      (should (= keys-before (kf-archive-key-total)))
      (should (= 3 (car result))) (should (= 3 (nth 1 result)))
      (should (= 2 (length (keyfreq--daily-files))))
      (should
       (and (file-exists-p (keyfreq--daily-file 1))
            (file-exists-p (keyfreq--daily-file 0))))
      (should
       (= 300
          (gethash '(org-mode . next-line) (keyfreq--range-table 30))))
      (should (= 5 (length (keyfreq--archive-files))))
      (should (not (file-exists-p (keyfreq--compact-dir)))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-second-compaction-is-a-no-op ()
  "再压缩一次：无事可做，且不会重复计数"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 150) 7)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (keyfreq--compact-locked 90 nil)
    (let
        ((before (kf-archive-total))
         (result (keyfreq--compact-locked 90 nil)))
      (should (= 0 (car result))) (should (= 0 (nth 1 result)))
      (should (= before (kf-archive-total))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-periods-identical-before-and-after-compaction ()
  "压缩前后报告看到的周期完全一致"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 400) 5)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 200) 3)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (with-temp-file file (insert "()"))
    (let*
        ((before (kf-months file))
         (result (keyfreq--compact-locked 90 nil))
         (after (kf-months file)))
      (should (equal (mapcar #'car before) (mapcar #'car after)))
      (should (equal (mapcar #'cdr before) (mapcar #'cdr after)))
      (should (equal "now" (car (car after))))
      (should (= 2 (car result))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-rollup-rebuild-includes-months ()
  "重建汇总会把月文件一起算进去"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 150) 7)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 100) 3)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (let ((before (kf-archive-total)))
      (keyfreq--compact-locked 90 nil) (keyfreq--rebuild-rollup-locked)
      (should (= before (kf-get file '(org-mode . next-line)))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-existing-month-is-merged-and-commit-is-repeatable ()
  "已存在的月文件是被并入而不是被覆盖，且提交可以重来"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (stage nil))
    (make-directory keyfreq-daily-directory t)
    (let
        ((month (make-hash-table :test 'equal))
         (day (make-hash-table :test 'equal)))
      (puthash '(org-mode . next-line) 10 month)
      (puthash '(org-mode . next-line) 4 day)
      (keyfreq--write-table month (keyfreq--month-file "2020-05"))
      (keyfreq--write-table day
                            (expand-file-name "2020-05-03.log"
                                              keyfreq-daily-directory)))
    (setq stage (keyfreq--compact-dir)) (make-directory stage t)
    (rename-file (keyfreq--month-file "2020-05")
                 (expand-file-name "2020-05.old.log" stage) t)
    (rename-file
     (expand-file-name "2020-05-03.log" keyfreq-daily-directory)
     (expand-file-name "2020-05-03.log" stage) t)
    (should (= 1 (keyfreq--compact-commit "log" #'keyfreq--month-file)))
    (should
     (= 14
        (kf-get (keyfreq--month-file "2020-05") '(org-mode . next-line))))
    (should
     (not (file-exists-p (expand-file-name "2020-05-03.log" stage))))
    (should
     (not (file-exists-p (expand-file-name "2020-05.old.log" stage))))
    (make-directory stage t)
    (let
        ((day (make-hash-table :test 'equal))
         (old (make-hash-table :test 'equal)))
      (puthash '(org-mode . next-line) 4 day)
      (puthash '(org-mode . next-line) 10 old)
      (keyfreq--write-table old
                            (expand-file-name "2020-05.old.log" stage))
      (keyfreq--write-table day
                            (expand-file-name "2020-05-03.log" stage)))
    (keyfreq--compact-commit "log" #'keyfreq--month-file)
    (should
     (= 14
        (kf-get (keyfreq--month-file "2020-05") '(org-mode . next-line))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-interrupted-compaction-is-finished-next-time ()
  "中断的压缩由下一次收尾，数据不会丢也不会翻倍"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 100) 42)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (make-directory (keyfreq--compact-dir) t)
    (rename-file (keyfreq--daily-file 100)
                 (expand-file-name
                  (concat (keyfreq--daily-date 100) ".log")
                  (keyfreq--compact-dir))
                 t)
    (let ((during (kf-archive-total)))
      (should (= 200 during))
      (should (= 1 (car (keyfreq--compact-finish))))
      (should (= 242 (kf-archive-total)))
      (should (= 0 (car (keyfreq--compact-finish))))
      (should (= 242 (kf-archive-total))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-retention-floor-is-enforced ()
  "保留期的下限被挡住"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (should (null (ignore-errors (keyfreq--compact-days nil))))
    (should (null (ignore-errors (keyfreq--compact-days 29))))
    (should (= 30 (keyfreq--compact-days 30)))
    (should (= 90 (keyfreq--compact-days 90)))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 40) 11)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 29) 22)
    (keyfreq--compact-locked 30 nil)
    (should (not (file-exists-p (keyfreq--daily-file 40))))
    (should (file-exists-p (keyfreq--daily-file 29)))
    (should
     (= 22 (gethash '(org-mode . next-line) (keyfreq--range-table 30))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-retention-compacts-on-save-once-a-day ()
  "设了保留期后，保存时自动压缩，且一天只试一次"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock"))
       (keyfreq-daily-retention 90) (keyfreq--compact-attempt nil))
    (setq keyfreq--rollup-dirty nil)
    (make-directory keyfreq-daily-directory t)
    (with-temp-file file (insert "(((org-mode . next-line) . 100)\n)"))
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 150) 7)
    (keyfreq-table-save (kf-make-table '((org-mode next-line 5))) t)
    (should (not (file-exists-p (keyfreq--daily-file 150))))
    (should
     (= 7
        (kf-get
         (keyfreq--month-file (substring (keyfreq--daily-date 150) 0 7))
         '(org-mode . next-line))))
    (should (= 5 (kf-get (keyfreq--daily-file) '(org-mode . next-line))))
    (should (= 105 (kf-get file '(org-mode . next-line))))
    (should (equal keyfreq--compact-attempt (keyfreq--daily-date)))
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 160) 9)
    (keyfreq-table-save (kf-make-table '((org-mode next-line 1))) t)
    (should (file-exists-p (keyfreq--daily-file 160)))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-months-fold-into-years ()
  "按年聚合：老月份折进年文件，总数不变"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (dolist
        (spec
         '(("2021-03-10" 5) ("2021-07-02" 7) ("2022-01-09" 3)
           ("2022-11-30" 11)))
      (kf-day keyfreq-daily-directory (nth 0 spec) (nth 1 spec)))
    (let*
        ((before (kf-archive-total))
         (result (keyfreq--compact-locked 30 1)))
      (should (= before (kf-archive-total)))
      (should (> (nth 1 result) 0)) (should (> (nth 2 result) 0))
      (should (file-exists-p (keyfreq--year-file "2021")))
      (should (file-exists-p (keyfreq--year-file "2022")))
      (should
       (= 12
          (kf-get (keyfreq--year-file "2021") '(org-mode . next-line))))
      (should
       (= 14
          (kf-get (keyfreq--year-file "2022") '(org-mode . next-line))))
      (should (not (file-exists-p (keyfreq--month-file "2021-03"))))
      (should (= 2 (length (keyfreq--archive-files))))
      (should
       (= 12
          (gethash (list 'org-mode 'next-line "C-n")
                   (keyfreq--read-file-entries
                    (keyfreq--year-key-file "2021"))))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-report-offers-year-and-month-sections ()
  "报告同时给出年和月的累计截面"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (with-temp-file file (insert "(((org-mode . next-line) . 17)\n)"))
    (let
        ((one (make-hash-table :test 'equal))
         (two (make-hash-table :test 'equal))
         (three (make-hash-table :test 'equal)))
      (puthash '(org-mode . next-line) 10 one)
      (puthash '(org-mode . next-line) 5 two)
      (puthash '(org-mode . next-line) 2 three)
      (keyfreq--write-table one (keyfreq--year-file "2021"))
      (keyfreq--write-table two (keyfreq--month-file "2026-09"))
      (keyfreq--write-table three (keyfreq--daily-file 0))
      (let*
          ((snaps (keyfreq--archive-snapshots file))
           (periods (mapcar #'car snaps))
           (counts
            (mapcar
             (lambda (s)
               (gethash '(org-mode . next-line)
                        (keyfreq--snapshot-count s)))
             snaps)))
        (should (equal (list "now" "2026" "2021") periods))
        (should (equal '(17 7 10) counts))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-last-year-is-not-dropped ()
  "只有年文件时，最后一年不会被丢掉"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (with-temp-file file (insert "()"))
    (let
        ((one (make-hash-table :test 'equal))
         (two (make-hash-table :test 'equal)))
      (puthash '(org-mode . next-line) 10 one)
      (puthash '(org-mode . next-line) 4 two)
      (keyfreq--write-table one (keyfreq--year-file "2021"))
      (keyfreq--write-table two (keyfreq--year-file "2022")))
    (should
     (equal '("now" "2022" "2021")
            (mapcar #'car (keyfreq--archive-snapshots file))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-compaction-after-year-folding-is-a-no-op ()
  "按年聚合后再压一次：无事可做"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (kf-day keyfreq-daily-directory "2021-03-10" 5)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 200)
    (keyfreq--compact-locked 30 1)
    (let
        ((before (kf-archive-total))
         (result (keyfreq--compact-locked 30 1)))
      (should (= 0 (nth 0 result))) (should (= 0 (nth 1 result)))
      (should (= 0 (nth 2 result)))
      (should (= before (kf-archive-total))))
    (delete-directory dir t))
)

(ert-deftest keyfreq-persist-menu-order-starts-at-all-time ()
  "菜单顺序：All time、Today、7 天、30 天、本年、往年由新到旧"
  (let*
      ((dir (make-temp-file "keyfreq-days-" t))
       (file (expand-file-name "keyfreq-log" dir))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (keyfreq-file file) (keyfreq-file-lock (concat file ".lock")))
    (make-directory keyfreq-daily-directory t)
    (dolist (spec '(("2022" . 5) ("2023" . 4)))
      (let ((tbl (make-hash-table :test 'equal)))
        (puthash '(org-mode . next-line) (cdr spec) tbl)
        (keyfreq--write-table tbl (keyfreq--year-file (car spec)))))
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 0) 3)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 3) 1)
    (kf-day keyfreq-daily-directory (keyfreq--daily-date 9) 2)
    (with-temp-file file (insert "(((org-mode . next-line) . 15)\n)"))
    (let*
        ((snapshots (keyfreq--report-snapshots file))
         (periods (mapcar #'car snapshots))
         (this-year (substring (keyfreq--daily-date 0) 0 4))
         (count
          (lambda (period)
            (gethash '(org-mode . next-line)
                     (keyfreq--snapshot-count (assoc period snapshots))))))
      (should
       (equal '("now" "today" "7d" "30d") (cl-subseq periods 0 4)))
      (should (equal this-year (nth 4 periods)))
      (should
       (let ((older (nthcdr 5 periods)))
         (equal older (sort (copy-sequence older) #'string>))))
      (should (= 3 (funcall count "today")))
      (should (= 4 (funcall count "7d")))
      (should (= 6 (funcall count "30d")))
      (should (= 15 (funcall count "now")))
      (should
       (= 15
          (let ((n 0))
            (dolist (p (nthcdr 4 periods))
              (setq n (+ n (funcall count p))))
            n))))
    (delete-directory dir t))
)

;; The fixtures live in a temporary directory, and the tests run after this
;; file has been loaded, so the directory is removed on exit.
(add-hook 'kill-emacs-hook
          (lambda ()
            (when (file-directory-p kf-tmp)
              (ignore-errors (delete-directory kf-tmp t)))))
