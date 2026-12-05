;;; keyfreq-adversarial-tests.el --- the ways this code loses data quietly  -*- lexical-binding: t -*-
;;
;; Each test here is a failure that used to be invisible: a save that
;; reported success after writing nothing, a report that read stale
;; counters, a float in the file that dropped a whole command, a lock
;; nobody could create but everybody called "locked".
;;
;;   emacs -Q --batch -l test/keyfreq-adversarial-tests.el \
;;         -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)

;; Bound dynamically below; declared so a compiled copy of this file
;; binds them dynamically rather than lexically.
(defvar keyfreq--excluded-filter)
(defvar keyfreq--excluded-filter-for)
(defvar keyfreq--fast-standard-table)
(defvar keyfreq--fast-key-journal)
(defvar keyfreq--rollup-dirty)
(defvar keyfreq-char-table)
(defvar keyfreq-daily-archive)
(defvar keyfreq-daily-directory)
(defvar keyfreq-excluded-commands)
(defvar keyfreq-excluded-regexp)
(defvar keyfreq-fast-counting)
(defvar keyfreq-file)
(defvar keyfreq-file-lock)
(defvar keyfreq-key-file)
(defvar keyfreq-key-table)
(defvar keyfreq-record-keys)
(defvar keyfreq-table)

(defvar kadv-el (expand-file-name "../keyfreq.el"
                                  (file-name-directory
                                   (expand-file-name (or load-file-name
                                                         buffer-file-name))))
  "The keyfreq.el under test.")

(load kadv-el nil t)

(unless (fboundp 'keyfreq--fast-flush)
  (error "keyfreq.el did not load from %s" kadv-el))

(defmacro kadv-with-env (&rest body)
  "Run BODY in a throwaway file layout and a fresh fast-path table."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "keyfreq-adv-" t))
          (keyfreq-file (expand-file-name "stats" dir))
          (keyfreq-file-lock (expand-file-name "lock" dir))
          (keyfreq-key-file (expand-file-name "stats.keys" dir))
          (keyfreq-daily-archive nil)
          (keyfreq-daily-directory nil)
          (keyfreq-record-keys t)
          (keyfreq-excluded-commands nil)
          (keyfreq-excluded-regexp nil)
          (keyfreq--excluded-filter nil)
          (keyfreq--excluded-filter-for 'keyfreq--unset)
          (keyfreq-fast-counting t)
          (keyfreq--rollup-dirty nil)
          (keyfreq-table (make-hash-table :test 'equal))
          (keyfreq-key-table (make-hash-table :test 'equal))
          (keyfreq-char-table (make-hash-table :test 'equal))
          (keyfreq--fast-standard-table nil))
     (setq keyfreq--fast-standard-table keyfreq-table)
     (keyfreq--fast-reset)
     ,@body))

(defun kadv-seed (command keys &optional prefix mode)
  "Make the next hook call record COMMAND invoked by KEYS with PREFIX."
  (setq keyfreq--last-mode (or mode 'fundamental-mode)
        keyfreq--last-keys keys
        keyfreq--last-prefix prefix
        real-last-command command))

(defun kadv-press (command &optional keys prefix)
  "Record one press of COMMAND, then flush."
  (kadv-seed command (or keys 97) prefix)
  (cl-letf (((symbol-function 'this-command-keys)
             (lambda () (vector (or keys 97)))))
    (keyfreq-pre-command-hook))
  (keyfreq--fast-flush))

(defun kadv-file-string (file)
  "Return the contents of FILE as a string."
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun kadv-table-total (table)
  "Return the sum of every counter in TABLE."
  (let ((sum 0))
    (maphash (lambda (_key count) (setq sum (+ sum count))) table)
    sum))

;;; ------------------------------------------------------------------
;;; 1. A save that wrote nothing must not say it saved
;;; ------------------------------------------------------------------

(ert-deftest kadv-save-now-does-not-claim-a-failed-save ()
  "`keyfreq-save-now' must not print \"data saved\" after a failed append.

The counters stayed in memory and the message said the disk had them,
so the only moment the user learned the truth was after the loss."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (let ((messages nil)
          (returned nil)
          (log (expand-file-name "where-the-log-belongs" dir)))
      (make-directory log t)
      (let ((keyfreq-log-file log))
        (cl-letf (((symbol-function 'message)
                   (lambda (format-string &rest args)
                     (push (apply #'format format-string args) messages))))
          (setq returned (keyfreq-save-now))))
      (should-not returned)
      (should (= 1 (hash-table-count keyfreq-table)))
      (should (cl-some (lambda (m) (string-match-p "NOT saved" m)) messages))
      (should-not (cl-some (lambda (m) (string-match-p "data saved" m))
                           messages))
      (delete-directory log t))))

(ert-deftest kadv-table-save-returns-nil-when-the-archive-fails ()
  "A failed daily archive no longer fails the save: the log already has it."
  (kadv-with-env
    (setq keyfreq-daily-archive t)
    (clrhash keyfreq-key-table)
    (kadv-press 'forward-char nil 0)
    (let ((messages nil)
          (keyfreq--archive-pending nil))
      (cl-letf (((symbol-function 'keyfreq--archive-day)
                 (lambda (_pending) (error "archive directory is gone")))
                ((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format format-string args) messages))))
        (should (keyfreq-table-save keyfreq-table t)))
      (should (zerop (hash-table-count keyfreq-table)))
      (should (= 1 (gethash (cons 'fundamental-mode 'forward-char)
                            keyfreq--archive-pending 0)))
      (should (cl-some (lambda (m) (string-match-p "archive" m)) messages))
      ;; The counter is on disk even though the view is not.
      (let ((table (make-hash-table :test 'equal)))
        (keyfreq-table-load table)
        (should (= 1 (gethash (cons 'fundamental-mode 'forward-char)
                              table 0)))))))

;;; ------------------------------------------------------------------
;;; 2. A report must not read a counter that is still in the dense row
;;; ------------------------------------------------------------------

(ert-deftest kadv-char-report-sees-unflushed-characters ()
  "`keyfreq-char-list' used to sum the public table without flushing.

The dense rows hold everything typed since the last save, so the
character report read by a caller lagged behind by a whole interval."
  (kadv-with-env
    ;; Two keys: the first run is flushed into the dense row by the
    ;; second press, and nothing materialises it afterwards.
    (kadv-seed 'self-insert-command 97)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
      (keyfreq-pre-command-hook))
    (kadv-seed 'self-insert-command 98)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [98])))
      (keyfreq-pre-command-hook))
    (should (= 0 (hash-table-count keyfreq-char-table)))  ; precondition: the character is still only in the dense row
    (should (= 2 (car (keyfreq-char-list 'no-sort))))  ; the report must flush before summing
    (should (= 1 (length (cdr (keyfreq-char-list 'no-sort)))))))

;;; ------------------------------------------------------------------
;;; 3. An error in the middle of a flush must not double count
;;; ------------------------------------------------------------------

(ert-deftest kadv-flush-failure-does-not-double-count ()
  "An undescribable key is skipped instead of wedging every later flush.

`key-description' used to signal in the middle of a flush.  The journal
survived, so the next flush re-added the entries already written -- and
the user only saw \"KEY must be an integer, cons, symbol, or string\"."
  (kadv-with-env
    (kadv-seed 'forward-char 102)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [102])))
      (keyfreq-pre-command-hook))
    (kadv-seed 'forward-char 103)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [103])))
      (keyfreq-pre-command-hook))
    (should (= 0 (hash-table-count keyfreq-key-table)))
    (cl-letf (((symbol-function 'key-description)
               (lambda (&rest _) (error "Invalid key sequence")))
              ((symbol-function 'message)
               (lambda (&rest _) nil)))
      (keyfreq--fast-flush))
    ;; The bad journal is consumed, not retried forever, and no key is
    ;; invented for a sequence that cannot be described.
    (should (null keyfreq--fast-key-journal))
    (should (= 0 (hash-table-count keyfreq-key-table)))))

(ert-deftest kadv-float-key-event-is-skipped ()
  "A toolkit float event must not break saving or reporting."
  (kadv-with-env
    (kadv-seed 'ns-open-file 1.5)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [1.5])))
      (keyfreq-pre-command-hook))
    (should (null (keyfreq--describe-keys 1.5)))
    (should (null (keyfreq--describe-keys [1.5])))
    (keyfreq--fast-flush)
    (should (null keyfreq--fast-key-journal))
    (should (= 0 (hash-table-count keyfreq-key-table)))))


;;; ------------------------------------------------------------------
;;; 4. A float count in the file must not delete the command
;;; ------------------------------------------------------------------

(ert-deftest kadv-float-count-is-kept-not-dropped ()
  "The loader kept only `integerp' counts, so `3.0' vanished without a word."
  (kadv-with-env
    (with-temp-file keyfreq-file
      (insert "(((fundamental-mode . forward-char) . 3.0))\n"))
    (let ((messages nil))
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format format-string args) messages))))
        (keyfreq-table-load keyfreq-table))
      (should (= 3 (gethash '(fundamental-mode . forward-char)
                            keyfreq-table 0)))
      (should (cl-some (lambda (m) (string-match-p "not integers" m))
                       messages)))))

;;; ------------------------------------------------------------------
;;; 5. A lock that cannot be created is not "locked by another Emacs"
;;; ------------------------------------------------------------------

(ert-deftest kadv-unwritable-lock-is-reported-as-unwritable ()
  "A lock that cannot be created says why, and never \"held by another Emacs\"."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (should (keyfreq-table-save keyfreq-table t))
    (let ((keyfreq-file-lock (expand-file-name "missing/lock" dir))
          (messages nil))
      (setq keyfreq--lock-failure nil
            keyfreq--lock-warned nil)
      (should (eq 'failed (keyfreq-file-claim-lock)))
      (should (string-match-p "No such file\\|does not exist\\|Permission"
                              (or keyfreq--lock-failure "")))
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format format-string args) messages))))
        (should-not (keyfreq--log-compact)))
      (should (cl-some (lambda (m) (string-match-p "Cannot create" m))
                       messages))
      (should-not (cl-some (lambda (m) (string-match-p "held by another" m))
                           messages))
      (should-not (file-exists-p keyfreq-file-lock)))))

;;; ------------------------------------------------------------------
;;; 6. A lock whose PID was reused by another program must be reclaimed
;;; ------------------------------------------------------------------

(ert-deftest kadv-stale-lock-with-reused-pid-is-reclaimed ()
  "Death alone was not enough: a reused PID kept the lock forever.

The start time written next to the PID tells the two processes apart."
  (kadv-with-env
    (let* ((pid (emacs-pid))
           (start (or (keyfreq--process-start pid) 0)))
      (with-temp-file keyfreq-file-lock
        (insert (format "%d %s\n" pid (+ start 3600))))
      (should (keyfreq-file-is-unlocked))
      (should-not (file-exists-p keyfreq-file-lock))
      ;; The same PID with its real start time is a live lock.
      (with-temp-file keyfreq-file-lock
        (insert (format "%d %s\n" pid start)))
      (should-not (keyfreq-file-is-unlocked))
      (should (file-exists-p keyfreq-file-lock)))))

(ert-deftest kadv-a-live-lock-makes-a-voluntary-save-a-no-op ()
  "A live lock no longer stops the append; only compaction waits."
  (kadv-with-env
    (let* ((pid (emacs-pid))
           (start (or (keyfreq--process-start pid) 0)))
      (with-temp-file keyfreq-file-lock
        (insert (format "%d %s\n" pid start)))
      (kadv-press 'forward-char nil 0)
      (should (keyfreq-table-save keyfreq-table nil))
      (should (zerop (hash-table-count keyfreq-table)))
      (let ((table (make-hash-table :test 'equal)))
        (keyfreq-table-load table)
        (should (= 1 (gethash (cons 'fundamental-mode 'forward-char)
                              table 0))))
      (should-not (keyfreq--log-compact)))))

;;; ------------------------------------------------------------------
;;; 7. An exclusion regexp that matches everything
;;; ------------------------------------------------------------------

(ert-deftest kadv-empty-exclusion-regexp-is-refused ()
  "`(\"\")' matches every command name, so nothing is recorded again.

The option now refuses it through the setter, and a value assigned
directly is ignored with one message instead of stopping the count."
  (should-error (keyfreq--set-excluded-regexp 'keyfreq-excluded-regexp '(""))
                :type 'user-error)
  (kadv-with-env
    (let ((keyfreq-excluded-regexp '(""))
          (keyfreq--excluded-filter-for 'keyfreq--unset)
          (messages nil))
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format format-string args) messages))))
        (should-not (keyfreq-match-p 'forward-char))
        (should-not (keyfreq-match-p 'self-insert-command)))
      (should (cl-some (lambda (m) (string-match-p "matches every command" m))
                       messages)))))

;;; ------------------------------------------------------------------
;;; 8. Extreme inputs: a huge prefix, and a count past fixnum range
;;; ------------------------------------------------------------------

(ert-deftest kadv-huge-prefix-counts-exactly-its-characters ()
  "`C-u 1000000 a' is one call that inserted a million characters."
  (kadv-with-env
    (kadv-seed 'self-insert-command 97 1000000)
    (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
      (keyfreq-pre-command-hook))
    (keyfreq--fast-flush)
    (should (= 1 (gethash '(fundamental-mode . self-insert-command)
                          keyfreq-table 0)))
    (should (= 1000000 (gethash '(fundamental-mode . self-insert-command)
                                keyfreq-char-table 0)))))

(ert-deftest kadv-count-past-fixnum-range-survives-save-and-load ()
  "A counter that no longer fits a fixnum must round-trip exactly.

`string-to-number' on a 30-digit counter used to produce a float, and
the next load dropped the whole entry as \"not a count\"."
  (kadv-with-env
    (let ((big (+ most-positive-fixnum 1)))
      (puthash '(fundamental-mode . forward-char) big keyfreq-table)
      (should (keyfreq-table-save keyfreq-table t))
      (clrhash keyfreq-table)
      (keyfreq-table-load keyfreq-table)
      (should (= big (gethash '(fundamental-mode . forward-char)
                              keyfreq-table 0))))))

;;; ------------------------------------------------------------------
;;; 9. A failed write must not be mistaken for a written file
;;; ------------------------------------------------------------------

(ert-deftest kadv-failed-write-leaves-the-old-file-intact ()
  "Writing through a full disk must leave the previous file alone.

The save goes through a temporary file and a rename, so a failure can
only lose the new counts, never truncate the old ones."
  (kadv-with-env
    (with-temp-file keyfreq-file
      (insert "(((fundamental-mode . forward-char) . 7))\n"))
    (let ((before (kadv-file-string keyfreq-file)))
      (kadv-press 'forward-char nil 0)
      (cl-letf (((symbol-function 'write-region)
                 (lambda (&rest _) (error "ENOSPC: no space left")))
                ((symbol-function 'message) (lambda (&rest _) nil)))
        (should-not (keyfreq-table-save keyfreq-table t)))
      (should (equal before (kadv-file-string keyfreq-file)))
      (should (= 1 (hash-table-count keyfreq-table))))))  ; the delta must stay in memory for the next save

;;; ------------------------------------------------------------------
;;; 10. Two Emacsen: the second one waits, and neither loses a press
;;; ------------------------------------------------------------------

(ert-deftest kadv-second-emacs-keeps-its-counts-while-the-lock-is-held ()
  "Two Emacsen append to one log; neither loses a press."
  (kadv-with-env
    (let* ((pid (emacs-pid))
           (start (or (keyfreq--process-start pid) 0)))
      (kadv-press 'forward-char nil 0)
      (should (keyfreq-table-save keyfreq-table t))
      (should (= 1 (length (car (keyfreq--log-read (keyfreq--log-path))))))
      (with-temp-file keyfreq-file-lock
        (insert (format "%d %s\n" pid start)))
      (keyfreq--fast-reset)
      (kadv-press 'forward-char nil 0)
      (should (keyfreq-table-save keyfreq-table nil))
      (should (zerop (hash-table-count keyfreq-table)))
      (should (= 2 (length (car (keyfreq--log-read (keyfreq--log-path))))))
      (let ((table (make-hash-table :test 'equal)))
        (keyfreq-table-load table)
        (should (= 2 (gethash (cons 'fundamental-mode 'forward-char)
                              table 0)))))))

;;; ------------------------------------------------------------------
;;; 11. The state screen, and the export that must not corrupt names
;;; ------------------------------------------------------------------

(ert-deftest kadv-diagnose-names-a-save-that-did-not-write ()
  "At 3 am the first question is whether the last save reached the disk."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (should (keyfreq-table-save keyfreq-table t))
    (should (string-match-p "wrote every counter" (keyfreq-diagnose)))
    (kadv-press 'forward-char nil 0)
    (let ((log (expand-file-name "where-the-log-belongs" dir)))
      (make-directory log t)
      (let ((keyfreq-log-file log)
            (messages nil))
        (cl-letf (((symbol-function 'message)
                   (lambda (format-string &rest args)
                     (push (apply #'format format-string args) messages))))
          (should-not (keyfreq-table-save keyfreq-table t))))
      (let ((text (keyfreq-diagnose)))
        (should (string-match-p "FAILED" text))
        (should (string-match-p "log " text)))
      (delete-directory log t))))

(ert-deftest kadv-json-keeps-a-command-with-a-quote-in-its-name ()
  "A command name holding a quote must survive the export verbatim."
  (kadv-with-env
    (puthash (cons 'fundamental-mode (intern "a\"b")) 2 keyfreq-table)
    (puthash '(fundamental-mode . forward-char) 3 keyfreq-table)
    (let* ((parsed (json-parse-string (keyfreq-json-encode keyfreq-table)
                                      :object-type 'hash-table)))
      (should (equal 2 (gethash "format" parsed)))
      (should (member "a\"b" (append (gethash "commands" parsed) nil))))))

(ert-deftest kadv-reset-removes-a-compaction-leftover ()
  "Reset must not let an unabsorbed aside resurrect the old counts."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (should (keyfreq-table-save keyfreq-table t))
    (let ((aside (concat (keyfreq--log-path) ".compacting-20261206000000")))
      (rename-file (keyfreq--log-path) aside)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_prompt) t)))
        (keyfreq-reset))
      (should-not (file-exists-p aside))
      (let ((table (make-hash-table :test 'equal)))
        (keyfreq-table-load table)
        (should (zerop (kadv-table-total table)))))))

(ert-deftest kadv-sort-file-materialises-a-log-only-save ()
  "Sorting must not claim the table is missing before the first compaction."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (should (keyfreq-table-save keyfreq-table t))
    (should-not (file-exists-p keyfreq-file))
    (should (file-exists-p (keyfreq--log-path)))
    (keyfreq-sort-file)
    (should (file-exists-p keyfreq-file))
    (should (= 1 (hash-table-count (keyfreq--read-file-entries keyfreq-file))))))

(ert-deftest kadv-diagnose-does-not-call-a-log-only-table-missing ()
  "The snapshot is absent until compaction; say so instead of MISSING."
  (kadv-with-env
    (kadv-press 'forward-char nil 0)
    (should (keyfreq-table-save keyfreq-table t))
    (should-not (file-exists-p keyfreq-file))
    (let ((text (keyfreq-diagnose)))
      (should (string-match-p "not compacted yet" text))
      (should-not (string-match-p "MISSING" text)))))
