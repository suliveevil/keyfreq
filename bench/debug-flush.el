(require 'cl-lib)
(load "/tmp/kf-build/keyfreq.elc" nil t)
(let ((table (make-hash-table :test 'equal))
      (keyfreq-key-table (make-hash-table :test 'equal))
      (keyfreq-char-table (make-hash-table :test 'equal))
      (keyfreq-excluded-commands nil)
      (keyfreq-excluded-regexp nil)
      (keyfreq-record-keys t)
      (keyfreq-table (make-hash-table :test 'equal))
      (keyfreq--fast-standard-table nil))
  (setq keyfreq--fast-standard-table keyfreq-table)
  (keyfreq--fast-reset)
  (keyfreq--fast-account 'fundamental-mode 'self-insert-command 5 5 97)
  (princ (format "dirty=%d highest=%S modes=%d cmds=%d count=%d\n"
                 keyfreq--fast-dirty-count
                 (aref keyfreq--fast-highest 0)
                 keyfreq--fast-mode-count keyfreq--fast-command-count
                 (aref (car (aref keyfreq--fast-rows 0)) 0)))
  (keyfreq--fast-flush)
  (princ (format "after flush table=%S dirty-count=%d\n"
                 (let (out) (maphash (lambda (k v) (push (cons k v) out)) keyfreq-table) out)
                 keyfreq--fast-dirty-count)))
