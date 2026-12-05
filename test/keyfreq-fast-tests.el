;;; keyfreq-fast-tests.el --- fast-path counters and A/B semantics -*- lexical-binding: t -*-
;;
;; The fast path keeps integer ids, dense rows and a self-insert run in
;; memory.  These tests pin the two metrics apart: invocations are calls,
;; characters are what those calls inserted, and a prefix argument must
;; not be merged with plain typing.

(require 'ert)
(require 'cl-lib)

(defvar kft-el (expand-file-name "../keyfreq.el"
                                (file-name-directory
                                 (expand-file-name (or load-file-name
                                                       buffer-file-name))))
  "The keyfreq.el under test.")

(defvar keyfreq-table)
(defvar keyfreq-key-table)
(defvar keyfreq-char-table)
(defvar keyfreq-fast-counting)
(defvar keyfreq--fast-standard-table)
(defvar keyfreq--last-keys)
(defvar keyfreq--last-mode)
(defvar keyfreq--last-prefix)
(defvar keyfreq-record-keys)
(defvar keyfreq-excluded-commands)
(defvar keyfreq-excluded-regexp)

(load kft-el nil t)

(unless (fboundp 'keyfreq--fast-flush)
  (error "keyfreq.el did not load from %s" kft-el))

(defmacro kft-with-fast (&rest body)
  "Run BODY against a fresh fast-path table."
  `(let ((table (make-hash-table :test 'equal))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (keyfreq-char-table (make-hash-table :test 'equal))
         (keyfreq-excluded-commands nil)
         (keyfreq-excluded-regexp nil)
         (keyfreq-record-keys t))
     (let ((keyfreq-table table)
           (keyfreq--fast-standard-table table))
       (keyfreq--fast-reset)
       (with-temp-buffer
         (setq major-mode 'fundamental-mode)
         ,@body))))

(defun kft-seed (keys &optional prefix)
  "Pretend the previous command used KEYS with PREFIX."
  (setq keyfreq--last-mode 'fundamental-mode
        keyfreq--last-keys keys
        keyfreq--last-prefix prefix
        real-last-command 'self-insert-command))

(defun kft-calls (command)
  (gethash (cons 'fundamental-mode command) keyfreq-table 0))

(defun kft-chars (command)
  (gethash (cons 'fundamental-mode command) keyfreq-char-table 0))

(ert-deftest keyfreq-fast-plain-run-counts-both-metrics ()
  "Five plain `a' calls are five invocations and five characters."
  (kft-with-fast
   (kft-seed 97)
   (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
     (dotimes (_ 5) (keyfreq-pre-command-hook))
     (keyfreq--fast-flush)
     (should (= 5 (kft-calls 'self-insert-command)))
     (should (= 5 (kft-chars 'self-insert-command)))
     (should (= 5 (gethash '(fundamental-mode self-insert-command "a")
                            keyfreq-key-table 0))))))

(ert-deftest keyfreq-fast-prefix-run-is-separate ()
  "`C-u 5 a' is one call inserting five characters, not five calls."
  (kft-with-fast
   (kft-seed 97)
   (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
     (dotimes (_ 5) (keyfreq-pre-command-hook))
     (kft-seed (vconcat (kbd "C-u 5 a")) 5)
     (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
       (keyfreq-pre-command-hook)
       (keyfreq--fast-flush)
       ;; The five plain calls and the prefixed one are both recorded.
       (should (= 6 (kft-calls 'self-insert-command)))
       (should (= 10 (kft-chars 'self-insert-command)))
       (should (= 5 (gethash '(fundamental-mode self-insert-command "a")
                             keyfreq-key-table 0)))
       (should (= 1 (gethash '(fundamental-mode self-insert-command "C-u 5 a")
                             keyfreq-key-table 0)))))))

(ert-deftest keyfreq-fast-flush-is-idempotent ()
  "Flushing twice must not add the same run twice."
  (kft-with-fast
   (kft-seed 97)
   (cl-letf (((symbol-function 'this-command-keys) (lambda () [97])))
     (dotimes (_ 3) (keyfreq-pre-command-hook))
     (keyfreq--fast-flush)
     (let ((calls (kft-calls 'self-insert-command))
           (chars (kft-chars 'self-insert-command)))
       (keyfreq--fast-flush)
       (should (= calls (kft-calls 'self-insert-command)))
       (should (= chars (kft-chars 'self-insert-command)))))))

(ert-deftest keyfreq-fast-non-insert-has-no-characters ()
  "A non-self-insert command counts as a call but inserts nothing."
  (kft-with-fast
   (setq keyfreq--last-mode 'fundamental-mode
         keyfreq--last-keys 102
         keyfreq--last-prefix nil
         real-last-command 'forward-char)
   (cl-letf (((symbol-function 'this-command-keys) (lambda () [102])))
     (keyfreq-pre-command-hook)
     (keyfreq--fast-flush)
     (should (= 1 (kft-calls 'forward-char)))
     (should (= 0 (kft-chars 'forward-char))))))

(ert-deftest keyfreq-fast-save-keeps-both-metrics ()
  "Saving and loading preserves calls and characters."
  (kft-with-fast
   (let* ((dir (make-temp-file "keyfreq-fast-" t))
          (keyfreq-file (expand-file-name "keys" dir))
          (keyfreq-key-file (expand-file-name "raw" dir))
          (keyfreq-daily-directory nil)
          (keyfreq-autosave-timeout nil))
     (unwind-protect
         (progn
           (kft-seed 97)
           (cl-letf (((symbol-function 'this-command-keys)
                      (lambda () [97])))
             (dotimes (_ 5) (keyfreq-pre-command-hook))
             (keyfreq-table-save table t)
             (should (= 0 (hash-table-count table)))
             ;; Characters travel in the log now; the sidecar is a
             ;; compaction-time view.
             (should (cl-some (lambda (record) (gethash "d" record))
                              (car (keyfreq--log-read (keyfreq--log-path)))))
             (let ((table2 (make-hash-table :test 'equal))
                   (keyfreq-char-table (make-hash-table :test 'equal)))
               (let ((keyfreq-table table2)
                     (keyfreq--fast-standard-table table2))
                 (keyfreq-table-load table2)
                 (should (= 5 (gethash '(fundamental-mode . self-insert-command)
                                       table2 0)))
                 (should (= 5 (gethash '(fundamental-mode . self-insert-command)
                                       keyfreq-char-table 0)))))))
       (delete-directory dir t)))))

(provide 'keyfreq-fast-tests)
;;; keyfreq-fast-tests.el ends here
