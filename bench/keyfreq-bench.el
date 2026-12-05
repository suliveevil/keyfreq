;;; keyfreq-bench.el --- measure the per-keystroke cost -*- lexical-binding: t; -*-
;; Run: emacs -Q --batch -L . -l bench/keyfreq-bench.el
;;
;; Measures the hook itself with `this-command-keys' stubbed to a
;; one-character string, which is what most real keystrokes look like.
;; `real-last-command' is a self-insert command, so both paths take their
;; worst case: the key is formatted and a counter is written.

(require 'cl-lib)
(require 'keyfreq)

(defconst keyfreq-bench--n 200000)
(defconst keyfreq-bench--warm 20000)

(defmacro keyfreq-bench--per-iteration (&rest body)
  "Run BODY `keyfreq-bench--n' times, return seconds per iteration."
  (declare (indent 0))
  `(let ((start (float-time)))
     (dotimes (_ keyfreq-bench--n) ,@body)
     (/ (- (float-time) start) keyfreq-bench--n)))

(defun keyfreq-bench--reset ()
  "Forget every counter, in memory only."
  (keyfreq--fast-reset)
  (clrhash keyfreq-table)
  (clrhash keyfreq-key-table)
  (clrhash keyfreq-char-table)
  (setq keyfreq--last-keys nil
        keyfreq--last-mode nil
        keyfreq--last-prefix nil))

(defun keyfreq-bench--keystroke ()
  "Invoke the hook n times with a stubbed key sequence."
  (let ((real-last-command 'self-insert-command)
        (this-command 'self-insert-command)
        (current-prefix-arg nil))
    (cl-letf (((symbol-function 'this-command-keys) (lambda () "a")))
      (keyfreq-bench--per-iteration
        (keyfreq-pre-command-hook)))))

(defun keyfreq-bench--report (label seconds)
  "Print LABEL with the per-key cost in SECONDS."
  (princ (format "%-28s %8.3f us/key\n" label (* seconds 1e6))))

(defun keyfreq-bench--one-path (fast)
  "Time one path, FAST non-nil for the dense path."
  (keyfreq-bench--reset)
  (setq keyfreq-fast-counting fast)
  (keyfreq-bench--keystroke))

(defun keyfreq-bench-run ()
  "Run the benchmark and print the numbers."
  (keyfreq-bench--one-path t)
  (keyfreq-bench--one-path nil)
  (let ((fast (keyfreq-bench--one-path t))
        (legacy (keyfreq-bench--one-path nil)))
    (keyfreq-bench--report "fast path" fast)
    (keyfreq-bench--report "legacy path" legacy)
    (princ (format "%-28s %10.1fx\n" "speedup" (/ legacy fast)))))

;; Second shape: many distinct commands in one mode, so the dense-row
;; lookup and the journal push dominate instead of the run collapse.
(defun keyfreq-bench-many-commands ()
  "Time the fast path across 200 distinct commands."
  (keyfreq-bench--reset)
  (setq keyfreq-fast-counting t)
  (let* ((commands (mapcar (lambda (i) (intern (format "cmd-%d" i)))
                           (number-sequence 0 199)))
         (real-last-command 'self-insert-command)
         (i 0)
         (start (float-time)))
    (cl-letf (((symbol-function 'this-command-keys) (lambda () "a")))
      (dotimes (_ keyfreq-bench--n)
        (setq real-last-command (nth (mod i 200) commands)
              i (1+ i))
        (keyfreq-pre-command-hook)))
    (keyfreq-bench--report "fast path, 200 commands"
                           (/ (- (float-time) start) keyfreq-bench--n))))

(keyfreq-bench-run)
(keyfreq-bench-many-commands)
