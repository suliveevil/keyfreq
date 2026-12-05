;;; keyfreq-bench-save.el --- cost of flush, encode, merge  -*- lexical-binding: t; -*-
;; Run: emacs -Q --batch -L /tmp/kf-build -l bench/keyfreq-bench-save.el
;;
;; Every timed run refills the dense rows first, so the numbers describe
;; a full 10-mode x 400-command working set rather than an empty one.
;; `old-style flush' replays the pre-change loop shape -- walk every mode
;; and every id up to the capacity, whatever was touched -- so the two
;; columns are the same data through the same table, only the traversal
;; differs.

(require 'cl-lib)
(require 'keyfreq)

(defvar keyfreq-bench--dir (make-temp-file "keyfreq-bench-" t))
(defconst keyfreq-bench--modes 10)
(defconst keyfreq-bench--per-mode 400)

(defun keyfreq-bench--fill ()
  "Populate the dense rows: the state right before a flush."
  (keyfreq--fast-reset)
  (clrhash keyfreq-table)
  (clrhash keyfreq-char-table)
  (dotimes (m keyfreq-bench--modes)
    (let ((mode (intern (format "mode-%d" m))))
      (dotimes (c keyfreq-bench--per-mode)
        (keyfreq--fast-account mode (intern (format "cmd-%d" c))
                               3 3 (vector (+ 97 (mod c 26))))))))

(defun keyfreq-bench--old-style-flush ()
  "Replay the old flush: every mode, every id up to the capacity."
  (let ((capacity 512))
    (dotimes (mode-id keyfreq-bench--modes)
      (let ((row (aref keyfreq--fast-rows mode-id)))
        (when row
          (let ((inv (car row))
                (chr (cdr row)))
            (dotimes (id capacity)
              (let ((n (aref inv id)))
                (when (> n 0)
                  (puthash (cons (aref keyfreq--fast-modes mode-id)
                                 (aref keyfreq--fast-commands id))
                           n keyfreq-table))
                (let ((chars (aref chr id)))
                  (when (> chars 0)
                    (puthash (cons (aref keyfreq--fast-modes mode-id)
                                   (aref keyfreq--fast-commands id))
                             chars keyfreq-char-table)))))))))))

(defun keyfreq-bench--time (label thunk)
  "Refill, then time THUNK (best of three runs)."
  (let ((best most-positive-fixnum) (grown 0))
    (dotimes (_ 3)
      (keyfreq-bench--fill)
      (let ((start (float-time)))
        (funcall thunk)
        (setq best (min best (- (float-time) start)))
        (setq grown (max grown (hash-table-count keyfreq-table)))))
    (princ (format "%-34s %8.2f ms  (%d rows)\n" label (* best 1000) grown))))

(let ((keyfreq-file (expand-file-name "stats" keyfreq-bench--dir))
      (keyfreq-file-lock (expand-file-name "lock" keyfreq-bench--dir))
      (keyfreq-daily-archive nil)
      (keyfreq-record-keys nil)
      (keyfreq-fast-counting t))
  (keyfreq-bench--time "old-style flush (all ids)"
                       (lambda () (keyfreq-bench--old-style-flush)))
  (keyfreq-bench--time "new flush (dirty rows only)"
                       (lambda () (keyfreq--fast-flush)))

  (keyfreq-bench--fill)
  (keyfreq--fast-flush)
  (dotimes (i 4000)
    (puthash (cons (intern (format "mode-%d" (mod i 10)))
                   (intern (format "cmd-%d" i)))
             (+ 1 i) keyfreq-table))
  (let ((best most-positive-fixnum))
    (dotimes (_ 5)
      (let ((start (float-time)))
        (keyfreq-json-encode keyfreq-table)
        (setq best (min best (- (float-time) start)))))
    (princ (format "%-34s %8.2f ms\n" "json encode 4000 entries" (* best 1000))))

  ;; Saving is now one append of one JSON line, so the number to watch is
  ;; the whole `keyfreq-table-save', not an in-place rewrite of the sexp.
  (let ((best most-positive-fixnum))
    (dotimes (_ 5)
      (let ((start (float-time))
            (copy (copy-hash-table keyfreq-table)))
        (keyfreq-table-save copy t)
        (setq best (min best (- (float-time) start)))))
    (princ (format "%-34s %8.2f ms\n" "save 4000 entries (one append)"
                   (* best 1000))))
  (dolist (file (list keyfreq-file
                      (concat (expand-file-name keyfreq-file) ".log")))
    (when (file-exists-p file)
      (princ (format "%-34s %8d bytes\n"
                     (file-name-nondirectory file)
                     (or (file-attribute-size (file-attributes file)) 0)))))
  (delete-directory keyfreq-bench--dir t))
