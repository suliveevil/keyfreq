;;; keyfreq-property-tests.el --- randomised properties for fixed bugs -*- lexical-binding: t -*-
;;
;; Every property here stands for a bug that was fixed once.  The inputs
;; are generated deterministically, so a failure is reproducible from the
;; iteration number, and the property is checked over many tables instead
;; of one hand-written example.
;;
;;   emacs -Q --batch -l test/keyfreq-property-tests.el \
;;         -f ert-run-tests-batch-and-exit
;;
;; It works in its own temporary directory and never touches a real
;; `keyfreq-file'.

(require 'ert)
(require 'cl-lib)
(require 'json)

(defvar kfp-el (expand-file-name "../keyfreq.el"
                                (file-name-directory
                                 (expand-file-name (or load-file-name
                                                       buffer-file-name))))
  "The keyfreq.el under test.")

(defvar kfp-tmp (make-temp-file "keyfreq-prop-" t)
  "Scratch directory for the properties.")

(defvar keyfreq-file)
(defvar keyfreq-key-file)
(defvar keyfreq-table)
(defvar keyfreq-excluded-commands)
(defvar keyfreq-excluded-regexp)
(defvar keyfreq-record-keys)
(defvar keyfreq-daily-directory)
(defvar keyfreq-daily-archive)
(defvar keyfreq-html-history)

(load kfp-el nil t)

(unless (fboundp 'keyfreq-json-encode)
  (error "keyfreq.el did not load from %s" kfp-el))

;;; ------------------------------------------------------------------
;;; Deterministic generators
;;; ------------------------------------------------------------------

(defconst kfp-modes '(fundamental-mode emacs-lisp-mode org-mode text-mode))
(defconst kfp-commands '(self-insert-command forward-char next-line
                         save-buffer keyboard-quit))

(defun kfp-table (iteration size)
  "Return a random table for ITERATION holding about SIZE entries."
  (let ((table (make-hash-table :test 'equal)))
    (dotimes (i size table)
      (let* ((mode (nth (% (+ (* iteration 7) i 3) (length kfp-modes))
                        kfp-modes))
             (command (nth (% (+ (* iteration 11) (* i 5) 1)
                           (length kfp-commands))
                           kfp-commands))
             (count (1+ (% (+ (* iteration 13) (* i 17)) 9))))
        (puthash (cons mode command)
                 (+ (gethash (cons mode command) table 0) count)
                 table)))))

(defun kfp-total (table)
  "Return a table of the totals in TABLE, ignoring the key shape."
  (let ((total (make-hash-table :test 'equal)))
    (maphash (lambda (key count)
               (puthash key (+ (gethash key total 0) count) total))
             table)
    total))

(defun kfp-read-total (file)
  "Return a table of the totals recorded in FILE."
  (let ((total (make-hash-table :test 'equal)))
    (dolist (entry (car (keyfreq--read-counts file)))
      (puthash (car entry) (+ (gethash (car entry) total 0) (cdr entry))
               total))
    total))

(defun kfp-tables-equal (a b)
  "Return non-nil when A and B hold the same keys and counts."
  (and (= (hash-table-count a) (hash-table-count b))
       (catch 'different
         (maphash (lambda (key count)
                    (unless (= count (gethash key b 0))
                      (throw 'different nil)))
                  a)
         t)))

(defun kfp-fresh-file (name)
  "Return a fresh path under the scratch directory called NAME."
  (let ((file (expand-file-name name kfp-tmp)))
    (when (file-exists-p file) (delete-file file))
    file))

(defmacro kfp-with-options (&rest body)
  "Run BODY with exclusions off and files inside `kfp-tmp'."
  `(let ((keyfreq-excluded-commands nil)
         (keyfreq-excluded-regexp nil)
         (keyfreq-record-keys nil)
         (keyfreq-daily-archive nil)
         (keyfreq-daily-directory kfp-tmp)
         (keyfreq-log-file nil))
     ,@body))

;;; ------------------------------------------------------------------
;;; Properties
;;; ------------------------------------------------------------------

(ert-deftest keyfreq-property-merge-is-addition ()
  "Merging B into a file holding A yields A+B, never A or B alone.
Covers the lost/double-count fixes in 26f840a and the in-place merge."
  (kfp-with-options
   (dotimes (iteration 40)
     (let* ((a (kfp-table iteration 12))
            (b (kfp-table (+ iteration 100) 9))
            (file (kfp-fresh-file (format "merge-%d.log" iteration)))
            (expected (kfp-total a)))
       (maphash (lambda (key count)
                  (puthash key (+ (gethash key expected 0) count) expected))
                b)
       (keyfreq--write-table a file)
       (keyfreq--merge-archive-file b file)
       (should (kfp-tables-equal expected (kfp-read-total file)))))))

(ert-deftest keyfreq-property-save-round-trips ()
  "A save appended to the log and loaded back preserves every count.

The old writer had to rebuild the whole sexp; the log path only has to
append one JSON line, so this property now exercises the record format
and the replay, not just the writer."
  (kfp-with-options
   (dotimes (iteration 40)
     (let* ((table (kfp-table (+ iteration 200) 15))
            (expected (copy-hash-table table))
            (keyfreq-file (kfp-fresh-file (format "save-%d.log" iteration))))
       ;; The save clears the table; the log is the copy that has to survive.
       (should (keyfreq-table-save table t))
       (should (zerop (hash-table-count table)))
       (let ((loaded (make-hash-table :test 'equal)))
         (keyfreq-table-load loaded)
         (should (kfp-tables-equal expected loaded)))))))

(ert-deftest keyfreq-property-json-preserves-counts ()
  "JSON encoding is lossless for every command/mode pair.
Covers the format-1 index/count collision fixed in d6a603a."
  (kfp-with-options
   (dotimes (iteration 30)
     (let* ((table (kfp-table (+ iteration 300) 12))
            (json (keyfreq-json-encode table))
            (decoded (json-read-from-string json))
            (commands (cdr (assq 'commands decoded)))
            (rebuild (make-hash-table :test 'equal)))
       (let ((frequencies (cdr (assq 'frequencies decoded))))
         (dotimes (mi (length frequencies))
           (let* ((mode-entry (aref frequencies mi))
                  (mode (aref mode-entry 0))
                  (pairs (aref mode-entry 1)))
             (dotimes (pi (length pairs))
               (let ((pair (aref pairs pi)))
                 (puthash (cons (intern mode) (intern (aref commands (aref pair 0))))
                          (aref pair 1)
                          rebuild))))))
       (should (kfp-tables-equal table rebuild))))))

(defconst kfp-nasty-strings
  '("<script>" "a & b" "\"quoted\"" ">" "&lt;" "plain" "<&>\"" )
  "Strings that must never reach HTML unescaped.")

(ert-deftest keyfreq-property-html-escape-removes-markup ()
  "Escaped text contains no raw `<', `>' or unescaped `&'.
Covers the report rendering path, where a command name is attacker-free
but still may contain any of these characters."
  (dotimes (iteration 30)
    (let* ((source (concat (nth (% iteration (length kfp-nasty-strings))
                                kfp-nasty-strings)
                           (number-to-string iteration)))
           (escaped (keyfreq--html-escape source)))
      (should-not (string-match-p "[<>]" escaped))
      (should-not (string-match-p "&[^a-z]" escaped)))))

(ert-deftest keyfreq-property-key-description-is-eventwise ()
  "The fast hook formatter agrees with `key-description' on real events.
Guards the hot-path optimisation: if they ever diverge, key statistics
would silently change shape."
  (dolist (keys (list [97] [24 99] (vconcat (kbd "M-x"))
                      (vconcat (kbd "<f1>")) (vconcat (kbd "C-M-S-x"))))
    (should (equal (mapconcat #'single-key-description keys " ")
                   (key-description keys)))))

(defun kfp-table-sum (table)
  "Add every count in TABLE."
  (let ((sum 0))
    (maphash (lambda (_key count) (setq sum (+ sum count))) table)
    sum))

(ert-deftest keyfreq-property-year-snapshots-are-disjoint ()
  "Year snapshots partition the archive: their counts add up exactly once.
Covers the report aggregation behind `keyfreq-html-history'."
  (kfp-with-options
   (dotimes (iteration 10)
     (let* ((dir (make-temp-file (format "kf-prop-%d-" iteration) t))
            (year-a (kfp-table iteration 6))
            (year-b (kfp-table (+ iteration 50) 5))
            (keyfreq-daily-directory dir)
            (keyfreq-daily-archive t)
            (keyfreq-html-history t))
       (unwind-protect
           (progn
             (keyfreq--write-table year-a (expand-file-name "2024.log" dir))
             (keyfreq--write-table year-b (expand-file-name "2025.log" dir))
             (let* ((snapshots (keyfreq--archive-snapshots
                                (kfp-fresh-file
                                 (format "now-%d.log" iteration))))
                    (years (cl-remove-if
                            (lambda (snapshot) (equal (car snapshot) "now"))
                            snapshots))
                    (seen 0))
               (should (= (length years) 2))
               (dolist (snapshot years)
                 (setq seen (+ seen (kfp-table-sum
                                     (keyfreq--snapshot-count snapshot)))))
               (should (= seen (+ (kfp-table-sum year-a)
                                  (kfp-table-sum year-b))))))
         (delete-directory dir t))))))

(provide 'keyfreq-property-tests)
;;; keyfreq-property-tests.el ends here
