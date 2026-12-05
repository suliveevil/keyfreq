;;; probe2.el --- scratch probes, round two -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'keyfreq)

(defvar probe-dir (make-temp-file "kf-probe2-" t))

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

;; E1': char-count then char-list
(probe-fresh)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (setq keyfreq--last-mode 'probe-mode keyfreq--last-keys 97 keyfreq--last-prefix nil
        real-last-command 'self-insert-command)
  (keyfreq--fast-pre-command-hook)
  (setq keyfreq--last-keys 98)
  (keyfreq--fast-pre-command-hook))
(princ (format "E1 char-count=%d  char-list=%S\n"
               (keyfreq-char-count 'probe-mode 'self-insert-command)
               (car (keyfreq-char-list 'no-sort))))

;; E2': every message, and the return value of save-now
(probe-fresh)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (setq keyfreq--last-mode 'probe-mode keyfreq--last-keys nil keyfreq--last-prefix nil
        real-last-command 'forward-char)
  (keyfreq--fast-pre-command-hook)
  (setq keyfreq--last-keys nil)
  (keyfreq--fast-pre-command-hook))
(let ((messages nil))
  (cl-letf (((symbol-function 'keyfreq--write-file)
             (lambda (&rest _) (error "ENOSPC: disk full")))
            ((symbol-function 'message)
             (lambda (fmt &rest args) (push (apply #'format fmt args) messages))
             ))
    (let ((ret (keyfreq-save-now)))
      (princ (format "E2 return=%S table-left=%d messages=%S\n"
                     ret (hash-table-count keyfreq-table) (nreverse messages))))))

;; E6': key-description signals inside the journal loop
(probe-fresh)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (setq keyfreq--last-mode 'probe-mode keyfreq--last-keys 97 keyfreq--last-prefix nil
        real-last-command 'forward-char)
  (keyfreq--fast-pre-command-hook)
  (setq keyfreq--last-keys 98)
  (keyfreq--fast-pre-command-hook))
(princ (format "E6 journal-before=%d\n" (length keyfreq--fast-key-journal)))
(cl-letf (((symbol-function 'key-description)
           (lambda (&rest _) (error "Invalid key sequence")))
          ((symbol-function 'message) (lambda (&rest _) nil)))
  (condition-case err
      (keyfreq--fast-flush)
    (error (princ (format "E6 first flush error=%S keytable=%d journal-left=%d\n"
                          err (hash-table-count keyfreq-key-table)
                          (length keyfreq--fast-key-journal)))))
  (condition-case err
      (keyfreq--fast-flush)
    (error (princ (format "E6 second flush error=%S keytable=%d\n"
                          err (hash-table-count keyfreq-key-table))))))

;; E7: a save with a directory that does not exist (no lock can be created)
(probe-fresh)
(setq keyfreq-file (expand-file-name "no/such/dir/stats" probe-dir)
      keyfreq-file-lock (expand-file-name "no/such/dir/lock" probe-dir))
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (setq keyfreq--last-mode 'probe-mode keyfreq--last-keys nil keyfreq--last-prefix nil
        real-last-command 'forward-char)
  (keyfreq--fast-pre-command-hook))
(let ((messages nil))
  (cl-letf (((symbol-function 'message)
             (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
    (keyfreq-table-save keyfreq-table t)
    (princ (format "E7 messages=%S table-left=%d\n"
                   (nreverse messages) (hash-table-count keyfreq-table))))))

;; E8: does a save report success when the archive write fails but the
;; rollup succeeds?
(probe-fresh)
(setq keyfreq-daily-archive t)
(with-temp-buffer
  (setq major-mode 'probe-mode)
  (setq keyfreq--last-mode 'probe-mode keyfreq--last-keys nil keyfreq--last-prefix nil
        real-last-command 'forward-char)
  (keyfreq--fast-pre-command-hook))
(let ((messages nil))
  (cl-letf (((symbol-function 'keyfreq--archive-day)
             (lambda (_) (error "archive is on fire")))
            ((symbol-function 'message)
             (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
    (let ((ret (keyfreq-table-save keyfreq-table t)))
      (princ (format "E8 return=%S table-left=%d messages=%S\n"
                     ret (hash-table-count keyfreq-table) (nreverse messages)))))
