;;; find-unbalanced.el --- report the first top-level form that will not read
(with-temp-buffer
  (insert-file-contents "keyfreq.el")
  (goto-char (point-min))
  (let ((done nil) (n 0))
    (while (and (not done) (not (eobp)))
      (skip-chars-forward " \t\n\r")
      (if (eobp)
          (setq done t)
        (let ((start (point)))
          (condition-case err
              (progn (read (current-buffer)) (setq n (1+ n)))
            (error
             (princ (format "BROKEN after %d forms, at line %d: %S\n"
                            n (line-number-at-pos start) err))
             (setq done t)))))
    (princ (format "forms read: %d, point at line %d\n" n (line-number-at-pos)))))
