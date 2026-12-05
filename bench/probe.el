;;; probe.el --- scratch probes -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'keyfreq)

(defvar probe-dir (make-temp-file "kf-probe-" t))

(defun probe-fresh ()
  (setq keyfreq-file (expand-file-name "stats" probe-dir)
        keyfreq-file-lock (expand-file-name "lock" probe-dir)
        keyfreq-daily-archive nil
        keyfreq-key-file nil
        keyfreq-fast-counting t)
  (keyfreq--fast-reset)
  (clrhash keyfreq-table)
  (clrhash keyfreq-key-table)
  (clrhash keyfreq-char-table))

(defun probe-hook (mode command keys &optional chars prefix)
  (setq keyfreq--last-mode mode
        keyfreq--last-keys keys
        keyfreq--last-prefix prefix
        real-last-command command))

;; E1: does the character report see counts still in the dense rows?
(probe-fresh)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (probe-hook 'probe-mode 'self-insert-command 97 1 nil)
  (keyfreq--fast-pre-command-hook)          ; records the previous press
  (probe-hook 'probe-mode 'self-insert-command 98 1 nil)
  (keyfreq--fast-pre-command-hook))
(princ (format "E1 char-count=%d char-list=%S\n"
               (gethash (cons 'probe-mode 'self-insert-command) keyfreq-char-table 0)
               (car (keyfreq-char-list 'no-sort))))

;; E2: what does save-now claim when the write fails?
(probe-fresh)
(setq keyfreq-file (expand-file-name "readonly/stats" probe-dir))
(make-directory (file-name-directory keyfreq-file) t)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (probe-hook 'probe-mode 'forward-char nil 0 nil)
  (keyfreq--fast-pre-command-hook))
(cl-letf (((symbol-function 'keyfreq--write-file)
           (lambda (&rest _) (error "disk full"))))
  (let ((msg nil))
    (advice-add 'message :before (lambda (fmt &rest args)
                                   (unless msg (setq msg (apply #'format fmt args)))))
    (unwind-protect (keyfreq-save-now)
      (advice-remove 'message (lambda (fmt &rest args) nil)))
    (princ (format "E2 message=%S table-has-count=%d\n"
                   msg (hash-table-count keyfreq-table)))))

;; E3: a bignum counter, written by a merge, read back.
(probe-fresh)
(with-temp-buffer
  (insert (format "(((%s . forward-char) . %d))\n" 'probe-mode (* 10 (expt 10 18))))
  (write-region (point-min) (point-max) keyfreq-file nil 'nomessage))
(keyfreq--merge-in-place (let ((tbl (make-hash-table :test 'equal)))
                          (puthash (cons 'probe-mode 'forward-char) 1 tbl)
                          tbl))
(with-temp-file keyfreq-file (insert-file-contents keyfreq-file))
(princ (format "E3 file=%S\n"
               (with-temp-buffer (insert-file-contents keyfreq-file) (buffer-string))))
(let ((tbl (make-hash-table :test 'equal)))
  (keyfreq-table-load tbl)
  (princ (format "E3 loaded=%S\n" (gethash (cons 'probe-mode 'forward-char) tbl 'missing))))

;; E4: a float count in the file.
(probe-fresh)
(with-temp-buffer
  (insert "(((probe-mode . forward-char) . 3.0))\n")
  (write-region (point-min) (point-max) keyfreq-file nil 'nomessage))
(let ((tbl (make-hash-table :test 'equal)))
  (keyfreq-table-load tbl)
  (princ (format "E4 loaded=%S\n" (gethash (cons 'probe-mode 'forward-char) tbl 'missing))))

;; E5: an empty regexp in the exclusion list.
(probe-fresh)
(let ((keyfreq-excluded-regexp '("")))
  (princ (format "E5 match-p forward-char=%S filter=%S\n"
                 (keyfreq-match-p 'forward-char) (keyfreq--excluded-filter))))

;; E6: an error while materialising the key journal.
(probe-fresh)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (probe-hook 'probe-mode 'forward-char (vector 'bogus-event) 0 nil)
  (keyfreq--fast-pre-command-hook)
  (probe-hook 'probe-mode 'forward-char 97 1 nil)
  (keyfreq--fast-pre-command-hook)   ; flushes the first entry
  (princ (format "E6 before flush journal=%d keytable=%d\n"
                 (length keyfreq--fast-key-journal)
                 (hash-table-count keyfreq-key-table)))
  (condition-case err
      (progn (keyfreq--fast-flush)
             (princ (format "E6 flush ok keytable=%d\n" (hash-table-count keyfreq-key-table))))
    (error (princ (format "E6 flush error=%S table=%d journal=%d\n"
                          err (hash-table-count keyfreq-key-table)
                          (length keyfreq--fast-key-journal)))))
  ;; flush again: does the surviving journal add the same press twice?
  (condition-case err
      (progn (keyfreq--fast-flush)
             (princ (format "E6 second flush ok keytable=%d\n" (hash-table-count keyfreq-key-table))))
    (error (princ (format "E6 second flush error=%S\n" err)))))
