;;; keyfreq-ert-tests.el --- ERT regressions for the 2026-12 fixes  -*- lexical-binding: t -*-
;;
;; Regressions for the problems found while reviewing keyfreq.el.  Each
;; test names the behaviour it pins down, so a failure says what broke
;; rather than only which line changed.
;;
;;   emacs -Q --batch -l test/keyfreq-ert-tests.el -f ert-run-tests-batch-and-exit
;;
;; It works in its own temporary directory and never touches your real
;; `keyfreq-file'.

(require 'ert)
;; The keyfreq options and internals these tests rebind are special
;; variables.  Declaring them here lets the byte compiler bind them
;; dynamically in a compiled copy of this file; keyfreq.el is only
;; loaded when the tests run, which is too late for the compiler.
(defvar keyfreq--excluded-filter)
(defvar keyfreq--excluded-filter-for)
(defvar keyfreq--last-keys)
(defvar keyfreq--last-mode)
(defvar keyfreq--prompt-advised)
(defvar keyfreq--rollup-dirty)
(defvar keyfreq--unset)
(defvar keyfreq-autosave-mode)
(defvar keyfreq-autosave-timeout)
(defvar keyfreq-daily-archive)
(defvar keyfreq-daily-directory)
(defvar keyfreq-daily-retention)
(defvar keyfreq-ert-tests)
(defvar keyfreq-excluded-commands)
(defvar keyfreq-excluded-regexp)
(defvar keyfreq-file)
(defvar keyfreq-file-lock)
(defvar keyfreq-key-file)
(defvar keyfreq-key-table)
(defvar keyfreq-mode)
(defvar keyfreq-monthly-retention)
(defvar keyfreq-record-keys)
(defvar keyfreq-record-prompts)
(defvar keyfreq-table)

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
(require 'cl-lib)
(require 'json)

(defvar kert-el (expand-file-name "../keyfreq.el"
                                  (file-name-directory
                                   (expand-file-name (or load-file-name
                                                         buffer-file-name))))
  "The keyfreq.el under test.")

(defvar kert-tmp (make-temp-file "keyfreq-ert-" t)
  "Scratch directory for the tests.")

(load kert-el nil t)

(unless (fboundp 'keyfreq--merge-in-place)
  (error "keyfreq.el did not load from %s" kert-el))

(defun kert-table (entries)
  "Build a keyfreq table from ENTRIES, a list of (MODE COMMAND COUNT)."
  (let ((h (make-hash-table :test 'equal)))
    (dolist (e entries h)
      (puthash (cons (nth 0 e) (nth 1 e)) (nth 2 e) h))))

(defun kert-totals (file)
  "Return a table of the (MODE . COMMAND) totals in FILE."
  (let ((h (make-hash-table :test 'equal))
        (entries (keyfreq--read-file-entries file)))
    (when entries
      (maphash (lambda (key count)
                 (puthash key (+ (gethash key h 0) count) h))
               entries))
    h))

(defun kert-count (file key)
  "Return the count of KEY in FILE."
  (gethash key (kert-totals file) 0))

(defun kert-fresh-dir (name)
  "Return a fresh empty directory called NAME under `kert-tmp'."
  (let ((dir (expand-file-name name kert-tmp)))
    (when (file-directory-p dir) (delete-directory dir t))
    (make-directory dir t)
    dir))

(defun kert-write (file content)
  "Write CONTENT to FILE."
  (make-directory (file-name-directory (expand-file-name file)) t)
  (with-temp-file file (insert content))
  file)


;;; ------------------------------------------------------------------
;;; JSON export
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-json-keeps-entries-whose-count-collides ()
  "Two commands with the same count must both survive the JSON export.

Format 1 flattened indices and counts into one list and tested both with
`member', so a count that happened to equal an index, or another count,
silently dropped an entry."
  (let* ((table (kert-table '((org-mode alpha 1)
                              (org-mode beta 1)
                              (fundamental-mode gamma 1))))
         (json (json-read-from-string (keyfreq-json-encode table)))
         (commands (cdr (assoc 'commands json)))
         (frequencies (cdr (assoc 'frequencies json)))
         (pairs (apply #'append
                       (mapcar (lambda (mode) (append (aref mode 1) nil))
                               frequencies))))
    (should (= 2 (cdr (assoc 'format json))))
    (should (= 3 (length commands)))
    (should (= 2 (length frequencies)))
    (should (= 3 (length pairs)))
    (should (cl-every (lambda (p) (and (= 2 (length p))
                                       (integerp (aref p 0))
                                       (integerp (aref p 1))))
                      pairs))
    ;; every index points at a real command
    (should (cl-every (lambda (p) (< (aref p 0) (length commands))) pairs))))

(ert-deftest keyfreq-ert-json-is-deterministic ()
  "The same table must always produce the same bytes."
  (let* ((table (kert-table '((org-mode zeta 3)
                              (org-mode alpha 1)
                              (fundamental-mode mid 2))))
         (once (keyfreq-json-encode table))
         (twice (keyfreq-json-encode (kert-table '((fundamental-mode mid 2)
                                                   (org-mode alpha 1)
                                                   (org-mode zeta 3))))))
    (should (equal once twice))))


;;; ------------------------------------------------------------------
;;; Excluded regexps
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-invalid-excluded-regexp-does-not-break-every-keypress ()
  "A regexp that does not compile degrades to \"exclude nothing\".

Before, `keyfreq-match-p' called `string-match-p' on every command, so a
typo in `keyfreq-excluded-regexp' made `keyfreq-pre-command-hook' signal
on every single key press."
  (let ((keyfreq-excluded-regexp '("["))
        (keyfreq-excluded-commands nil)
        (keyfreq-table (make-hash-table :test 'equal))
        (keyfreq--excluded-filter nil)
        (keyfreq--excluded-filter-for 'keyfreq--unset)
        (keyfreq-record-keys nil)
        (keyfreq--last-keys nil)
        (keyfreq--last-mode nil)
        (real-last-command 'forward-char))
    (with-temp-buffer
      (setq major-mode 'fundamental-mode)
      (should (null (keyfreq--excluded-filter)))
      (keyfreq-pre-command-hook)                ; must not signal
      (should (= 1 (gethash '(fundamental-mode . forward-char) keyfreq-table 0))))))

(ert-deftest keyfreq-ert-a-valid-excluded-regexp-still-excludes ()
  "The cached filter must keep excluding what it is told to exclude."
  (let ((keyfreq-excluded-regexp '("^self-insert" "^-"))
        (keyfreq-excluded-commands nil)
        (keyfreq-table (make-hash-table :test 'equal))
        (keyfreq--excluded-filter nil)
        (keyfreq--excluded-filter-for 'keyfreq--unset)
        (keyfreq-record-keys nil)
        (keyfreq--last-keys nil)
        (keyfreq--last-mode nil)
        (real-last-command 'self-insert-command))
    (with-temp-buffer
      (setq major-mode 'fundamental-mode)
      (keyfreq-pre-command-hook)
      (should (zerop (hash-table-count keyfreq-table)))
      (setq real-last-command 'forward-char)
      (keyfreq-pre-command-hook)
      (should (= 1 (gethash '(fundamental-mode . forward-char) keyfreq-table 0))))))

(ert-deftest keyfreq-ert-setter-rejects-an-invalid-regexp ()
  "Setting the option through Customize must refuse a broken regexp."
  (let ((keyfreq-excluded-regexp nil))
    (should-error (keyfreq--set-excluded-regexp 'keyfreq-excluded-regexp '("["))
                  :type 'user-error)
    (should (null keyfreq-excluded-regexp))
    (keyfreq--set-excluded-regexp 'keyfreq-excluded-regexp '("^self-insert"))
    (should (equal '("^self-insert") keyfreq-excluded-regexp))))


;;; ------------------------------------------------------------------
;;; Recorded keys
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-key-archive-is-not-counted-twice ()
  "A crash after the snapshot but before the aside is deleted must not
double the counters on the next load.

Compaction names the aside in the snapshot header before deleting it.
A reader that ignored the header would replay records the snapshot
already holds, and every press in the window would count twice."
  (let* ((dir (kert-fresh-dir "keys-rollup"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-key-file (expand-file-name "freq.log.keys" dir))
         (keyfreq-file-lock (concat keyfreq-file ".lock"))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-daily-archive nil)
         (keyfreq-record-keys t)
         (keyfreq-excluded-commands nil)
         (keyfreq-excluded-regexp nil)
         (keyfreq--excluded-filter nil)
         (keyfreq--excluded-filter-for 'keyfreq--unset)
         (keyfreq-key-table (make-hash-table :test 'equal))
         (entry (list 'org-mode 'next-line "C-n")))
    (puthash entry 1 keyfreq-key-table)
    (should (keyfreq-table-save (kert-table '((org-mode forward-char 1))) t))
    ;; The snapshot lands, then the process dies before the aside is removed.
    (let ((real-delete (symbol-function 'delete-file)))
      (cl-letf (((symbol-function 'delete-file)
                 (lambda (file &rest args)
                   (unless (string-match-p "compacting-" file)
                     (apply real-delete file args)))))
        (keyfreq--log-compact)))
    (should (directory-files dir nil "compacting-"))
    (let ((table (make-hash-table :test 'equal)))
      (keyfreq-table-load table)
      (should (= 1 (gethash '(org-mode . forward-char) table 0))))
    (should (= 1 (kert-count keyfreq-key-file entry)))))

(ert-deftest keyfreq-ert-fully-excluded-session-still-writes-the-keys ()
  "An empty counter table must not strand the recorded keys in memory.

`keyfreq-table-save' used to return early when nothing in the counter
table was writable, which left `keyfreq-key-table' growing for the whole
session.  The log now carries the key rows even when every counter is
excluded, and a reload folds them back into the `.keys' file."
  (let* ((dir (kert-fresh-dir "all-excluded"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-key-file (expand-file-name "freq.log.keys" dir))
         (keyfreq-file-lock (concat keyfreq-file ".lock"))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-daily-archive nil)
         (keyfreq-daily-retention nil)
         (keyfreq-monthly-retention nil)
         (keyfreq-record-keys t)
         (keyfreq-excluded-commands '(self-insert-command))
         (keyfreq-excluded-regexp nil)
         (keyfreq--excluded-filter nil)
         (keyfreq--excluded-filter-for 'keyfreq--unset)
         (keyfreq--key-rollup-pending nil)
         (keyfreq-table (make-hash-table :test 'equal))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (entry (list 'fundamental-mode 'next-line "C-n")))
    (puthash '(fundamental-mode . self-insert-command) 5 keyfreq-table)
    (puthash entry 2 keyfreq-key-table)
    (should (keyfreq-table-save keyfreq-table t))
    (should (zerop (hash-table-count keyfreq-table)))
    ;; The keys are pending until a fold puts them in the sidecar, but
    ;; every one of them is already in the log.
    (should (= 2 (gethash entry keyfreq--key-logged 0)))
    (should (cl-some (lambda (record) (gethash "k" record))
                     (car (keyfreq--log-read (keyfreq--log-path)))))
    (let ((table (make-hash-table :test 'equal)))
      (keyfreq-table-load table)
      (should (= 2 (gethash entry keyfreq-key-table 0)))
      (should (= 0 (gethash '(fundamental-mode . self-insert-command) table 0))))))

;;; ------------------------------------------------------------------
;;; Compaction
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-compaction-never-deletes-an-unreadable-archive ()
  "A day archive that cannot be read must survive compaction.

The lenient reader used to return an empty table for a truncated file, so
compaction folded nothing into the month archive and then deleted the day
file: the counts were gone and nothing said so."
  (let* ((dir (kert-fresh-dir "compact-broken"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-daily-archive t)
         (broken (expand-file-name "2020-01-01.log"
                                   (keyfreq--daily-dir)))
         (staged (expand-file-name "2020-01-01.log"
                                   (keyfreq--compact-dir nil))))
    (kert-write broken "(\n((org-mode . forward-char) . 7)\n") ; no closing paren
    (should-error (keyfreq--compact-locked 30 nil))
    ;; the file is still on disk, staged rather than deleted
    (should (or (file-exists-p broken) (file-exists-p staged)))
    ;; and a copy was kept aside for the case where staging is emptied by hand
    (should (directory-files (file-name-directory staged) t "\\.corrupt-"))
    ;; nothing was folded into a month archive
    (should-not (file-exists-p (keyfreq--month-file "2020-01")))))

(ert-deftest keyfreq-ert-compaction-still-folds-readable-archives ()
  "The strict reader must not change what a healthy compaction produces."
  (let* ((dir (kert-fresh-dir "compact-ok"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-daily-archive t))
    (kert-write (expand-file-name "2020-01-01.log" (keyfreq--daily-dir))
                "(\n((org-mode . forward-char) . 3)\n)")
    (kert-write (expand-file-name "2020-01-02.log" (keyfreq--daily-dir))
                "(\n((org-mode . forward-char) . 4)\n)")
    (keyfreq--compact-locked 30 nil)
    (should (= 7 (kert-count (keyfreq--month-file "2020-01")
                             '(org-mode . forward-char))))
    (should-not (file-exists-p
                 (expand-file-name "2020-01-01.log" (keyfreq--daily-dir))))))


;;; ------------------------------------------------------------------
;;; Mode attribution
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-command-is-counted-against-the-mode-it-ran-in ()
  "`find-file' must not be counted against the buffer it opens.

The hook runs before the command, so reading `major-mode' at that point
attributes a buffer-switching command to the buffer it is about to leave."
  (let ((keyfreq-table (make-hash-table :test 'equal))
        (keyfreq-excluded-commands nil)
        (keyfreq-excluded-regexp nil)
        (keyfreq--excluded-filter nil)
        (keyfreq--excluded-filter-for 'keyfreq--unset)
        (keyfreq-record-keys nil)
        (keyfreq--last-keys nil)
        (keyfreq--last-mode nil)
        (real-last-command 'find-file))
    (with-temp-buffer
      (setq major-mode 'org-mode)
      (keyfreq-pre-command-hook)                 ; find-file, as it ran in org
      (should (= 1 (gethash '(org-mode . find-file) keyfreq-table 0)))
      ;; find-file switched the buffer; the same command is recorded again
      (setq major-mode 'fundamental-mode)
      (keyfreq-pre-command-hook)
      (should (= 2 (gethash '(org-mode . find-file) keyfreq-table 0)))
      (should (zerop (gethash '(fundamental-mode . find-file) keyfreq-table 0)))
      ;; and a command that really ran in the new buffer follows the buffer
      (setq real-last-command 'forward-char)
      (keyfreq-pre-command-hook)
      (should (= 1 (gethash '(fundamental-mode . forward-char) keyfreq-table 0))))))


;;; ------------------------------------------------------------------
;;; Reporting
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-format-list-survives-a-zero-total ()
  "A period with no counts must not divide by zero."
  (should (stringp (keyfreq-format-list (cons 0 (list (cons 'forward-char 0))) t))))

(ert-deftest keyfreq-ert-format-list-accepts-a-non-symbol-key ()
  "A key that is not a symbol must be printed, not rejected."
  (let ((out (keyfreq-format-list (cons 2 (list (cons "C-c C-c" 2))) t)))
    (should (stringp out))
    (should (string-match-p "C-c C-c" out))))

(ert-deftest keyfreq-ert-range-tables-sum-the-archives ()
  "The period views must still add the day archives up correctly."
  (let* ((dir (kert-fresh-dir "ranges"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-daily-archive t))
    (kert-write (keyfreq--daily-file 0)
                "(\n((org-mode . forward-char) . 2)\n)")
    (kert-write (keyfreq--daily-file 3)
                "(\n((org-mode . forward-char) . 5)\n)")
    (should (= 2 (gethash '(org-mode . forward-char)
                          (keyfreq--range-table 1) 0)))
    (should (= 7 (gethash '(org-mode . forward-char)
                          (keyfreq--range-table 7) 0)))
    (should (= 7 (gethash '(org-mode . forward-char)
                          (keyfreq--range-table 30) 0)))))


;;; ------------------------------------------------------------------
;;; State machines (the TLA+ regressions)
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-ert-prompt-key-is-counted-exactly-once ()
  "One prompt read must add one count, whichever reader Emacs uses.

In older Emacsen `read-key' is Lisp that reads through `read-event';
advising both would count the event for each layer."
  (let ((keyfreq-table (make-hash-table :test 'equal))
        (keyfreq-key-table (make-hash-table :test 'equal))
        (keyfreq--prompt-advised nil)
        (keyfreq-record-keys t)
        (keyfreq-record-prompts t))
    (with-temp-buffer
      (setq major-mode 'org-mode)
      (keyfreq--enable-prompt-advice)
      (let ((unread-command-events (list ?a)))
        (read-key))
      (should (= 1 (gethash '(org-mode . keyfreq-prompt) keyfreq-table 0)))
      (keyfreq--disable-prompt-advice))))

(ert-deftest keyfreq-ert-old-read-key-is-not-advised-twice ()
  "When `read-key' is Lisp, it is not advised on top of `read-event'."
  (cl-letf (((symbol-function 'read-key)
             (lambda (&optional _prompt) (read-event))))
    (should (equal '(read-event read-char)
                   (keyfreq--prompt-functions))))

  (unless (subrp (symbol-function 'read-key))
    (should (equal '(read-event read-char)
                   (keyfreq--prompt-functions))))

  (cl-letf (((symbol-function 'read-key)
             (lambda (&optional _prompt) (read-event))))
    (let ((keyfreq-table (make-hash-table :test 'equal))
          (keyfreq-key-table (make-hash-table :test 'equal))
          (keyfreq--prompt-advised nil)
          (keyfreq-record-keys t)
          (keyfreq-record-prompts t))
      (with-temp-buffer
        (setq major-mode 'org-mode)
        (keyfreq--enable-prompt-advice)
        (let ((unread-command-events (list ?a)))
          (funcall (symbol-function 'read-key)))
        (should (= 1 (gethash '(org-mode . keyfreq-prompt) keyfreq-table 0)))
        (keyfreq--disable-prompt-advice)))))

(ert-deftest keyfreq-ert-autosave-off-keeps-keyfreq-exit-flush ()
  "Turning autosave off must not remove the hook `keyfreq-mode' installed."
  (let ((keyfreq-file (expand-file-name "exit-hook.log" (kert-fresh-dir "exit")))
        (keyfreq-file-lock nil)
        (keyfreq-mode nil)
        (keyfreq-autosave-mode nil)
        (keyfreq-table (make-hash-table :test 'equal))
        (keyfreq-key-table (make-hash-table :test 'equal))
        (keyfreq-daily-archive nil)
        (keyfreq-autosave-timeout 100000))
    (unwind-protect
        (progn
          (keyfreq-mode 1)
          (should (memq 'keyfreq-mustsave--do kill-emacs-hook))
          (keyfreq-autosave-mode 1)
          (keyfreq-autosave-mode -1)
          (should (memq 'keyfreq-mustsave--do kill-emacs-hook))
          (keyfreq-mode -1)
          (should-not (memq 'keyfreq-mustsave--do kill-emacs-hook)))
      (setq keyfreq-mode nil keyfreq-autosave-mode nil)
      (remove-hook 'pre-command-hook #'keyfreq-pre-command-hook)
      (remove-hook 'kill-emacs-hook #'keyfreq-mustsave--do)
      (keyfreq--disable-prompt-advice))))

(ert-deftest keyfreq-ert-dirty-rollup-is-repaired-without-new-presses ()
  "A failed archive write must be retried by the next save, even an idle one."
  (let* ((dir (kert-fresh-dir "dirty-rollup"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-file-lock (concat keyfreq-file ".lock"))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-key-file nil)
         (keyfreq-daily-archive t)
         (keyfreq-table (make-hash-table :test 'equal))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (keyfreq--archive-pending nil))
    (puthash '(org-mode . forward-char) 1 keyfreq-table)
    ;; the log lands, the daily view does not
    (cl-letf (((symbol-function 'keyfreq--archive-day)
               (lambda (_pending) (error "simulated archive failure"))))
      (should (keyfreq-table-save keyfreq-table t)))
    (should (zerop (hash-table-count keyfreq-table)))
    (should (= 1 (gethash '(org-mode . forward-char) keyfreq--archive-pending 0)))
    (should-not (file-exists-p (keyfreq--daily-file 0)))
    ;; nothing new was counted; the idle autosave must still write the view
    (keyfreq-table-save keyfreq-table t)
    (should (zerop (hash-table-count keyfreq--archive-pending)))
    (should (= 1 (kert-count (keyfreq--daily-file 0)
                             '(org-mode . forward-char))))))

(ert-deftest keyfreq-ert-damaged-daily-archive-does-not-block-saving ()
  "A truncated day archive is salvaged and rewritten instead of blocking."
  (let* ((dir (kert-fresh-dir "damaged-day"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-file-lock (concat keyfreq-file ".lock"))
         (keyfreq-daily-directory (expand-file-name "days" dir))
         (keyfreq-key-file nil)
         (keyfreq-daily-archive t)
         (keyfreq-table (make-hash-table :test 'equal))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (keyfreq-record-keys nil))
    (kert-write (keyfreq--daily-file 0)
                "(\n((org-mode . forward-char) . 2)\n")
    (puthash '(org-mode . forward-char) 1 keyfreq-table)
    (keyfreq-table-save keyfreq-table t)
    ;; the readable prefix survives, the new delta is added, and nothing
    ;; is left waiting in memory
    (should (= 3 (kert-count (keyfreq--daily-file 0)
                             '(org-mode . forward-char))))
    (should (zerop (hash-table-count keyfreq-table)))
    (should (directory-files (keyfreq--daily-dir) nil
                             "2026.*\\.log\\.corrupt-"))))

(ert-deftest keyfreq-ert-symlinked-keyfreq-file-stays-a-symlink ()
  "Saving through a symlink must replace the target, not the link."
  (let* ((dir (kert-fresh-dir "symlink"))
         (real (expand-file-name "real.log" dir))
         (link (expand-file-name "freq.log" dir))
         (keyfreq-file link)
         (keyfreq-file-lock (concat link ".lock"))
         (keyfreq-key-file nil)
         (keyfreq-daily-archive nil)
         (keyfreq-key-table (make-hash-table :test 'equal))
         (keyfreq-record-keys nil)
         (keyfreq-table (kert-table '((org-mode forward-char 1)))))
    (kert-write real "()")
    (make-symbolic-link real link)
    ;; A save only appends to the log and leaves the snapshot alone.
    (should (keyfreq-table-save keyfreq-table t))
    (should (file-symlink-p link))
    (should (equal "()" (with-temp-buffer
                          (insert-file-contents real)
                          (buffer-string))))
    ;; Compaction rewrites the snapshot through the link, not over it.
    (should (keyfreq--log-compact))
    (should (file-symlink-p link))
    (should (= 1 (kert-count real '(org-mode . forward-char))))))

(ert-deftest keyfreq-ert-keys-recorded-before-the-option-was-off-are-saved ()
  "Turning `keyfreq-record-keys' off must not strand recorded keys."
  (let* ((dir (kert-fresh-dir "keys-off"))
         (keyfreq-file (expand-file-name "freq.log" dir))
         (keyfreq-file-lock (concat keyfreq-file ".lock"))
         (keyfreq-key-file (expand-file-name "freq.log.keys" dir))
         (keyfreq-daily-archive nil)
         (keyfreq-record-keys nil)
         (keyfreq-table (make-hash-table :test 'equal))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (entry (list 'org-mode 'org-return "RET")))
    (puthash entry 1 keyfreq-key-table)
    (should (keyfreq-table-save keyfreq-table t))
    (should (= 1 (gethash entry keyfreq--key-logged 0)))
    ;; The pending row reached the durable log, and the next reader
    ;; turns it into the `.keys' entry it was always meant to be.
    (should (cl-some (lambda (record) (gethash "k" record))
                     (car (keyfreq--log-read (keyfreq--log-path)))))
    (let ((table (make-hash-table :test 'equal)))
      (keyfreq-table-load table)
      (should (= 1 (gethash entry keyfreq-key-table 0))))
    ;; A fold is what turns the log row into a sidecar line.
    (should (keyfreq--log-compact))
    (should (file-exists-p keyfreq-key-file))
    (should (= 1 (kert-count keyfreq-key-file entry)))))

(ert-deftest keyfreq-ert-stale-last-keys-do-not-survive-record-keys-off ()
  "Keys from before the option was turned off must not be paired later."
  (let ((keyfreq-table (make-hash-table :test 'equal))
        (keyfreq-key-table (make-hash-table :test 'equal))
        (keyfreq-record-keys nil)
        (keyfreq--last-keys "C-a")
        (keyfreq--last-mode 'org-mode)
        (keyfreq-excluded-commands nil)
        (keyfreq-excluded-regexp nil)
        (keyfreq--excluded-filter nil)
        (keyfreq--excluded-filter-for 'keyfreq--unset)
        (real-last-command 'forward-char))
    (with-temp-buffer
      (setq major-mode 'org-mode)
      (keyfreq-pre-command-hook)
      (should-not keyfreq--last-keys)
      (should (zerop (hash-table-count keyfreq-key-table))))))

(ert-deftest keyfreq-ert-release-lock-leaves-a-foreign-lock-alone ()
  "Releasing a lock we do not own must not delete the owner's file."
  (let ((keyfreq-file-lock (make-temp-file "keyfreq-lock-"))
        (foreign (+ 1000 (emacs-pid))))
    (with-temp-file keyfreq-file-lock
      (insert (number-to-string foreign)))
    (keyfreq-file-release-lock)
    (should (file-exists-p keyfreq-file-lock))
    (delete-file keyfreq-file-lock)))

(provide 'keyfreq-ert-tests)
;;; keyfreq-ert-tests.el ends here
