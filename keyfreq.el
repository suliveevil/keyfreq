;;; keyfreq.el --- track command frequencies -*- coding: utf-8; lexical-binding: t; -*-
;;
;; Copyright 2009-2010, 2015 by David Capello
;; Copyright 2008 by Xah Lee
;; Copyright 2006 by Michal Nazarewicz
;; Copyright 2006 by Ryan Yeske
;;
;; Author: Ryan Yeske, Michal Nazarewicz (mina86/AT/mina86.com)
;; Maintainer: David Capello, Xah lee
;; Created: 2006
;;
;; Package-Requires: ((cl-lib "0.5"))
;;
;;
;; Keyfreq is free software; you can redistribute it and/or modify it
;; under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3 of the License, or
;; (at your option) any later version.
;;
;; Version 1.7 - 2015-09 - David Capello
;; * Avoid accumulating key frequency if keyfreq-file-release-lock fails
;;
;; Version 1.6 - 2015-09 - David Capello
;; * Added keyfreq-reset thanks to @w-vi
;; * Fixed issue running multiple instances of Emacs 24.5
;;
;; Version 1.5 - 2014-11 - David Capello
;; * Support cl-lib or cl
;; * Minor doc fixes
;;
;; Version 1.4 - 2010-09 - David Capello
;; * Renamed from command-frequency to keyfreq
;; * Now keyfreq-table holds "deltas"
;; * Removed a lot of "facility" functions to keep the code simple.
;; * Rename keyfreq-summarize-all-modes -> keyfreq-groups-major-modes.
;; * Added keyfreq-filter-major-mode
;; * Added lock file to avoid overwrite the file by two processes at
;;   the same time.
;;
;; Version 1.3 - 2009-09 - David Capello
;; * Added keyfreq-summarize-all-modes
;;
;; Version 1.2 - 2009-09 - David Capello
;; * Now each hash hash-key is a (major-mode . command) cons. Now only
;;   symbols are recorded.
;;
;; Version 1.1 - 2008-09
;; - Replaced the use of this-command var by real-last-command, so
;;   that the commands backward-kill-word, kill-word, kill-line,
;;   kill-region, do not all get counted as kill-region. Changed
;;   post-command-hook to pre-command-hook
;;
;; Version 1.0 - 2007
;; - Made into a full featured minor mode.  Added full doc
;;   strings. Added feature to save and read to disk the frequency
;;   hash table. Added ability to set user preference using emacs's
;;   customization system. Code is ~400 lines. This version is made by
;;   Michal Nazarewicz in 2007.
;;
;; Version 0.1 - 2006
;; - First version by Ryan Yeske. A quick hack of about 40 lines.
;;

;;; Commentary:
;;
;; HOW TO USE IT?
;;
;; Include the following lines in your .emacs file:
;;
;;   (require 'keyfreq)
;;   (keyfreq-mode 1)
;;   (keyfreq-autosave-mode 1)
;;
;; And use `keyfreq-show' to see how many times you used a command.
;;
;;; Code:

(require 'cl-lib)
;; json.el is only the fallback for Emacsen older than 27: every call below
;; goes to the C `json-serialize' when it exists, so the Lisp encoder would
;; otherwise be 40 KB of dead code loaded at startup.
(declare-function json-encode "json" (object))
(declare-function json-encode-string "json" (string))
(defvar json-encoding-pretty-print)
(unless (fboundp 'json-serialize) (require 'json))

;; The `:set' functions of the options below run while this file is being
;; loaded, so they -- and the variables they touch -- have to be defined
;; before the `defcustom' forms that name them.

(defvar keyfreq--excluded-filter nil
  "Cached regexp built from `keyfreq-excluded-regexp'.
Nil means nothing is excluded by regexp, either because the option is
empty or because one of its entries does not compile.")
(defvar keyfreq--excluded-filter-for 'keyfreq--unset
  "The value of `keyfreq-excluded-regexp' the filter was built from.")

(defun keyfreq--set-excluded-regexp (symbol value)
  "Set SYMBOL to VALUE, refusing entries that would break counting.

An entry that is not a valid regexp is refused.  So is one that matches
the empty string, because `string-match-p' would then match every
command name and keyfreq would record nothing -- the failure would look
like the mode having stopped working, months after the option was set."
  (dolist (regexp value)
    (condition-case err
        (string-match-p regexp "")      ; compile it: invalid ones signal
      (error
       (user-error "keyfreq-excluded-regexp: %S is not a valid regexp (%s)"
                   regexp (error-message-string err))))
    (when (string-match-p regexp "")
      (user-error "keyfreq-excluded-regexp: %S matches the empty string, which would exclude every command"
                  regexp)))
  (set-default symbol value)
  (setq keyfreq--excluded-filter-for 'keyfreq--unset))

(defun keyfreq--set-record-prompts (symbol value)
  "Set SYMBOL to VALUE and install or remove the prompt advice.

Without this the option would only be read when `keyfreq-mode' is
switched on, and turning it off afterwards would leave the advice in
place until the mode was toggled."
  (set-default symbol value)
  (when (and (boundp 'keyfreq-mode) keyfreq-mode)
    (if value
        (keyfreq--enable-prompt-advice)
      (keyfreq--disable-prompt-advice))))

(defgroup keyfreq nil
  "Customization group for Keyfreq mode.
This mode stores number of times each command was called and
provides it as a statistical data."
  :package-version '(keyfreq . "1.7")
  :group 'local
  :prefix "keyfreq")

(defcustom keyfreq-record-prompts t
  "When non-nil, also record the keys that prompts read directly.

Commands such as `query-replace' read their per-hit keys outside the
command loop, so `pre-command-hook' never sees them.  Advising
`read-event', `read-char' and `read-key' recovers them.  Because no real
command runs for those keys they are counted under the pseudo command
`keyfreq-prompt', which `keyfreq-excluded-commands' can exclude in turn."
  :group 'keyfreq
  :type 'boolean
  :set #'keyfreq--set-record-prompts)

;;;###autoload
(define-minor-mode keyfreq-mode
  "Toggle recording of how often each command runs.

While the mode is on, every command call is counted per major mode, which
is what makes the usage statistics behind the keyfreq-* functions
available."
  :global t
  :init-value nil
  :lighter nil
  :keymap nil
  :group 'keyfreq

  (if keyfreq-mode
      (progn
        (add-hook 'pre-command-hook 'keyfreq-pre-command-hook)
        ;; Counting without a way out loses everything when Emacs quits,
        ;; so the mode itself flushes on exit; `keyfreq-autosave-mode'
        ;; only adds the periodic timer on top of this.
        (add-hook 'kill-emacs-hook 'keyfreq-mustsave--do)
        (when keyfreq-record-prompts (keyfreq--enable-prompt-advice)))
    (remove-hook 'pre-command-hook 'keyfreq-pre-command-hook)
    ;; Leave the hook in place when the autosave mode still wants it.
    (unless (and (boundp 'keyfreq-autosave-mode) keyfreq-autosave-mode)
      (remove-hook 'kill-emacs-hook 'keyfreq-mustsave--do))
    ;; Flush what was counted while the mode was on.
    (keyfreq-mustsave--do)
    (keyfreq--disable-prompt-advice)))


(defcustom keyfreq-buffer "*frequencies*"
  "Buffer where frequencies are displayed."
  :group 'keyfreq
  :type 'string)

(defcustom keyfreq-folder (file-name-directory (or load-file-name buffer-file-name))
  "Where keyfreq is installed to retrieve the script.js file."
  :group 'keyfreq
  :type 'string)

(defcustom keyfreq-file "~/.emacs.keyfreq"
  "File that `keyfreq-table' is saved to and loaded from.

`keyfreq-table-save' and `keyfreq-table-load' use it by default."
  :group 'keyfreq
  :type 'file)


(defcustom keyfreq-file-lock "~/.emacs.keyfreq.lock"
  "Lock file to update the `keyfreq-file'."
  :group 'keyfreq
  :type 'file)

(defcustom keyfreq-excluded-regexp '()
  "List of commands in REGEXP-FORM excluded by keyfreq.

Every entry has to be a valid regexp.  An invalid one is refused when the
option is set through the customization system, and is ignored -- with one
message -- when it is set some other way: `keyfreq-match-p' runs on every
keystroke, and a regexp that cannot compile would otherwise break the
command loop."
  :group 'keyfreq
  :type '(repeat string)
  :set #'keyfreq--set-excluded-regexp)

(defcustom keyfreq-coding-system nil
  "Coding system used to read and write `keyfreq-file'.
Nil means detect it from the file, which is the safe default: an
existing file keeps its original encoding instead of being
re-encoded behind the user's back."
  :group 'keyfreq
  :type '(choice (const :tag "Detect from the file" nil)
                 coding-system))

(defvar keyfreq-table (make-hash-table :test 'equal :size 128)
  "Hash table of command call counts keyed by (MODE . COMMAND).

It holds the number of times each command was called in each major mode
since the frequencies were last saved in `keyfreq-file'.")

(defvar keyfreq-excluded-commands '()
  "List of commands excluded by keyfreq.")

(defun keyfreq--excluded-filter ()
  "Return the cached regexp for `keyfreq-excluded-regexp', or nil.

This runs on every keystroke, so the filter is built once per value of
the option.  A value that does not compile is reported once and then
ignored, which keeps a typo in the option from breaking every keypress.

A filter that matches the empty string is also refused: `string-match-p'
would match every command name with it -- an empty element in the list,
or a stray `^', would stop keyfreq recording anything at all, and that
looks exactly like the mode being broken."
  (unless (eq keyfreq--excluded-filter-for keyfreq-excluded-regexp)
    (setq keyfreq--excluded-filter-for keyfreq-excluded-regexp
          keyfreq--excluded-filter nil)
    (when keyfreq-excluded-regexp
      (let ((filter (mapconcat (lambda (x) (concat "\\(?:" x "\\)"))
                               keyfreq-excluded-regexp "\\|")))
        (condition-case err
            (if (string-match-p filter "")
                (message "keyfreq: ignoring `keyfreq-excluded-regexp': %S matches every command name"
                         keyfreq-excluded-regexp)
              (setq keyfreq--excluded-filter filter))
          (error
           (message "keyfreq: ignoring `keyfreq-excluded-regexp' (%s)"
                    (error-message-string err)))))))
  keyfreq--excluded-filter)

(defun keyfreq-match-p (cmd)
  "Return non-nil when CMD is excluded from counting.

CMD is excluded when it is a member of `keyfreq-excluded-commands' or
matches `keyfreq-excluded-regexp'."
  ;; HACK Inspire by `consult--regexp-filter'.  The empty-regexp case is
  ;; the common one and runs on every keystroke, so skip the cache lookup.
  (or (memq cmd keyfreq-excluded-commands)
      (and keyfreq-excluded-regexp
           (let ((filter (keyfreq--excluded-filter)))
             (and filter
                  (symbolp cmd)
                  (string-match-p filter (symbol-name cmd)))))))


(defconst keyfreq-prompt-command 'keyfreq-prompt
  "Pseudo command standing for keys read outside the command loop.")

(defvar keyfreq--prompt-advised nil
  "The read functions that currently carry `keyfreq--record-prompt'.

The value is the list `keyfreq--prompt-functions' returned when the
advice was installed, so removal touches exactly the functions that
were advised.")

(defun keyfreq--count-command (mode command)
  "Add one invocation of COMMAND in MODE to `keyfreq-table'."
  ;; Runs on every keystroke: a default of 0 removes the missing-key branch.
  (let ((key (cons mode command)))
    (puthash key (1+ (gethash key keyfreq-table 0)) keyfreq-table)))

(defcustom keyfreq-record-keys t
  "When non-nil, record the key sequence that invoked each command.

`keyfreq' counts commands and resolves their keys later with
`where-is-internal', which cannot tell which of two bindings was
actually used and cannot tell which character was typed (every typed
character is the single command `self-insert-command').  Recording
`this-command-keys' at invocation time gives the exact key; it is kept
in a side file so the existing counters keep working unchanged."
  :group 'keyfreq
  :type 'boolean)

(defcustom keyfreq-key-file nil
  "File recording the keys that invoked each command.
Nil means `keyfreq-file' with `.keys' appended."
  :group 'keyfreq
  :type '(choice (const :tag "Derive from keyfreq-file" nil) file))

(defcustom keyfreq-daily-archive t
  "When non-nil, keep one file per day under `keyfreq-daily-directory'.

`keyfreq-file' stays the cumulative rollup that the \"All time\" view
reads, and `keyfreq-key-file' the all-time key total.  The daily
archives are the authority for the Today / 7 days / 30 days and month
views -- one counter file and one key file per day -- and they make the
rollup rebuildable with `keyfreq-rebuild-rollup'."
  :group 'keyfreq
  :type 'boolean)

(defcustom keyfreq-daily-directory nil
  "Directory holding the per-day archives.
Nil means a `keyfreq-days' directory next to `keyfreq-file'."
  :group 'keyfreq
  :type '(choice (const :tag "Next to keyfreq-file" nil) directory))

(defcustom keyfreq-daily-retention nil
  "Number of days of daily archives to keep, nil to keep them all.

When set, `keyfreq-compact-archives' folds every daily archive older
than this into a monthly archive: 2026-07.log then holds the sum of
the days of July 2026, and the day files it was built from are gone.
The leftovers are compacted once a day, while saving.

A month archive carries exactly the counts of the days it replaces, so
no period loses data: only the resolution of the older end of the
history changes, from one day to one month.  The value must be at
least 30, because the Last 30 days view reads day archives."
  :group 'keyfreq
  :type '(choice (const :tag "Keep every day" nil)
                 (integer :tag "Days")))

(defcustom keyfreq-monthly-retention nil
  "Number of months of monthly archives to keep, nil to keep them all.

The second step down: once `keyfreq-daily-retention' has folded the
days into months, this folds the months older than it into one file per
year -- 2023.log then holds what the months of 2023 held.  The archive
directory ends up layered, fine at the recent end and coarse at the old
one:

    last 30 days           one file per day
    older, up to a year    one file per month
    older still            one file per year

All time is the sum of the three layers, and no count is either lost or
counted twice: what changes is the resolution of the old end."
  :group 'keyfreq
  :type '(choice (const :tag "Keep every month" nil)
                 (integer :tag "Months")))

(defvar keyfreq-key-table (make-hash-table :test 'equal)
  "Pending key counts, keyed by (MAJOR-MODE COMMAND KEY-DESCRIPTION).")

(defvar keyfreq--last-keys nil
  "Key description of the invocation that is about to be recorded.")

(defvar keyfreq--last-mode nil
  "Major mode of the buffer the invocation in `keyfreq--last-keys' runs in.

`pre-command-hook' fires before the command runs, so the mode seen when
the *next* invocation is recorded is the one the command ended up in.
A command that switches buffers -- `find-file', `switch-to-buffer',
`dired', Magit -- would therefore be counted against the mode of the
buffer it opened rather than the one it ran in.  Remembering the mode
here, next to the keys, keeps both halves of the pairing on the same
footing.")

;;; ------------------------------------------------------------------
;;; Fast counting path
;;; ------------------------------------------------------------------
;;
;; The command loop pays for every keystroke, so the fast path does the
;; least possible there: a symbol is turned into an integer id once, the
;; count lives in a dense row of fixnums, and consecutive identical
;; `self-insert-command' calls collapse into one run.  Everything that
;; needs a string -- key descriptions, the public hash tables, the file
;; format -- is produced when the run is flushed, not per key.

(defcustom keyfreq-fast-counting t
  "When non-nil, count keystrokes through the integer fast path.

The public tables and the on-disk format are unchanged: the fast path
keeps dense counters and a journal in memory, then materialises them
into `keyfreq-table' and `keyfreq-key-table' before a read or a save.
Set this to nil to use the historical per-command hash path."
  :group 'keyfreq
  :type 'boolean)

(defvar keyfreq--fast-standard-table keyfreq-table
  "The table object the fast path feeds.
A caller that binds `keyfreq-table' to a fresh table gets the historical
path, which keeps the public variable usable as a plain hash table.")

(defvar keyfreq--fast-command-ids (make-hash-table :test 'eq))
(defvar keyfreq--fast-mode-ids (make-hash-table :test 'eq))
(defvar keyfreq--fast-commands (make-vector 256 nil)
  "Vector mapping a command id to its symbol.")
(defvar keyfreq--fast-modes (make-vector 32 nil)
  "Vector mapping a mode id to its symbol.")
(defvar keyfreq--fast-rows (make-vector 32 nil)
  "Vector of (INVOCATIONS . CHARS) rows, one per mode id.")
(defvar keyfreq--fast-dirty (make-vector 32 nil)
  "Non-nil for each mode id whose row changed since the last flush.

Without it a flush would walk every mode at the current command
capacity -- 32 x 4096 cells once the last id passed 2048 -- to find the
handful of cells a session actually touched.")
(defvar keyfreq--fast-dirty-count 0
  "How many entries of `keyfreq--fast-dirty' are non-nil.")
(defvar keyfreq--fast-highest (make-vector 32 0)
  "One past the highest command id ever counted in each mode id.

A flush only has to look at the prefix of a row below this bound instead
of the whole capacity.")
(defvar keyfreq--fast-command-count 0)
(defvar keyfreq--fast-mode-count 0)
(defvar keyfreq--fast-capacity 256)
(defvar keyfreq--fast-run-mode nil)
(defvar keyfreq--fast-run-command nil)
(defvar keyfreq--fast-run-key nil)
(defvar keyfreq--fast-run-chars 1)
(defvar keyfreq--fast-run-invocations 0)
(defvar keyfreq--fast-key-journal nil
  "Key counts waiting to be turned into descriptions.")
(defvar keyfreq--last-prefix nil
  "Prefix argument of the command in `keyfreq--last-keys'.")

(defvar keyfreq-char-table (make-hash-table :test 'equal)
  "Inserted characters per (MAJOR-MODE . COMMAND).
This is the second metric: `keyfreq-table' counts invocations, this
table counts how many characters each invocation actually inserted.")

(defun keyfreq-char-count (mode command)
  "Return how many characters COMMAND inserted in MODE."
  (when (keyfreq--fast-enabled-p)
    (keyfreq--fast-flush))
  (gethash (cons mode command) keyfreq-char-table 0))

(defun keyfreq-char-list (&optional reverse limit)
  "Like `keyfreq-list', but sum inserted characters instead of calls.

REVERSE and LIMIT mean what they mean in `keyfreq-list'."
  ;; The dense rows hold the characters typed since the last flush, and
  ;; `keyfreq-list' only flushes the counter table, so a report read here
  ;; would otherwise lag behind by a whole save interval.
  (when (keyfreq--fast-enabled-p)
    (keyfreq--fast-flush))
  (keyfreq-list keyfreq-char-table reverse limit))

(defun keyfreq--char-file ()
  "Return the sidecar file holding the inserted-character totals."
  (concat (expand-file-name keyfreq-file) ".chars"))

(defun keyfreq--load-chars ()
  "Merge the sidecar character totals into `keyfreq-char-table'."
  (let ((file (keyfreq--char-file)))
    (when (file-exists-p file)
      (dolist (entry (car (keyfreq--read-counts file)))
        (puthash (car entry) (+ (gethash (car entry) keyfreq-char-table 0)
                                (cdr entry))
                 keyfreq-char-table)))))

(defun keyfreq--fast-enabled-p ()
  "Return non-nil when the fast path owns the current table."
  (and keyfreq-fast-counting
       (eq keyfreq-table keyfreq--fast-standard-table)))

(defun keyfreq--fast-grow-commands ()
  "Double the command capacity, extending every mode row."
  (let* ((old keyfreq--fast-capacity)
         (new (* 2 old))
         (extra (make-vector (- new old) 0)))
    (setq keyfreq--fast-commands
          (vconcat keyfreq--fast-commands
                   (make-vector (- new old) nil)))
    (dotimes (i keyfreq--fast-mode-count)
      (let ((row (aref keyfreq--fast-rows i)))
        (when row
          (setcar row (vconcat (car row) extra))
          (setcdr row (vconcat (cdr row) extra)))))
    (setq keyfreq--fast-capacity new)))

(defun keyfreq--fast-mode-id (mode)
  "Return the integer id of MODE, assigning one on first sight."
  (or (gethash mode keyfreq--fast-mode-ids)
      (let ((id keyfreq--fast-mode-count))
        (when (>= id (length keyfreq--fast-modes))
          (setq keyfreq--fast-modes
                (vconcat keyfreq--fast-modes
                         (make-vector (length keyfreq--fast-modes) nil)))
          (setq keyfreq--fast-rows
                (vconcat keyfreq--fast-rows
                         (make-vector (length keyfreq--fast-rows) nil)))
          (setq keyfreq--fast-dirty
                (vconcat keyfreq--fast-dirty
                         (make-vector (length keyfreq--fast-dirty) nil)))
          (setq keyfreq--fast-highest
                (vconcat keyfreq--fast-highest
                         (make-vector (length keyfreq--fast-highest) 0))))
        (puthash mode id keyfreq--fast-mode-ids)
        (aset keyfreq--fast-modes id mode)
        (aset keyfreq--fast-rows id
              (cons (make-vector keyfreq--fast-capacity 0)
                    (make-vector keyfreq--fast-capacity 0)))
        (setq keyfreq--fast-mode-count (1+ id))
        id)))

(defun keyfreq--fast-command-id (command)
  "Return the integer id of COMMAND, assigning one on first sight."
  (or (gethash command keyfreq--fast-command-ids)
      (let ((id keyfreq--fast-command-count))
        (when (>= id keyfreq--fast-capacity)
          (keyfreq--fast-grow-commands))
        (puthash command id keyfreq--fast-command-ids)
        (aset keyfreq--fast-commands id command)
        (setq keyfreq--fast-command-count (1+ id))
        id)))

(defun keyfreq--fast-raw-keys ()
  "Return the current command's keys without formatting them.
A single event is stored as the event itself, so the common case does
not allocate a vector.  Longer sequences are copied because the command
loop may reuse the vector it returns."
  (let ((keys (this-command-keys)))
    (cond ((null keys) nil)
          ((and (vectorp keys) (= (length keys) 1)) (aref keys 0))
          ((stringp keys) (if (= (length keys) 1) (aref keys 0)
                            (vconcat keys)))
          (t (copy-sequence keys)))))

(defun keyfreq--fast-account (mode command invocations chars keys)
  "Add INVOCATIONS and CHARS of COMMAND in MODE to the dense rows."
  (unless (keyfreq-match-p command)
    (let* ((mode-id (keyfreq--fast-mode-id mode))
           (command-id (keyfreq--fast-command-id command))
           (row (aref keyfreq--fast-rows mode-id))
           (inv (car row))
           (chr (cdr row)))
      (aset inv command-id (+ (aref inv command-id) invocations))
      (when (> chars 0)
        (aset chr command-id (+ (aref chr command-id) chars)))
      (when (>= command-id (aref keyfreq--fast-highest mode-id))
        (aset keyfreq--fast-highest mode-id (1+ command-id)))
      (unless (aref keyfreq--fast-dirty mode-id)
        (aset keyfreq--fast-dirty mode-id t)
        (setq keyfreq--fast-dirty-count (1+ keyfreq--fast-dirty-count)))
      (when (and keyfreq-record-keys keys (> invocations 0))
        (push (list mode command keys invocations) keyfreq--fast-key-journal)))))

(defun keyfreq--fast-flush-run ()
  "Move the current self-insert run into the dense rows."
  (when (> keyfreq--fast-run-invocations 0)
    (let ((mode keyfreq--fast-run-mode)
          (command keyfreq--fast-run-command)
          (key keyfreq--fast-run-key)
          (chars keyfreq--fast-run-chars)
          (invocations keyfreq--fast-run-invocations))
      (setq keyfreq--fast-run-invocations 0)
      (keyfreq--fast-account mode command invocations
                             (* chars invocations) key))))

(defun keyfreq--describe-keys (keys)
  "Return a printable description of KEYS, or nil when it has no name.

`key-description' signals on events it does not understand (a float event
from a toolkit, for example).  The recorder must not let such an event
take the whole flush down, so callers skip the key instead of the key
press or the command count."
  (let* ((sequence (cond ((vectorp keys) keys)
                         ((stringp keys) keys)
                         (t (vector keys))))
         (description (ignore-errors (key-description sequence))))
    (and description
         (not (string-empty-p description))
         description)))

(defun keyfreq--fast-flush ()
  "Materialise the dense rows and the key journal into the public tables.
Idempotent: both stores are empty afterwards, so a second call adds
nothing.  This is the only place where a key becomes a string.

The journal is emptied before anything is written, and every description
is built before the first counter is touched: an error halfway (an event
`key-description' refuses) must not leave half an entry in the table and
the other half in the journal, where the next flush would add it twice."
  (when (keyfreq--fast-enabled-p)
    (keyfreq--fast-flush-run)
    (let ((journal keyfreq--fast-key-journal))
      (let ((described nil))
        (dolist (entry journal)
          (let* ((mode (nth 0 entry))
                 (command (nth 1 entry))
                 (keys (nth 2 entry))
                 (invocations (nth 3 entry))
                 (description (keyfreq--describe-keys keys)))
            (when description
              (push (cons (list mode command description) invocations)
                    described))))
        ;; Nothing is committed before every description exists, and the
        ;; journal is only dropped once it does: an error here leaves the
        ;; presses waiting for the next flush, never counted twice.
        (setq keyfreq--fast-key-journal nil)
        (dolist (entry described)
          (let ((key (car entry))
                (invocations (cdr entry)))
            (puthash key (+ (gethash key keyfreq-key-table 0) invocations)
                     keyfreq-key-table)))))
    (dotimes (mode-id keyfreq--fast-mode-count)
      (when (aref keyfreq--fast-dirty mode-id)
        (let* ((mode (aref keyfreq--fast-modes mode-id))
               (row (aref keyfreq--fast-rows mode-id))
               (inv (car row))
               (chr (cdr row))
               (limit (aref keyfreq--fast-highest mode-id)))
          (dotimes (command-id limit)
            (let ((calls (aref inv command-id))
                  (chars (aref chr command-id))
                  (key (cons mode (aref keyfreq--fast-commands command-id))))
              (when (> calls 0)
                (puthash key (+ (gethash key keyfreq-table 0) calls)
                         keyfreq-table))
              (when (> chars 0)
                (puthash key (+ (gethash key keyfreq-char-table 0) chars)
                         keyfreq-char-table))
              ;; Only the prefix below the bound can be non-zero, so it
              ;; is cleared as it is read, never the whole row.
              (aset inv command-id 0)
              (aset chr command-id 0)))
          (aset keyfreq--fast-highest mode-id 0)
          (aset keyfreq--fast-dirty mode-id nil)
          (setq keyfreq--fast-dirty-count (1- keyfreq--fast-dirty-count)))))))

(defun keyfreq--fast-reset ()
  "Drop every fast-path counter and id, without touching the files."
  (setq keyfreq--fast-command-ids (make-hash-table :test 'eq)
        keyfreq--fast-mode-ids (make-hash-table :test 'eq)
        keyfreq--fast-commands (make-vector 256 nil)
        keyfreq--fast-modes (make-vector 32 nil)
        keyfreq--fast-rows (make-vector 32 nil)
        keyfreq--fast-dirty (make-vector 32 nil)
        keyfreq--fast-dirty-count 0
        keyfreq--fast-highest (make-vector 32 0)
        keyfreq--fast-command-count 0
        keyfreq--fast-mode-count 0
        keyfreq--fast-capacity 256
        keyfreq--fast-run-mode nil
        keyfreq--fast-run-command nil
        keyfreq--fast-run-key nil
        keyfreq--fast-run-chars 1
        keyfreq--fast-run-invocations 0
        keyfreq--fast-key-journal nil)
  (clrhash keyfreq-char-table))

(defun keyfreq--self-insert-command-p (command)
  "Non-nil when COMMAND inserts the character that triggered it.

`self-insert-command' is remapped in many modes: org buffers run
`org-self-insert-command', and other packages follow the same naming
convention.  The plain name is matched as well as the suffix: a
suffix test alone rejects `self-insert-command' itself, and every
character typed through it would then stop being counted."
  (and (symbolp command)
       (let ((name (symbol-name command)))
         (or (string= name "self-insert-command")
             (string-suffix-p "-self-insert-command" name)))))

(defun keyfreq--fast-pre-command-hook ()
  "Count the command in `real-last-command' with the fast path."
  (let* ((command real-last-command)
         (mode (or keyfreq--last-mode major-mode))
         (keys keyfreq--last-keys)
         (prefix keyfreq--last-prefix))
    (when (and command (symbolp command) mode)
      (let ((chars (if (keyfreq--self-insert-command-p command)
                       (if prefix (max 0 (prefix-numeric-value prefix)) 1)
                     0)))
        (if (and (keyfreq--self-insert-command-p command)
                 (integerp keys)
                 (> keyfreq--fast-run-invocations 0)
                 (eq mode keyfreq--fast-run-mode)
                 (eq command keyfreq--fast-run-command)
                 (eq keys keyfreq--fast-run-key)
                 (= chars keyfreq--fast-run-chars))
            (setq keyfreq--fast-run-invocations
                  (1+ keyfreq--fast-run-invocations))
          (keyfreq--fast-flush-run)
          (setq keyfreq--fast-run-mode mode
                keyfreq--fast-run-command command
                keyfreq--fast-run-key keys
                keyfreq--fast-run-chars chars
                keyfreq--fast-run-invocations 1))))
    ;; The command counted above is the one that just ran, so remember
    ;; this invocation's mode, keys and prefix for the next hook.
    (setq keyfreq--last-mode major-mode
          keyfreq--last-keys (keyfreq--fast-raw-keys)
          keyfreq--last-prefix current-prefix-arg)))


(defun keyfreq--add-key (mode command keys)
  "Add one (MODE COMMAND KEYS) event to `keyfreq-key-table'."
  (when keyfreq-record-keys
    (let ((key (list mode command keys)))
      (puthash key (1+ (gethash key keyfreq-key-table 0)) keyfreq-key-table))))

(defun keyfreq--record-prompt (value)
  "Count VALUE, an event read outside the command loop, then return it.

Used as `:filter-return' advice on the functions that read single events,
so that the keys of `y-or-n-p' and `query-replace' are not lost."
  (when (and keyfreq-record-keys
             keyfreq-record-prompts
             (or (integerp value)
                 (and (vectorp value) (> (length value) 0))
                 (and (consp value) (integerp (car value)))))
    (let ((keys (keyfreq--describe-keys value)))
      (when keys
        (keyfreq--count-command major-mode keyfreq-prompt-command)
        (keyfreq--add-key major-mode keyfreq-prompt-command keys))))
  value)

(defun keyfreq--prompt-functions ()
  "Return the read functions to advise for prompt keys.

`read-event' and `read-char' are primitives, so one event goes through
exactly one of them.  `read-key' is a primitive in newer Emacsen and has
to be advised on its own; in older ones it is Lisp that reads through
`read-event', so advising it too would count the same event twice -- once
for the inner `read-event' and once for `read-key' itself."
  (if (and (fboundp 'read-key)
           (ignore-errors (subrp (symbol-function 'read-key))))
      '(read-event read-char read-key)
    '(read-event read-char)))

(defun keyfreq--enable-prompt-advice ()
  "Start recording the keys that prompts read directly."
  (unless keyfreq--prompt-advised
    (let ((functions (keyfreq--prompt-functions)))
      (dolist (function functions)
        (advice-add function :filter-return #'keyfreq--record-prompt))
      (setq keyfreq--prompt-advised functions))))

(defun keyfreq--disable-prompt-advice ()
  "Stop recording the keys that prompts read directly."
  (when keyfreq--prompt-advised
    (dolist (function keyfreq--prompt-advised)
      (ignore-errors (advice-remove function #'keyfreq--record-prompt)))
    (setq keyfreq--prompt-advised nil)))

(defun keyfreq-pre-command-hook ()
  "Record command execution in `keyfreq-table' hash.

Also counts the key sequence that invoked the command when
`keyfreq-record-keys' is non-nil."
  (if (keyfreq--fast-enabled-p)
      (keyfreq--fast-pre-command-hook)
    (keyfreq--legacy-pre-command-hook)))

(defun keyfreq--legacy-pre-command-hook ()
  "The historical per-command hash path, used when the fast path is off."
  (keyfreq--record-keys)
  (if keyfreq-record-keys
      (setq keyfreq--last-keys
            (ignore-errors
              (mapconcat #'single-key-description (this-command-keys) " ")))
    ;; Do not keep a key from before the option was turned off: the first
    ;; command after turning it back on would otherwise be paired with it.
    (setq keyfreq--last-keys nil))
  (let ((command real-last-command))
    (when (and command (symbolp command))
      (unless (keyfreq-match-p command)
        (keyfreq--count-command (or keyfreq--last-mode major-mode)
                                command))))
  ;; The command that is about to run belongs to the buffer as it is now,
  ;; so this is the mode it must be counted against -- even when it goes
  ;; on to switch buffers.
  (setq keyfreq--last-mode major-mode))

;;; ------------------------------------------------------------------
;;; Recorded keys
;;; ------------------------------------------------------------------

(defun keyfreq--key-file ()
  "Return the file holding the recorded keys."
  (or keyfreq-key-file (concat keyfreq-file ".keys")))

(defun keyfreq--key-entry-p (key)
  "Return non-nil when KEY looks like a recorded (MODE COMMAND KEYS) entry."
  (and (consp key)
       (null (nthcdr 3 key))
       (symbolp (nth 0 key))
       (symbolp (nth 1 key))
       (stringp (nth 2 key))))

(defun keyfreq--record-keys ()
  "Count the key sequence of the command recorded by this invocation.

`real-last-command' is the command that just ran, and
`keyfreq--last-keys' holds the keys that invoked it, so the two stay
aligned exactly like the command counter they accompany."
  (when (and keyfreq-record-keys
             keyfreq--last-keys
             (symbolp real-last-command)
             (not (string-empty-p keyfreq--last-keys)))
    (keyfreq--add-key (or keyfreq--last-mode major-mode)
                      real-last-command keyfreq--last-keys)))

(defun keyfreq--file-size (file)
  "Return FILE's size in bytes, or nil when it is absent or unreadable.

`file-attribute-size' returns nil when the file disappears between the
existence test and the attribute read, which happens whenever another
Emacs compacts the log we are inspecting.  Callers treat nil as “no
answer”, never as zero: zero means an empty file, nil means the question
cannot be answered right now."
  (let ((attributes (file-attributes file)))
    (and attributes
         (not (eq t (car attributes)))
         (file-attribute-size attributes))))

(defun keyfreq--merge-archive-file (pending file)
  "Merge PENDING into archive FILE, rewriting it when it cannot be patched.

A file that cannot be patched in place is backed up and rewritten, or
every later save would fail on it.  The readable entries are salvaged,
so a truncated archive loses at most what could not be read, and the
backup keeps that too."
  (if (let ((size (keyfreq--file-size file)))
        (and size (> size 0)))
      (condition-case err
          (keyfreq--merge-in-place pending file)
        (error
         (message "keyfreq: cannot merge into %s (%s); rewriting it"
                  file (error-message-string err))
         (ignore-errors (keyfreq--backup-file file))
         (let ((merged (copy-hash-table pending)))
           (keyfreq--add-counts
            merged (car (keyfreq--read-counts file)))
           (keyfreq--write-table merged file))))
    (keyfreq--write-table pending file)))

(defun keyfreq--recorded-keys ()
  "Return a table mapping (MODE COMMAND) to an alist of (KEYS . COUNT).

Both halves are included: the compacted `<keyfreq-file>.keys' snapshot
and the presses still waiting in `keyfreq-key-table' for the next
compaction.  Reading the snapshot alone hides everything typed since
the last compaction, which is most of what the graph is asked to show."
  (let ((table (make-hash-table :test 'equal)))
    (maphash
     (lambda (key count)
       (when (keyfreq--key-entry-p key)
         (let* ((pair (list (nth 0 key) (nth 1 key)))
                (cell (gethash pair table)))
           (puthash pair (cons (cons (nth 2 key) count) cell) table))))
     (keyfreq--key-table-entries))
    table))

(defun keyfreq--key-table-entries ()
  "Return a table mapping (MODE COMMAND KEYS) to a number of presses.

Same shape as a key archive, so the all-time view and a period view can
be read by the same code.  The .keys file only holds what compaction has
folded in; `keyfreq-key-table' holds the presses after that point."
  (let ((table (make-hash-table :test 'equal))
        (entries (keyfreq--read-file-entries (keyfreq--key-file))))
    (when entries
      (maphash (lambda (key count)
                 (when (keyfreq--key-entry-p key)
                   (puthash key (+ (gethash key table 0) count) table)))
               entries))
    (maphash (lambda (key count)
               (puthash key (+ (gethash key table 0) count) table))
             keyfreq-key-table)
    table))

(defun keyfreq-groups-major-modes (table)
  "Group major modes in TABLE by command.
Return a hash table where each entry has COMMAND as key and
COUNTER as value."
  (let ((new-table (make-hash-table :test 'equal :size 128)))
    (maphash (lambda (k v)
               (puthash (cdr k) (+ (gethash (cdr k) new-table 0) v) new-table))
             table)
    new-table))


(defun keyfreq-filter-major-mode (table mode)
  "Return TABLE with only the entries of major MODE.

The result maps each COMMAND of MODE to its counter, so a caller can
read one mode as if it were the whole table."
  (let ((new-table (make-hash-table :test 'equal :size 128)))
    (maphash (lambda (k v)
               (when (eq (car k) mode)
                 (puthash (cdr k) (+ (gethash (cdr k) new-table 0) v) new-table)))
             table)
    new-table))


(defun keyfreq-used-major-modes (table)
  "Return the major modes that appear in TABLE.

TABLE maps (MODE . COMMAND) to a count; the modes are returned in the
order they were first seen."
  (let ((seen (make-hash-table :test 'eq))
        (modes nil))
    (maphash (lambda (k _v)
               (unless (gethash (car k) seen)
                 (puthash (car k) t seen)
                 (push (car k) modes)))
             table)
    modes))


(defun keyfreq-list (table &optional reverse limit)
  "Return the totals of TABLE as (TOTAL . ((COMMAND . COUNT) ...)).

TOTAL is the sum of every counter in TABLE.  If REVERSE is nil, sort the
pairs starting from the most used command; if it is `no-sort' the list is
not sorted; if it is non-nil and not `no-sort', sort it from the least
used commands.  If LIMIT is a positive number, only commands which were
used more than LIMIT times are added.  If it is a negative number, only
commands which were used less than -LIMIT times are added."

  (when (eq table keyfreq-table)
    (keyfreq--fast-flush))
  (let (l (sum 0))
    (maphash
     (cond
      ((or (not (numberp limit)) (= limit 0))
       (lambda (k v) (setq l (cons (cons k v) l) sum (+ sum v))))
      ((= limit -1) (lambda (_k v) (setq sum (+ sum v))))
      ((< limit 0)
       (setq limit (- limit))
       (lambda (k v) (setq sum (+ sum v))
         (if (< v limit) (setq l (cons (cons k v) l)))))
      (t
       (lambda (k v) (setq sum (+ sum v))
         (if (> v limit) (setq l (cons (cons k v) l))))))
     table)
    (cons sum
          (cond
           ((equal reverse 'no-sort) l)
           (reverse (sort l (lambda (a b) (< (cdr a) (cdr b)))))
           (t       (sort l (lambda (a b) (> (cdr a) (cdr b)))))))))


(defun keyfreq--command-name (command)
  "Return COMMAND's name, whatever kind of key it is."
  (if (symbolp command) (symbol-name command) (format "%S" command)))

(defun keyfreq-format-list (list &optional func)
  "Return formatted string with command usage statistics.

The LIST is the `keyfreq-table' converted to a list using the `keyfreq-list'.

If FUNC is nil each line contains number of times command was
called and the command; if it is t percentage usage is added in
the middle; if it is \='raw each line will contain number an
command separated by single line (with no formatting) otherwise
FUNC must be a function returning a string which will be called
for each entry with three arguments: number of times command was
called, percentage usage and the command."
  (let* ((sum (car list))
         (percent (lambda (count)
                    (if (zerop sum) 0 (/ (* 1e2 count) sum)))))
    (mapconcat
     (cond
      ((not func) (lambda (e) (format "%7d  %s\n" (cdr e) (car e))))
      ((equal func t)
       ;; Only the aligned form needs the widest name, so only that
       ;; branch pays for walking the list a second time.
       (let ((max-len
              (cl-reduce (lambda (a b)
                           (max a (length (keyfreq--command-name (car b)))))
                         (cdr list)
                         :initial-value 0)))
         (lambda (e) (format (concat "%7d  %6.2f%%  %- "
                                     (format "%d" max-len)
                                     "s %s\n")
                             (cdr e) (funcall percent (cdr e)) (car e)
                             (ignore-errors (keyfreq-where-is (car e)))))))
      ((equal func 'raw) (lambda (e) (format "%d %s\n" (cdr e) (car e))))
      (t (lambda (e) (funcall func (cdr e) (funcall percent (cdr e))
                              (car e)))))
     (cdr list) "")))

(defun keyfreq-where-is (command &optional keymaps)
  "Return the keys COMMAND is bound to, as a comma separated string.

KEYMAPS defaults to the global keymap.  To also see a mode's own
bindings pass its keymap, e.g.

  (keyfreq-where-is \\='org-return (keyfreq--mode-keymap \\='org-mode))

Since Emacs 30 `where-is-internal' takes (DEFINITION KEYMAP FIRSTONLY
NOINDIRECT); a non-nil KEYMAP means `search this keymap and the global
keymap'."
  (let ((texts nil))
    (dolist (sequence (where-is-internal command (or keymaps (list global-map))))
      (let ((text (keyfreq--describe-keys sequence)))
        (when text (push text texts))))
    (mapconcat #'identity (nreverse texts) ", ")))

(defun keyfreq--mode-keymap (mode)
  "Return MODE's own keymap when it follows the `<mode>-map' convention.

Major modes bind most of their commands in their own keymap rather than
in `global-map'; resolving against `global-map' alone silently drops them
-- for `org-mode' that was 42% of all key presses -- so the report resolves
each command in its mode's keymap and falls back to `global-map' when the
mode has none."
  (let ((symbol (intern (concat (symbol-name mode) "-map"))))
    (and (boundp symbol)
         (keymapp (symbol-value symbol))
         (symbol-value symbol))))

(defun keyfreq--mode-keymaps (mode)
  "Return the list of keymaps to resolve COMMANDs of MODE against.

The list form of `keyfreq--mode-keymap': a mode's own keymap, or
`global-map' alone when MODE is nil or has no keymap.  The report uses
`keyfreq--mode-keymap' directly; this exists for callers that want a
list they can pass straight to `keyfreq--where-is-string'."
  (if mode
      (let ((map (keyfreq--mode-keymap mode)))
        (if map (list map) (list global-map)))
    (list global-map)))

(defun keyfreq-show (&optional major-mode-symbol)
  "Show command usage statistics in `keyfreq-buffer'.

If MAJOR-MODE-SYMBOL is given, the function shows the statistics
for that particular major mode only.

With a universal argument, the major-mode of the current buffer
is used as MAJOR-MODE-SYMBOL argument."
  (interactive (list (cond (current-prefix-arg major-mode)
                           (t nil))))

  (keyfreq--fast-flush)
  (let ((table (copy-hash-table keyfreq-table)))
    ;; Merge with the values in `keyfreq-file'
    (keyfreq-table-load table)

    (let* ((list (keyfreq-list
                  (cond
                   (major-mode-symbol (keyfreq-filter-major-mode table major-mode-symbol))
                   (t (keyfreq-groups-major-modes table)))))
           (formatted-list (keyfreq-format-list list t)))

      ;; Display the table
      (display-message-or-buffer (concat (if major-mode-symbol
                                             (concat "For " (symbol-name major-mode-symbol))
                                           (concat "For all major modes"))
                                         ":\n\n"
                                         formatted-list)
                                 keyfreq-buffer)
      )))


(defcustom keyfreq-html-history t
  "When non-nil, `keyfreq-html-v2' also offers one period per year and month.

They come from the archives under `keyfreq-daily-directory', not from
version control: each period is what that year or that month added, not
the whole picture as it stood at its end.  The periods are disjoint and
add up to All time.  A year appears once its months have been folded
into a year archive, and those months stop being offered.

Nothing outside the keyfreq data files is consulted.  Set this to nil to
keep only the Today / 7 days / 30 days / All time periods."
  :group 'keyfreq
  :type 'boolean)

(defvar keyfreq--load-coerced 0
  "How many counters a load had to turn into an integer.

A hand-edited or foreign file may hold `3.0' or `1e6'.  Such an entry is
kept and truncated instead of being dropped, and the loaders report how
many were repaired, so a float can never make a whole command vanish
without a word.")

(defun keyfreq--entry-count (entry)
  "Return ENTRY's integer count, or nil when ENTRY is not a counter.

ENTRY is a ((MODE . COMMAND) . COUNT) form.  A non-integer COUNT is
truncated and counted in `keyfreq--load-coerced'."
  (when (and (consp entry) (consp (car entry)) (numberp (cdr entry)))
    (if (integerp (cdr entry))
        (cdr entry)
      (setq keyfreq--load-coerced (1+ keyfreq--load-coerced))
      (truncate (cdr entry)))))

(defun keyfreq--read-log-entries (text)
  "Parse TEXT as a keyfreq log and return a hash of (MODE . COMMAND) -> count."
  (let ((table (make-hash-table :test 'equal)))
    (ignore-errors
      (with-temp-buffer
        (insert text)
        (goto-char (point-min))
        (let ((form (read (current-buffer))))
          (dolist (entry form)
            (let ((count (keyfreq--entry-count entry)))
              (when count
                (puthash (car entry) (+ (gethash (car entry) table 0) count)
                         table)))))))
    table))

(defun keyfreq--read-file-entries (file)
  "Parse FILE as a keyfreq log.

Lenient on purpose: a file that cannot be read as a whole keyfreq list
contributes nothing instead of signalling.  Callers that are about to
*destroy* a file must use `keyfreq--read-file-entries-strict' instead."
  (when (file-exists-p file)
    (keyfreq--read-log-entries
     (with-temp-buffer
       (let ((coding-system-for-read
              (or keyfreq-coding-system 'undecided)))
         (insert-file-contents file))
       (buffer-string)))))

(defun keyfreq--read-file-entries-strict (file)
  "Parse FILE as a keyfreq log, signalling when it is not one.

Same result as `keyfreq--read-file-entries' for a well-formed file, but
a truncated, empty or foreign file signals instead of quietly yielding an
empty table.  Compaction needs this: it deletes the files it has read."
  (unless (file-exists-p file)
    (error "No such file: %s" file))
  (with-temp-buffer
    (let ((coding-system-for-read (keyfreq--reading-coding-system)))
      (insert-file-contents file))
    (goto-char (point-min))
    (skip-chars-forward " \t\n\r")
    (unless (eq (char-after) ?\()
      (error "%s does not start with a list" file))
    (forward-char 1)
    (let ((table (make-hash-table :test 'equal)))
      (while (progn
               (skip-chars-forward " \t\n\r")
               (not (or (eobp) (eq (char-after) ?\)))))
        (let ((entry (read (current-buffer))))
          (let ((count (keyfreq--entry-count entry)))
            (when count
              (puthash (car entry) (+ (gethash (car entry) table 0) count)
                       table)))))
      (skip-chars-forward " \t\n\r")
      (unless (eq (char-after) ?\))
        (error "%s is not terminated by a closing parenthesis" file))
      table)))

(defun keyfreq--read-staged (file)
  "Return the entries of the staged archive FILE, copying it when broken.

Compaction gives up on the whole run when this signals, so the staged
files survive; the copy exists for the case where somebody empties the
staging directory by hand afterwards."
  (condition-case err
      (keyfreq--read-file-entries-strict file)
    (error
     (let ((backup (ignore-errors (keyfreq--backup-file file))))
       (message "keyfreq: %s cannot be read as a keyfreq log; kept a copy in %s"
                file (or backup "?")))
     (signal (car err) (cdr err)))))

(defun keyfreq--snapshot (period count keys)
  "Return a report snapshot for PERIOD.

COUNT maps (MODE . COMMAND) to a number of invocations and KEYS maps
each typed key to a number of presses.  Both belong to the same period,
so the heat map never has to borrow the key split of another one.
Either table may be nil; the accessors then return an empty one."
  (cons period (list :count (or count (make-hash-table :test 'equal))
                     :keys (or keys (make-hash-table :test 'equal)))))

(defun keyfreq--snapshot-count (snapshot)
  "Return the (MODE . COMMAND) table of SNAPSHOT, never nil."
  (plist-get (cdr snapshot) :count))

(defun keyfreq--snapshot-keys (snapshot)
  "Return the (MODE COMMAND KEYS) table of SNAPSHOT, never nil."
  (plist-get (cdr snapshot) :keys))

(defun keyfreq--history-payload (snapshots)
  "Return (PERIODS NAMES ROWS KEY-NAMES KEY-ROWS) describing SNAPSHOTS.

ROWS is a list of (PERIOD-INDEX MODE-INDEX COMMAND-INDEX COUNT), where
the indexes point into NAMES.  KEY-ROWS is the same for the recorded
keys: (PERIOD-INDEX MODE-INDEX COMMAND-INDEX KEY-INDEX COUNT), with the
key index pointing into KEY-NAMES.  A period without recorded keys
contributes no KEY-ROWS and the renderer falls back to the all-time
split."
  (let ((periods nil)
        (names nil)
        (index (make-hash-table :test 'equal))
        (rows nil)
        (key-names nil)
        (key-index (make-hash-table :test 'equal))
        (key-rows nil)
        (period 0))
    (dolist (snapshot snapshots)
      (push (car snapshot) periods)
      (maphash
       (lambda (key count)
         (when (and (consp key) (symbolp (cdr key)) (> count 0))
           (let ((mode-name (symbol-name (car key)))
                 (command-name (symbol-name (cdr key))))
             (dolist (name (list mode-name command-name))
               (unless (gethash name index)
                 (push name names)
                 (puthash name (1- (length names)) index)))
             (push (list period
                         (gethash mode-name index)
                         (gethash command-name index)
                         count)
                   rows))))
       (keyfreq--snapshot-count snapshot))
      (maphash
       (lambda (key count)
         (when (and (keyfreq--key-entry-p key) (> count 0))
           (let ((mode-name (symbol-name (nth 0 key)))
                 (command-name (symbol-name (nth 1 key)))
                 (key-name (nth 2 key)))
             (dolist (name (list mode-name command-name))
               (unless (gethash name index)
                 (push name names)
                 (puthash name (1- (length names)) index)))
             (unless (gethash key-name key-index)
               (push key-name key-names)
               (puthash key-name (1- (length key-names)) key-index))
             (push (list period
                         (gethash mode-name index)
                         (gethash command-name index)
                         (gethash key-name key-index)
                         count)
                   key-rows))))
       (keyfreq--snapshot-keys snapshot))
      (setq period (1+ period)))
    (list (nreverse periods) (nreverse names) (nreverse rows)
          (nreverse key-names) (nreverse key-rows))))

(defun keyfreq--json-history (periods names rows key-names key-rows)
  "Return `keyfreq--json-history-1' for PERIODS with markup characters escaped.

NAMES, ROWS, KEY-NAMES and KEY-ROWS are passed through unchanged; only
the angle brackets and ampersands that would end the script element are
rewritten as \\u escapes."
  (let ((json (keyfreq--json-history-1 periods names rows key-names key-rows)))
    (setq json (replace-regexp-in-string "<" "\\u003c" json t t))
    (setq json (replace-regexp-in-string ">" "\\u003e" json t t))
    (setq json (replace-regexp-in-string "&" "\\u0026" json t t))
    json))

(defun keyfreq--json-quoted (string)
  "Return STRING as a JSON string literal, quotes included.

`json-serialize' of a string is exactly `json-encode-string' without
loading json.el, and it is the one path Emacs 27 and later take."
  (if (fboundp 'json-serialize)
      (json-serialize string)
    (json-encode-string string)))

(defun keyfreq--json-history-1 (periods names rows key-names key-rows)
  "Serialise the history of PERIODS as a JSON object.

NAMES and ROWS hold the command counts; KEY-NAMES and KEY-ROWS hold the
per-period record of the keys that were actually pressed.  Angle brackets
and ampersands are escaped as \\u escapes so that the payload can be
embedded in a script element safely."
  (concat
   "{\"periods\":["
   (mapconcat #'keyfreq--json-quoted periods ",")
   "],\"names\":["
   (mapconcat #'keyfreq--json-quoted names ",")
   "],\"rows\":["
   (mapconcat (lambda (row)
                (concat "[" (mapconcat #'number-to-string row ",") "]"))
              rows ",")
   "],\"keyNames\":["
   (mapconcat #'keyfreq--json-quoted key-names ",")
   "],\"keyRows\":["
   (mapconcat (lambda (row)
                (concat "[" (mapconcat #'number-to-string row ",") "]"))
              key-rows ",")
   "]}"))

;;; ------------------------------------------------------------------
;;; Daily archives
;;; ------------------------------------------------------------------

(defvar keyfreq--rollup-dirty nil
  "Expanded name of a rollup file that must be rebuilt from the archives.

Storing the file rather than a flag keeps a failure from one rollup from
triggering a rebuild of a different one.")

(defun keyfreq--daily-dir ()
  "Return the directory holding the daily archives."
  (or keyfreq-daily-directory
      (expand-file-name
       "keyfreq-days"
       (file-name-directory (expand-file-name keyfreq-file)))))

(defun keyfreq--daily-baseline ()
  "Return the file holding the pre-archive totals."
  (expand-file-name ".baseline.log" (keyfreq--daily-dir)))

(defun keyfreq--daily-date (&optional days-ago)
  "Return the archive date for DAYS-AGO days before today, as YYYY-MM-DD.
The time is pinned to noon, so summer time cannot move the date."
  (let* ((now (decode-time))
         (time (encode-time 0 0 12 (- (nth 3 now) (or days-ago 0))
                            (nth 4 now) (nth 5 now))))
    (format-time-string "%Y-%m-%d" time)))

(defun keyfreq--daily-file (&optional days-ago)
  "Return the archive file for DAYS-AGO days before today."
  (expand-file-name (concat (keyfreq--daily-date days-ago) ".log")
                    (keyfreq--daily-dir)))

(defun keyfreq--month-date (&optional months-ago)
  "Return the archive month for MONTHS-AGO months before this one, as YYYY-MM.
The day is pinned to the 15th, so no month can be skipped or repeated."
  (let* ((now (decode-time))
         (time (encode-time 0 0 12 15 (- (nth 4 now) (or months-ago 0))
                            (nth 5 now))))
    (format-time-string "%Y-%m" time)))

(defun keyfreq--key-daily-file (&optional days-ago)
  "Return the recorded-keys archive for DAYS-AGO days before today.

It sits next to the counter archive of the same day, so a period reads
both halves of the same day from one directory, and the key split it
draws is the one that really belongs to that period."
  (expand-file-name (concat (keyfreq--daily-date days-ago) ".keys")
                    (keyfreq--daily-dir)))

(defun keyfreq--daily-ensure-baseline ()
  "Copy the rollup aside once, before the first daily archive is written."
  (let ((baseline (keyfreq--daily-baseline)))
    (unless (or (file-exists-p baseline)
                (not (file-exists-p keyfreq-file))
                (let ((size (keyfreq--file-size keyfreq-file)))
                  (and size (zerop size))))
      (make-directory (keyfreq--daily-dir) t)
      (copy-file keyfreq-file baseline t))))

(defun keyfreq--table-entries (table)
  "Return the entries of TABLE sorted by their printed key."
  (let ((entries nil))
    (maphash (lambda (key count) (push (cons key count) entries)) table)
    (sort entries
          (lambda (a b)
            (string< (prin1-to-string (car a)) (prin1-to-string (car b)))))))

(defun keyfreq--write-table (table file)
  "Write TABLE to FILE as a keyfreq log, replacing it."
  (make-directory (file-name-directory (expand-file-name file)) t)
  (let ((content
         (with-temp-buffer
           (insert "(")
           (dolist (entry (keyfreq--table-entries table))
             (insert (prin1-to-string entry) "\n"))
           (insert ")")
           (buffer-string))))
    (keyfreq--write-file content file
                         (keyfreq--writing-coding-system
                          (keyfreq--file-coding-system file)))))

(defun keyfreq--archive-day (pending)
  "Add the deltas in PENDING to today's archive."
  (make-directory (keyfreq--daily-dir) t)
  (keyfreq--daily-ensure-baseline)
  (keyfreq--merge-archive-file pending (keyfreq--daily-file)))

(defun keyfreq--archive-day-keys (pending)
  "Add the recorded-key deltas in PENDING to today's key archive.

There is no baseline to copy aside: `<keyfreq-file>.keys' already holds
the all-time total, and this file only adds the missing time axis."
  (make-directory (keyfreq--daily-dir) t)
  (keyfreq--merge-archive-file pending (keyfreq--key-daily-file)))

(defun keyfreq--recent-archives (days)
  "Return (COUNTERS . KEYS): two lists of DAYS per-day tables, today first.

Reading the archives once and summing them afterwards keeps the Today /
7 days / 30 days views from reading the same day files again and again."
  (let ((counters nil)
        (keys nil))
    (dotimes (i days)
      (push (let ((file (keyfreq--daily-file i)))
              (when (file-exists-p file)
                (keyfreq--read-file-entries file)))
            counters)
      (push (let ((file (keyfreq--key-daily-file i)))
              (when (file-exists-p file)
                (keyfreq--read-file-entries file)))
            keys))
    (cons (nreverse counters) (nreverse keys))))

(defun keyfreq--sum-archives (tables &optional keep)
  "Return the sum of TABLES, keeping only the keys KEEP accepts."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (one tables)
      (when one
        (maphash (lambda (key count)
                   (when (or (null keep) (funcall keep key))
                     (puthash key (+ (gethash key table 0) count) table)))
                 one)))
    table))

(defun keyfreq--range-table (days)
  "Return a table with the totals of the last DAYS daily archives."
  (keyfreq--sum-archives (car (keyfreq--recent-archives days))))

(defun keyfreq--range-key-table (days)
  "Return a table with the recorded keys of the last DAYS daily archives."
  (keyfreq--sum-archives (cdr (keyfreq--recent-archives days))
                         #'keyfreq--key-entry-p))

(defconst keyfreq--day-regexp "\\`[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\\."
  "Start of a file name holding one day of archives.")

(defconst keyfreq--month-regexp "\\`[0-9][0-9][0-9][0-9]-[0-9][0-9]\\."
  "Start of a file name holding one month of archives.")

(defconst keyfreq--archive-regexp
  "\\`[0-9][0-9][0-9][0-9]\\(-[0-9][0-9]\\(-[0-9][0-9]\\)?\\)?\\."
  "Start of a file name holding a year, a month or a day of archives.")

(defun keyfreq--dir-files (dir regexp)
  "Return the files of DIR matching REGEXP, oldest first."
  (when (file-directory-p dir)
    (sort (directory-files dir t regexp) #'string<)))

(defun keyfreq--daily-files ()
  "Return the daily counter archives, oldest first."
  (keyfreq--dir-files (keyfreq--daily-dir)
                      (concat keyfreq--day-regexp "log\\'")))

(defun keyfreq--archive-files ()
  "Return every counter archive, oldest first: years, months and days.

Sorting puts a fine archive before the coarse one that covers it --
2026-10-18.log, then 2026-10.log, then 2026.log -- so a period is only
complete once the last file of that period has been read."
  (keyfreq--dir-files (keyfreq--daily-dir)
                      (concat keyfreq--archive-regexp "log\\'")))

(defun keyfreq--archive-key-files ()
  "Return every recorded-key archive, oldest first: years, months and days."
  (keyfreq--dir-files (keyfreq--daily-dir)
                      (concat keyfreq--archive-regexp "keys\\'")))

(defun keyfreq--month-file (month)
  "Return the counter archive of MONTH, a YYYY-MM string."
  (expand-file-name (concat month ".log") (keyfreq--daily-dir)))

(defun keyfreq--month-key-file (month)
  "Return the recorded-key archive of MONTH, a YYYY-MM string."
  (expand-file-name (concat month ".keys") (keyfreq--daily-dir)))

(defun keyfreq--year-file (year)
  "Return the counter archive of YEAR, a YYYY string."
  (expand-file-name (concat year ".log") (keyfreq--daily-dir)))

(defun keyfreq--year-key-file (year)
  "Return the recorded-key archive of YEAR, a YYYY string."
  (expand-file-name (concat year ".keys") (keyfreq--daily-dir)))

(defun keyfreq--file-year (name)
  "Return the YYYY of NAME, or nil when it is not an archive.

Every archive falls in a year: a day and a month in the one they belong
to, and a year archive in its own."
  (when (string-match "\\`[0-9][0-9][0-9][0-9][-.]" name)
    (substring name 0 4)))


;;; ------------------------------------------------------------------
;;; Compaction
;;; ------------------------------------------------------------------

(defvar keyfreq--compact-attempt nil
  "Date of the last automatic compaction, as YYYY-MM-DD.

Compacting only ever has something to do once a day, so the date is
enough to keep a save from looking through the archive directory every
time.")

(defun keyfreq--compact-dir (&optional tier)
  "Return the staging directory of TIER.

TIER is `year' for the months that are becoming a year, and anything
else (nil included) for the days that are becoming a month.  The two
tiers stage their files apart, because a month waiting to become a year
and a day waiting to become a month are both named after a month.

Compacting happens in two steps: the archives are moved here first, and
only then folded into the coarser one.  An interrupted run therefore
leaves every count in one place, never in both -- which would have to be
counted twice -- and never in neither."
  (expand-file-name (if (eq tier 'year) "year" "day")
                    (expand-file-name ".compact" (keyfreq--daily-dir))))

(defun keyfreq--compact-commit (extension target &optional tier keep)
  "Fold the staged EXTENSION archives into the next coarser archive.

TIER is `year' to fold months into their year, anything else to fold
days into their month.  TARGET is called with the period -- a YYYY year
or a YYYY-MM month -- and returns the archive to write.  KEEP, when
given, filters the entries carried over.

The archive is written from the staging area alone -- the archive it
replaces has been moved there too -- so writing it again writes the same
counts again instead of adding them up a second time.  That is what makes
an interrupted run safe to finish: repeating this converges on the same
numbers.  Return the number of archives written.

A staged file that cannot be read as a keyfreq log aborts the run before
anything is deleted, so a damaged archive is never thrown away unread.
It stays in the staging area for the next run, with a copy kept aside."
  (let* ((year (eq tier 'year))
         (stage (keyfreq--compact-dir tier))
         (regexp (concat (if year keyfreq--month-regexp keyfreq--day-regexp)
                         extension "\\'"))
         (width (if year 4 7))
         (groups nil)
         (written 0))
    (dolist (file (keyfreq--dir-files stage regexp))
      (let* ((period (substring (file-name-nondirectory file) 0 width))
             (cell (assoc period groups)))
        (if cell
            (push file (cdr cell))
          (push (cons period (list file)) groups))))
    (dolist (group groups)
      (let* ((period (car group))
             (old (expand-file-name (concat period ".old." extension) stage))
             (table (make-hash-table :test 'equal)))
        (when (file-exists-p old)
          (maphash (lambda (key count)
                     (puthash key (+ count (gethash key table 0)) table))
                   (keyfreq--read-staged old)))
        (dolist (file (cdr group))
          (maphash (lambda (key count)
                     (when (or (null keep) (funcall keep key))
                       (puthash key (+ count (gethash key table 0)) table)))
                   (keyfreq--read-staged file)))
        (when (> (hash-table-count table) 0)
          (keyfreq--write-table table (funcall target period))
          (setq written (1+ written)))
        ;; the coarser archive holds them now, so the fine ones can go
        (dolist (file (cdr group))
          (delete-file file))
        (when (file-exists-p old)
          (delete-file old))))
    written))

(defun keyfreq--compact-finish ()
  "Fold whatever an interrupted run left staged into the coarser archives.

Return (MONTHS KEY-MONTHS YEARS KEY-YEARS): how many counter and key
month archives, then year archives, were written.  All zero when nothing
was pending.  Harmless to call at any time, and safe to repeat."
  (let ((months 0)
        (keys 0)
        (years 0)
        (year-keys 0))
    (dolist (tier '(nil year))
      (let ((stage (keyfreq--compact-dir tier)))
        (when (file-directory-p stage)
          (if tier
              (setq years (keyfreq--compact-commit "log" #'keyfreq--year-file tier)
                    year-keys (keyfreq--compact-commit
                               "keys" #'keyfreq--year-key-file
                               tier #'keyfreq--key-entry-p))
            (setq months (keyfreq--compact-commit "log" #'keyfreq--month-file)
                  keys (keyfreq--compact-commit
                        "keys" #'keyfreq--month-key-file nil
                        #'keyfreq--key-entry-p)))
          ;; it is empty now; if it is not, the next run looks again
          (ignore-errors (delete-directory stage)))))
    ;; the parent goes too, once both tiers are done
    (ignore-errors (delete-directory (expand-file-name ".compact"
                                                       (keyfreq--daily-dir))))
    (list months keys years year-keys)))

(defun keyfreq--compact-move (extension cutoff &optional tier)
  "Move the EXTENSION archives older than CUTOFF into the staging area.

TIER is `year' to move month archives that are becoming a year, anything
else to move day archives that are becoming a month.  CUTOFF is the
oldest date that stays at this resolution: a YYYY-MM month for the year
tier, a YYYY-MM-DD date otherwise.  Return the number moved."
  (let* ((year (eq tier 'year))
         (stage (keyfreq--compact-dir tier))
         (regexp (concat (if year keyfreq--month-regexp keyfreq--day-regexp)
                         extension "\\'"))
         (width (if year 4 7))
         (periods nil)
         (moved 0))
    (dolist (file (keyfreq--dir-files (keyfreq--daily-dir) regexp))
      (let ((name (file-name-base file)))
        (when (string< name (substring cutoff 0 (length name)))
          (let ((period (substring name 0 width)))
            (make-directory stage t)
            (rename-file file
                         (expand-file-name (file-name-nondirectory file) stage)
                         t)
            (unless (member period periods)
              (push period periods))
            (setq moved (1+ moved))))))
    ;; The coarser archive these belong to travels with them, so the
    ;; commit can write both halves back as one.
    (dolist (period periods)
      (let ((current (funcall (if (equal extension "keys")
                                  (if year #'keyfreq--year-key-file
                                    #'keyfreq--month-key-file)
                                (if year #'keyfreq--year-file
                                  #'keyfreq--month-file))
                              period)))
        (when (file-exists-p current)
          (make-directory stage t)
          (rename-file current
                       (expand-file-name (concat period ".old." extension) stage)
                       t))))
    moved))

(defun keyfreq--compact-locked (days months)
  "Fold days older than DAYS days into months, months older than MONTHS into years.

Either threshold may be nil, which skips that step.  The caller holds
the lock.  Return (DAYS-MOVED MONTHS-WRITTEN YEARS-WRITTEN), each
counting what an interrupted run had left behind."
  (if (not (file-directory-p (keyfreq--daily-dir)))
      (list 0 0 0)
    (let ((moved 0)
          (written 0)
          (folded 0))
      (cl-destructuring-bind (months-written _keys years-written _year-keys)
          (keyfreq--compact-finish)
        (setq written (+ written months-written)
              folded (+ folded years-written)))
      ;; Days become months first: the year step can only fold the month
      ;; archives once they exist.
      (when days
        (setq moved (keyfreq--compact-move
                     "log" (keyfreq--daily-date (1- days))))
        (keyfreq--compact-move "keys" (keyfreq--daily-date (1- days)))
        (cl-destructuring-bind (months-written _keys years-written _year-keys)
            (keyfreq--compact-finish)
          (setq written (+ written months-written)
                folded (+ folded years-written))))
      (when months
        (keyfreq--compact-move "log" (keyfreq--month-date (1- months)) 'year)
        (keyfreq--compact-move "keys" (keyfreq--month-date (1- months)) 'year)
        (cl-destructuring-bind (months-written _keys years-written _year-keys)
            (keyfreq--compact-finish)
          (setq written (+ written months-written)
                folded (+ folded years-written))))
      (list moved written folded))))

(defun keyfreq--compact-days (days)
  "Return DAYS as a retention `keyfreq-compact-archives' can use."
  (let ((number (and days (max 0 (truncate days)))))
    (cond
     ((null number)
      (user-error "Set `keyfreq-daily-retention', or pass a number of days"))
     ((< number 30)
      (user-error "Refusing to keep only %d days: the Last 30 days view reads day archives"
                  number))
     (t number))))

(defun keyfreq-compact-archives (&optional days months)
  "Fold old archives into coarser ones: days into months, months into years.

DAYS defaults to `keyfreq-daily-retention' and MONTHS to
`keyfreq-monthly-retention'; either may be nil, which skips that step.
Interactively a prefix argument overrides DAYS, and when the option is
nil the number is asked for.  DAYS has to be at least 30, because the
Last 30 days view reads day archives and a smaller value would take away
the files it needs.

Nothing is counted twice and nothing is lost: a coarser archive holds
exactly what the finer ones it replaced held, and `keyfreq-html-v2' and
`keyfreq-rebuild-rollup' read all three kinds alike.  What changes is the
resolution of the older end of the history, and the number of files.

Setting `keyfreq-daily-retention' or `keyfreq-monthly-retention' runs
this once a day on its own, while keyfreq saves."
  (interactive
   (list (or (and current-prefix-arg (prefix-numeric-value current-prefix-arg))
             keyfreq-daily-retention
             (read-number "Keep how many days of daily archives? " 90))
         keyfreq-monthly-retention))
  (let ((days (and days (keyfreq--compact-days days))))
    (keyfreq--with-file-lock
     (lambda ()
       (let* ((result (keyfreq--compact-locked days months))
              (moved (nth 0 result))
              (written (nth 1 result))
              (folded (nth 2 result)))
         (cond
          ((and (zerop moved) (zerop written) (zerop folded))
           (message "keyfreq: nothing to compact"))
          ((zerop moved)
           (message "keyfreq: recovered %d month and %d year archives"
                    written folded))
          (t
           (message "keyfreq: folded %d day archives into %d month and %d year archives"
                    moved written folded))))))))

(defun keyfreq--period-files (files key)
  "Return (PERIOD . FILES) for FILES, grouped by KEY, oldest first.

KEY is called with a file name and returns the period the file belongs
to, or nil for one that belongs to none.  A year archive belongs to its
year, a month archive to its month and its year, and a day archive to
its day, its month and its year."
  (let ((groups nil))
    (dolist (file files)
      (let ((period (funcall key (file-name-nondirectory file))))
        (when period
          (let ((cell (assoc period groups)))
            (if cell
                (push file (cdr cell))
              (push (cons period (list file)) groups))))))
    (nreverse (mapcar (lambda (group)
                        (cons (car group) (nreverse (cdr group))))
                      groups))))

(defun keyfreq--period-table (files &optional extra)
  "Return the sum of the archives in FILES, plus EXTRA."
  (let ((table (make-hash-table :test 'equal)))
    (when extra
      (maphash (lambda (key count)
                 (puthash key (+ count (gethash key table 0)) table))
               extra))
    (dolist (file files)
      (maphash (lambda (key count)
                 (puthash key (+ count (gethash key table 0)) table))
               (keyfreq--read-file-entries file)))
    table))

(defun keyfreq-rebuild-rollup ()
  "Rebuild `keyfreq-file' from the baseline plus every daily archive."
  (interactive)
  (keyfreq--with-file-lock #'keyfreq--rebuild-rollup-locked))

(defun keyfreq--rebuild-rollup-locked ()
  "Rebuild `keyfreq-file' while its lock is held."
  (let ((dir (keyfreq--daily-dir)))
    (unless (file-directory-p dir)
      (user-error "No daily archives in %s" dir))
    ;; A compaction that was interrupted has left day archives in its
    ;; staging area; finishing it first keeps them in the rebuild.
    (keyfreq--compact-finish)
    (let ((table (make-hash-table :test 'equal))
          (files (keyfreq--archive-files)))
      (let ((baseline (keyfreq--daily-baseline)))
        (when (file-exists-p baseline)
          (maphash (lambda (key count)
                     (puthash key (+ (gethash key table 0) count) table))
                   (keyfreq--read-file-entries baseline))))
      (dolist (file files)
        (maphash (lambda (key count)
                   (puthash key (+ (gethash key table 0) count) table))
                 (keyfreq--read-file-entries file)))
      (keyfreq--write-table table keyfreq-file)
      (setq keyfreq--rollup-dirty nil)
      (message "keyfreq: rebuilt %s from %d archives"
               (file-name-nondirectory keyfreq-file) (length files)))))

(defun keyfreq--archive-snapshots (file)
  "Return report snapshots for FILE: now first, then one per year, newest first.

Every snapshot holds the counts of its own period -- what that year
added -- so the periods are disjoint and add up to All time.  Months are
never offered on their own: a month is part of the year it falls in."
  (let ((years nil))
    (when (and keyfreq-html-history
               keyfreq-daily-archive
               (file-directory-p (keyfreq--daily-dir)))
      (let* ((baseline (and (file-exists-p (keyfreq--daily-baseline))
                            (keyfreq--read-file-entries
                             (keyfreq--daily-baseline))))
             (groups (keyfreq--period-files (keyfreq--archive-files)
                                            #'keyfreq--file-year))
             (key-groups (keyfreq--period-files (keyfreq--archive-key-files)
                                                #'keyfreq--file-year)))
        ;; Oldest first in, newest first out, so the menu walks back from
        ;; this year into the older ones.  A month is never offered on its
        ;; own: it is part of the year it falls in.
        (dolist (group groups)
          (let ((period (car group)))
            (push (keyfreq--snapshot
                   period
                   ;; the baseline predates every archive, so it belongs
                   ;; to the earliest year there is
                   (keyfreq--period-table (cdr group)
                                          (and (eq group (car groups))
                                               baseline))
                   (keyfreq--period-table (cdr (assoc period key-groups))))
                  years)))))
    (if (file-exists-p file)
        (cons (keyfreq--snapshot "now"
                                 (keyfreq--read-file-entries file)
                                 (keyfreq--key-table-entries))
              years)
      years)))

(defun keyfreq--report-snapshots (file)
  "Return the report snapshots of FILE in menu order.

The order is all time, the ranges, then the years: the menu walks
forward from the widest window to the narrowest and then back into
history: `All time`, `Today`, `Last 7 days`, `Last 30 days`, this year,
and the older ones newest first.

Every snapshot carries both halves of its period: the command counts and
the keys that were actually pressed during it."
  (let ((ranges nil))
    (when (and keyfreq-daily-archive (file-directory-p (keyfreq--daily-dir)))
      (let* ((recent (keyfreq--recent-archives 30))
             (counters (car recent))
             (keys (cdr recent)))
        (dolist (spec '(("today" . 1) ("7d" . 7) ("30d" . 30)))
          (let ((table (keyfreq--sum-archives
                        (cl-subseq counters 0 (cdr spec)))))
            (when (> (hash-table-count table) 0)
              (push (keyfreq--snapshot
                     (car spec) table
                     (keyfreq--sum-archives
                      (cl-subseq keys 0 (cdr spec))
                      #'keyfreq--key-entry-p))
                    ranges))))))
    ;; `keyfreq--archive-snapshots' already leads with All time
    (let* ((rest (keyfreq--archive-snapshots file))
           (all (and rest (equal (car (car rest)) "now") (car rest))))
      (append (and all (list all))
              (nreverse ranges)
              (if all (cdr rest) rest)))))

(defun keyfreq--period-label (period)
  "Return the menu label for the report PERIOD."
  (cond ((equal period "now") "All time")
        ((equal period "today") "Today")
        ((equal period "7d") "Last 7 days")
        ((equal period "30d") "Last 30 days")
        (t period)))

;;; ------------------------------------------------------------------
;;; HTML report
;;; ------------------------------------------------------------------

(defvar keyfreq-html--last-temp-report nil
  "The temporary report written by the previous `keyfreq-html-v2' call.")

(defun keyfreq--html-escape (string)
  "Return STRING escaped for use as HTML text or in a quoted attribute."
  (let ((s (format "%s" string)))
    (setq s (replace-regexp-in-string "&" "&amp;" s t t))
    (setq s (replace-regexp-in-string "<" "&lt;" s t t))
    (setq s (replace-regexp-in-string ">" "&gt;" s t t))
    (setq s (replace-regexp-in-string "\"" "&quot;" s t t))
    s))

(defun keyfreq--html-number (number)
  "Return NUMBER as a string with thousands separators."
  (let ((s (number-to-string number)))
    (if (<= (length s) 3)
        s
      (let ((parts nil))
        (while (> (length s) 3)
          (push (substring s (- (length s) 3)) parts)
          (setq s (substring s 0 (- (length s) 3))))
        (push s parts)
        (mapconcat #'identity parts ",")))))

(defun keyfreq--html-id (string used)
  "Return a unique id for STRING that is safe in a URL fragment.
USED is a hash table of ids already handed out; it is updated."
  (let* ((base (replace-regexp-in-string "[^A-Za-z0-9_-]" "-" string))
         (base (if (string-match-p "\\`[A-Za-z_]" base)
                   base
                 (concat "x-" base)))
         (id base)
         (i 1))
    (while (gethash id used)
      (setq id (format "%s-%d" base (setq i (1+ i)))))
    (puthash id t used)
    id))

(defun keyfreq--html-asset-file (name)
  "Return the absolute path of the bundled asset NAME."
  (let ((file (expand-file-name name keyfreq-folder))
        (lib (locate-library "keyfreq")))
    (unless (file-exists-p file)
      (setq file (and lib (expand-file-name name (file-name-directory lib)))))
    (unless (and file (file-exists-p file))
      (error "Keyfreq: cannot find %s; customize `keyfreq-folder'" name))
    file))

(defun keyfreq--html-insert-asset (name)
  "Insert the contents of the bundled asset NAME at point.
Inlining turns the report into a single self-contained file."
  (insert
   (with-temp-buffer
     (let ((coding-system-for-read 'utf-8))
       (insert-file-contents (keyfreq--html-asset-file name)))
     (buffer-string))))

(defun keyfreq--html-modes (table)
  "Return an alist of (MAJOR-MODE . TOTAL) for TABLE, most used first."
  (let ((cells nil))
    (maphash (lambda (key count)
               (when (consp key)
                 (let ((cell (assoc (car key) cells)))
                   (if cell
                       (setcdr cell (+ (cdr cell) count))
                     (push (cons (car key) count) cells)))))
             table)
    (sort cells
          (lambda (a b)
            (if (= (cdr a) (cdr b))
                (string< (symbol-name (car a)) (symbol-name (car b)))
              (> (cdr a) (cdr b)))))))

(defun keyfreq--pseudo-binding-p (sequence)
  "Return non-nil when SEQUENCE is a menu-bar/tool-bar style binding.
Those are not keystrokes, and they add noise to the Shortcut column.
A single-event binding may arrive as a bare symbol (not a vector), so
describe it first instead of handing it to `key-description' raw."
  (let ((text (keyfreq--describe-keys sequence)))
    (and text
         (string-match-p
          "\\`<\\(menu-bar\\|tool-bar\\|tab-bar\\|mode-line\\|vertical-line\\|right-divider\\|bottom-divider\\|vertical-scroll-bar\\|horizontal-scroll-bar\\)>"
          text))))

(defun keyfreq--html-merge-recorded (recorded)
  "Merge RECORDED, keyed by (MODE COMMAND), into COMMAND -> alist."
  (let ((all (make-hash-table :test 'equal)))
    (maphash
     (lambda (pair alist)
       (let* ((command (nth 1 pair))
              (cell (gethash command all)))
         (dolist (entry alist)
           (let ((hit (assoc (car entry) cell)))
             (if hit
                 (setcdr hit (+ (cdr hit) (cdr entry)))
               (push (cons (car entry) (cdr entry)) cell))))
         (puthash command cell all)))
     recorded)
    all))

(defun keyfreq--html-keys-text (alist)
  "Return ALIST's key descriptions as text, most used first."
  (when alist
    (keyfreq--html-escape
     (mapconcat (lambda (pair) (car pair))
                (sort (copy-sequence alist)
                      (lambda (a b) (if (= (cdr a) (cdr b))
                                        (string< (car a) (car b))
                                      (> (cdr a) (cdr b)))))
                ", "))))

(defun keyfreq--html-keys-attr (alist)
  "Return a `data-keys' attribute describing ALIST, or nil."
  (when alist
    (format " data-keys=\"%s\""
            (keyfreq--html-escape
             (concat "["
                     (mapconcat
                      (lambda (pair)
                        (format "[%s,%d]"
                                (keyfreq--json-quoted (car pair))
                                (cdr pair)))
                      alist ",")
                     "]")))))

(defun keyfreq--html-printable (string)
  "Return STRING with every non-printing character replaced by ?.

`key-description' can emit raw bytes (for example for the pseudo key
ranges bound to `undefined'); those are not valid HTML text and cannot
be encoded as UTF-8."
  (replace-regexp-in-string "[^[:print:]]" "?" string))

(defvar keyfreq--keymap-index-cache nil
  "When non-nil, a hash of keymap to (COMMAND . SEQUENCES).

`where-is-internal' scans a whole keymap for one command, so resolving
every command of every mode in a report used to walk the same keymap
hundreds of times.  Building the reverse index once per keymap turns
that into one pass, but it must not outlive the report: the user can
rebind a key between two reports, so callers bind this to a fresh hash
for the duration of one rendering and leave it nil otherwise.")

(defun keyfreq--real-event-p (event)
  "Non-nil when EVENT names something a person can press.

macOS reports AppKit actions such as `ns-new-frame' as events; they are
not keystrokes, and `where-is-internal' leaves them out, so the reverse
index has to skip them too or the Shortcut column would disagree with
`C-h w'."
  (not (and (symbolp event)
            (string-prefix-p "ns-" (symbol-name event)))))

(defun keyfreq--keymap-index (keymap)
  "Return a hash of COMMAND to key sequences bound in KEYMAP itself.

Only KEYMAP is scanned; parents are added by `keyfreq--keymap-chain'."
  (or (and keyfreq--keymap-index-cache
           (gethash keymap keyfreq--keymap-index-cache))
      (let ((raw (make-hash-table :test 'eq))
            (table (make-hash-table :test 'eq)))
        (dolist (entry (accessible-keymaps keymap))
          (let ((prefix (car entry)))
            (map-keymap
             (lambda (event binding)
               (when (and (symbolp binding)
                          (not (eq binding 'undefined))
                          (not (eq event 'remap))
                          (keyfreq--real-event-p event))
                 (push (vconcat prefix (vector event))
                       (gethash binding raw))))
             (cdr entry))))
        (maphash (lambda (command sequences)
                   (puthash command (nreverse sequences) table))
                 raw)
        (when keyfreq--keymap-index-cache
          (puthash keymap table keyfreq--keymap-index-cache))
        table)))

(defun keyfreq--keymap-chain (keymap)
  "Return KEYMAP, its parents and `global-map', without repeats.

This is the order `where-is-internal' reports bindings in: the map
itself first, then the keymaps it inherits from.  `global-map' is not
always a parent, but `where-is-internal' still searches it."
  (let ((chain nil)
        (map keymap))
    (while (and map (not (memq map chain)))
      (setq chain (append chain (list map)))
      (setq map (and (keymapp map) (keymap-parent map))))
    (unless (memq global-map chain)
      (setq chain (append chain (list global-map))))
    chain))

(defun keyfreq--where-is-sequences (command keymap)
  "Return the key sequences that run COMMAND under KEYMAP.

KEYMAP nil means `global-map'.  A list of keymaps is handed to
`where-is-internal' unchanged, because a list means \"only these maps\"
to it, with no parents and no global fallback."
  (if (and keymap (not (keymapp keymap)))
      (where-is-internal command keymap)
    (let ((out nil)
          (seen (make-hash-table :test 'equal)))
      (dolist (map (keyfreq--keymap-chain (or keymap global-map)))
        (dolist (sequence (gethash command (keyfreq--keymap-index map)))
          (unless (gethash sequence seen)
            (puthash sequence t seen)
            (push sequence out))))
      (nreverse out))))

(defun keyfreq--where-is-string (command keymaps)
  "Return COMMAND's keys resolved in KEYMAPS, HTML-escaped.

Pseudo bindings (menu-bar, tool-bar, ...) and unprintable key ranges
are left out; the result is always valid UTF-8 text."
  (if (eq command 'undefined)
      ;; The key was unbound; that is a property of the keystroke, so it
      ;; belongs in the Shortcut column, not in place of the command name.
      "(unbound key)"
    (keyfreq--html-escape
     (let ((texts nil))
       (dolist (sequence (keyfreq--where-is-sequences command keymaps))
         (let ((text (keyfreq--describe-keys sequence)))
           (when (and text
                      (not (keyfreq--pseudo-binding-p sequence))
                      ;; a "80..255"-style range is a character class,
                      ;; not something one presses
                      (not (string-match-p "\\.\\." text)))
             (push (keyfreq--html-printable text) texts))))
       (mapconcat #'identity (nreverse texts) ", ")))))

(defun keyfreq--html-shortcut-index (table modes recorded)
  "Resolve every mode/command pair in TABLE to its keystrokes.

MODES is the value of `keyfreq--html-modes'.  RECORDED maps each
mode/command pair to the keys actually pressed, which wins over resolving
the command in the keymap.

Return (PER-MODE . UNION)."
  (let ((per-mode (make-hash-table :test 'eq))
        (all (make-hash-table :test 'eq))
        (global-cache (make-hash-table :test 'eq))
        (by-mode (make-hash-table :test 'eq)))
    ;; One pass groups the commands by major mode; scanning the whole
    ;; table once per mode made this quadratic in the number of modes.
    (maphash (lambda (key _count)
               (when (consp key)
                 (let ((cell (gethash (car key) by-mode)))
                   (if cell
                       (push (cdr key) cell)
                     (puthash (car key) (list (cdr key)) by-mode)))))
             table)
    (dolist (cell modes)
      (let* ((mode (car cell))
             (map (keyfreq--mode-keymap mode))
             (index (make-hash-table :test 'eq))
             (commands (gethash mode by-mode)))
        (dolist (command commands)
          (let ((text (or (keyfreq--html-keys-text
                           (gethash (list mode command) recorded))
                          (if map
                              (keyfreq--where-is-string command map)
                            (or (gethash command global-cache)
                                (puthash command
                                         (keyfreq--where-is-string command nil)
                                         global-cache))))))
            (puthash command text index)
            (when (not (string-empty-p text))
              (puthash command (append (gethash command all) (list text)) all))))
        (puthash mode index per-mode)))
    (maphash (lambda (command parts)
               (puthash command
                        (mapconcat #'identity
                                   (delete-dups
                                    (apply #'append
                                           (mapcar (lambda (s)
                                                     (split-string s ",\\s-*" t))
                                                   parts)))
                                   ", ")
                        all))
             all)
    (cons per-mode all)))

(defun keyfreq--html-insert-table (list shortcut key-attr
                                        &optional shortcut-density)
  "Insert an HTML table for LIST, a value returned by `keyfreq-list'.
SHORTCUT is a function that maps a command to its already escaped
keystroke description.  KEY-ATTR is a function that maps a command to a
`data-keys' attribute carrying the exact per-key counts, or nil when they
were not recorded; it is not called KEYS, to avoid confusion with the
recorded keys.  SHORTCUT-DENSITY is the fraction of rows that have a
shortcut: zero hides the fourth column, a sparse table narrows it, and
the default keeps a third of the width for it."
  (let* ((density (or shortcut-density 1.0))
         (mode (cond ((zerop density) 'none)
                     ((< density 0.25) 'sparse)
                     (t 'full))))
    (insert (cond ((eq mode 'none) "<table class=\"no-shortcuts\">\n")
                  ((eq mode 'sparse) "<table class=\"sparse-shortcuts\">\n")
                  (t "<table>\n")))
    (if (eq mode 'none)
        (insert "<colgroup><col style=\"width:12%\"><col style=\"width:10%\">"
                "<col></colgroup>\n")
      (insert "<colgroup><col style=\"width:10%\"><col style=\"width:9%\">"
              "<col><col style=\"width:"
              (if (eq mode 'sparse) "20%" "36%")
              "\"></colgroup>\n")))
  (insert "<thead><tr>"
          "<th scope=\"col\" aria-sort=\"descending\">"
          "<button type=\"button\" class=\"sort\" data-sort=\"count\">Times</button></th>"
          "<th scope=\"col\">"
          "<button type=\"button\" class=\"sort\" data-sort=\"percent\">%</button></th>"
          "<th scope=\"col\">"
          "<button type=\"button\" class=\"sort\" data-sort=\"command\">Command</button></th>"
          "<th scope=\"col\">"
          "<button type=\"button\" class=\"sort\" data-sort=\"shortcut\">Shortcut</button></th>"
          "</tr></thead>\n<tbody>\n")
  ;; Keep the rows terse: cells are styled by position, and the counter is
  ;; carried by `data-count' so the renderer does not have to parse the
  ;; first column.  The rows are inserted directly: going through
  ;; `keyfreq-format-list' would build the whole table a second time as a
  ;; string, only to throw it away.
  (let ((sum (car list)))
    (dolist (entry (cdr list))
      (let ((count (cdr entry))
            (command (car entry)))
        (insert (format "<tr><td>%s</td><td>%.2f%%</td><td>%s</td>"
                        (keyfreq--html-number count)
                        (if (zerop sum) 0 (/ (* 1e2 count) sum))
                        ;; Emacs records the symbol `undefined' when an
                        ;; unbound key is pressed; the Command column keeps
                        ;; that symbol and the Shortcut column says why.
                        (keyfreq--html-escape command))
                (format "<td data-count=\"%d\"%s>%s</td></tr>\n"
                        count (or (funcall key-attr command) "")
                        (funcall shortcut command))))))
  (insert "</tbody>\n</table>\n"))

;;; Typed characters

(defun keyfreq--html-character-p (key)
  "Non-nil when KEY names a character that a self-insert command typed.

Keys are stored as `key-description' strings: the space bar arrives as
\"SPC\", a character key arrives as the character itself.  Control
characters and named keys such as \"RET\" or \"TAB\" are not characters."
  (or (equal key "SPC")
      (and (stringp key)
           (= (length key) 1)
           (>= (aref key 0) 32))))

(defun keyfreq--html-character-label (key)
  "Return KEY as it is printed in the typed-character table.
A space has no visible glyph, so it is shown as the open-box symbol."
  (if (equal key "SPC") "␣" key))

(defun keyfreq--html-character-totals (recorded)
  "Count the characters typed by self-insert commands in RECORDED.

RECORDED is the alist returned by `keyfreq--recorded-keys'.  Return a
cons of the grand total and a hash table mapping the printed character
to its press count, summed over all major modes."
  (let ((totals (make-hash-table :test 'equal))
        (total 0))
    (maphash
     (lambda (pair alist)
       (when (keyfreq--self-insert-command-p (nth 1 pair))
         (dolist (entry alist)
           (when (keyfreq--html-character-p (car entry))
             (let ((label (keyfreq--html-character-label (car entry))))
               (puthash label (+ (gethash label totals 0) (cdr entry))
                        totals)
               (setq total (+ total (cdr entry))))))))
     recorded)
    (cons total totals)))

(defun keyfreq--html-character-rows (totals)
  "Return the typed characters in TOTALS as rows sorted by press count.
Each row is (COUNT . LABEL); ties fall back to the character's name so
the order is stable from one report to the next."
  (let (rows)
    (maphash (lambda (label count) (push (cons count label) rows)) totals)
    (sort rows (lambda (a b)
                 (if (= (car a) (car b))
                     (string< (cdr a) (cdr b))
                   (> (car a) (car b)))))))

(defun keyfreq--html-insert-characters (recorded)
  "Insert the table of characters typed by self-insert commands.
RECORDED is the alist returned by `keyfreq--recorded-keys'.  Every
distinct character gets one row, whatever mode typed it, so the table
answers which characters really get typed rather than which command
ran.  JavaScript rebuilds it for the chosen period and the Exclude
list."
  (let* ((cell (keyfreq--html-character-totals recorded))
         (total (car cell))
         (rows (keyfreq--html-character-rows (cdr cell))))
    (insert "<section id=\"char-card\">\n")
    (insert "<h2>Typed characters</h2>\n")
    (insert "<p class=\"hint\">Characters typed through a self-insert command, "
            "counted across all major modes, most typed first; % is the share "
            "of the characters in this table.  "
            "Click <b>Character</b> to sort A-to-Z and click it again to "
            "reverse; Times and % sort the same way.  The table follows the "
            "Period menu above and the Exclude list.</p>\n")
    (if (null rows)
        (insert "<p class=\"empty\" id=\"char-empty\">no self-insert command "
                "has recorded a character yet</p>\n")
      (insert "<table id=\"char-table\" class=\"char-table\">\n")
      (insert "<colgroup><col style=\"width:12%\"><col style=\"width:10%\">"
              "<col></colgroup>\n")
      (insert "<thead><tr>"
              "<th scope=\"col\" aria-sort=\"descending\">"
              "<button type=\"button\" class=\"sort\" data-sort=\"count\">Times</button></th>"
              "<th scope=\"col\">"
              "<button type=\"button\" class=\"sort\" data-sort=\"percent\">%</button></th>"
              "<th scope=\"col\">"
              "<button type=\"button\" class=\"sort\" data-sort=\"command\">Character</button></th>"
              "</tr></thead>\n<tbody>\n")
      (dolist (row rows)
        (insert (format "<tr><td data-count=\"%d\">%s</td><td>%.2f%%</td><td>%s</td></tr>\n"
                        (car row)
                        (keyfreq--html-number (car row))
                        (if (zerop total) 0 (/ (* 1e2 (car row)) total))
                        (keyfreq--html-escape (cdr row)))))
      (insert "</tbody>\n</table>\n"))
    (insert "</section>\n")))

(defun keyfreq--html-insert-card (modes periods)
  "Insert the interactive heat map card.

MODES is the value of `keyfreq--html-modes'; PERIODS is the list of
history periods, or nil when there are no daily archives to build them
from.  The card holds a single canvas plus the controls that choose what
it shows."
  (insert "<section class=\"card\" id=\"heatmap-card\">\n")
  (insert "<h2 class=\"card-title\">Keyboard heat map</h2>\n")
  (insert "<div class=\"controls\">\n")
  (insert "<label>Mode <select id=\"mode-select\">")
  (insert "<option value=\"all\">All major modes</option>")
  (dolist (entry modes)
    (insert (format "<option value=\"%s\">%s (%s)</option>"
                    (keyfreq--html-escape (car entry))
                    (keyfreq--html-escape (car entry))
                    (keyfreq--html-number (cdr entry)))))
  (insert "</select></label>\n")
  (insert "<label>Scale <select id=\"scale-select\">"
          "<option value=\"sqrt\" selected>sqrt</option>"
          "<option value=\"linear\">linear</option>"
          "<option value=\"log\">log</option>"
          "</select></label>\n")
  (when (> (length periods) 1)
    (insert "<label>Period <select id=\"period-select\">")
    (dolist (period periods)
      (unless (equal period "now")
        (insert (format "<option value=\"%s\">%s</option>"
                        (keyfreq--html-escape period)
                        (keyfreq--html-escape (keyfreq--period-label period))))))
    (insert "<option value=\"now\" selected>All time</option>")
    (insert "</select></label>\n"))
  (insert "<label>Filter <input type=\"search\" id=\"command-filter\" "
          "placeholder=\"command or shortcut\" autocomplete=\"off\">"
          "</label>\n")
  (insert "<span class=\"filter-status\" id=\"filter-status\" "
          "aria-live=\"polite\"></span>\n")
  (insert "</div>\n")
  (insert (keyfreq--html-exclude-panel))
  ;; The status line owns its own row and a fixed height: focusing a key
  ;; makes the text longer, and a shared row would reflow the controls.
  (insert "<div class=\"status\">\n")
  (insert "<span class=\"scope\" id=\"scope-summary\"></span>\n")
  (insert "<span class=\"scope\" id=\"press-coverage\"></span>\n")
  (insert "</div>\n")
  (insert "<div class=\"heatmap-wrap\">\n")
  (insert "<canvas id=\"heatmap\" width=\"900\" height=\"340\" "
          "role=\"img\" aria-label=\"Keyboard heat map; press counts are "
          "also listed under the map.\">Your browser does not support "
          "canvas.</canvas>\n")
  (insert "<div class=\"key-tip\" id=\"key-tip\" hidden></div>\n")
  (insert "<p class=\"empty\" id=\"empty-note\" hidden>"
          "no keyboard shortcuts in this selection</p>\n")
  (insert "</div>\n")
  (insert "<ul class=\"top-keys\" id=\"top-keys\" "
          "aria-label=\"Most pressed keys\"></ul>\n")
  (insert "<p class=\"hint\">Hover a key for its press count, click it to "
          "keep only that key and the commands that use it.  The Top keys "
          "list above repeats the counts as text.  Each command is counted "
          "once, on its first real binding, resolved in that mode's own "
          "keymap.</p>\n")
  (insert "</section>\n"))

;;; Unbound graph ------------------------------------------------------

(defun keyfreq--html-graph-char-p (text)
  "Non-nil when TEXT is a single typed non-ASCII character."
  (and text
       (= (length text) 1)
       (>= (aref text 0) #x80)))

(defun keyfreq--html-graph-order (a b)
  "Return non-nil when node A ranks before node B.

Every node is drawn, so this only decides draw order: commands that
typed characters come before unbound ones, keeping the
mode-command-character chain readable."
  (cond
   ((and (nth 4 a) (not (nth 4 b))) t)
   ((and (nth 4 b) (not (nth 4 a))) nil)
   ((= (nth 1 a) (nth 1 b)) (string< (nth 0 a) (nth 0 b)))
   (t (> (nth 1 a) (nth 1 b)))))

(defun keyfreq--html-graph-groups (table modes recorded per-mode)
  "Return the graph nodes of TABLE, grouped by major mode.

MODES is the value of `keyfreq--html-modes', READONLY ordering the
groups by count.  RECORDED maps each mode/command pair to the keys that
were actually pressed and PER-MODE maps a mode to a COMMAND hash of
shortcut strings, both built by `keyfreq--html-shortcut-index'.  TABLE is
walked once to bucket its entries by mode; the old shape ran a `maphash'
over every entry once per mode, which is O(modes x entries) and spent
more time skipping foreign keys than building nodes."
  (let (groups
        (global-bound (make-hash-table :test 'eq))
        (by-mode (make-hash-table :test 'eq)))
    (maphash (lambda (key count)
               (when (consp key)
                 (push (cons (cdr key) count)
                       (gethash (car key) by-mode))))
             table)
    (dolist (mode-cell modes)
      (let* ((mode (car mode-cell))
             (total (cdr mode-cell))
             (shortcuts (gethash mode per-mode))
             (nodes nil))
        (dolist (cell (gethash mode by-mode))
          (let* ((command (car cell))
                 (count (cdr cell))
                 (recorded-cell (gethash (list mode command) recorded))
                 (chars nil))
            (dolist (pair recorded-cell)
              (when (keyfreq--html-graph-char-p (car pair))
                (push pair chars)))
            (when chars
              ;; A character is typed by a command, so it hangs off that
              ;; command rather than off the mode: mode, command and
              ;; character form one chain.
              (dolist (pair chars)
                (push (list (car pair) (cdr pair) 'char
                            (symbol-name command))
                      nodes))
              (push (list (symbol-name command) count 'command nil t) nodes))
            (unless chars
              (let* ((text (and shortcuts
                                (gethash command shortcuts)))
                     (global (gethash command global-bound 'none)))
                ;; A command bound anywhere has a key of its own, so only
                ;; one that no keymap reaches belongs to the graph.
                (when (eq global 'none)
                  (setq global (keyfreq--where-is-string command nil))
                  (puthash command global global-bound))
                (when (and (not (eq command 'undefined))
                           (or (null text) (string-empty-p text))
                           (stringp global)
                           (string-empty-p global))
                  (push (list (symbol-name command) count 'command nil)
                        nodes))))))
        (when nodes
          (push (list mode total (sort nodes #'keyfreq--html-graph-order))
                groups))))
    (nreverse groups)))

(defun keyfreq--html-graph-rows (groups)
  "Insert one tab-separated record per mode and per node of GROUPS.

The records are read by `script.js', which turns them into the
node/link lists it simulates.  A tab-separated island keeps the writer
free of nested JSON builders, and no label can contain a tab."
  (dolist (group groups)
    (insert (format "M\t%s\t%d\t\n"
                    (symbol-name (car group))
                    (nth 1 group)))
    (dolist (item (nth 2 group))
      (insert (format "%s\t%s\t%d\t%s\t%s\n"
                      (if (eq (nth 2 item) 'char) "C" "K")
                      (symbol-name (car group))
                      (nth 1 item)
                      (keyfreq--html-graph-clean (nth 0 item))
                      (or (nth 3 item) ""))))))

(defun keyfreq--html-graph-clean (label)
  "Return LABEL without characters that would break a record."
  (string-replace "\t" " " (string-replace "\n" " " label)))

(defun keyfreq--html-insert-graph (table modes recorded per-mode)
  "Insert the interactive relationship graph card for TABLE.

MODES, RECORDED and PER-MODE are the shortcuts of `keyfreq--html-graph-groups'."
  (let ((groups (keyfreq--html-graph-groups table modes recorded per-mode)))
    (insert "<section class=\"card\" id=\"unbound-card\">\n")
    (insert "<h2 class=\"card-title\">Beyond the keyboard</h2>\n")
    (insert "<p class=\"hint\">Typed characters and commands with no key binding, drawn as three rings: modes inside, the commands they ran in the middle, the characters those commands typed outside. The Period menu above narrows this graph to the same window. Drag a node and the layout flows back, scroll to zoom, hover for the exact count; names appear as you zoom in, double-click the background to re-settle.</p>\n")
    (if (null groups)
        (insert "<p class=\"empty\" id=\"unbound-empty\">no typed characters and no command without a key binding</p>\n")
      (insert "<div class=\"graph-wrap\">\n")
      (insert "<canvas id=\"unbound-graph\" class=\"graph-canvas\" role=\"img\" aria-label=\"Relationship graph of typed characters and commands without a key binding, grouped by major mode\"></canvas>\n")
      (insert "<div class=\"graph-tip\" id=\"graph-tip\" hidden></div>\n")
      (insert "</div>\n")
      (insert "<p class=\"graph-legend\"><span class=\"legend-mode\">mode</span><span class=\"legend-char\">typed character</span><span class=\"legend-command\">unbound command</span></p>\n")
      (insert "<p class=\"empty\" id=\"graph-period-empty\" hidden>no typed characters and no command without a key binding in this period</p>\n")
      (insert "<script type=\"text/plain\" id=\"graph-data\">\n")
      (keyfreq--html-graph-rows groups)
      (insert "</script>\n")
      (insert "<p class=\"empty\" id=\"graph-fallback\" hidden>The browser could not draw the graph; the counts are in the tables below.</p>\n"))
    (insert "</section>\n")))

(defun keyfreq--html-exclude-panel ()
  "Return the collapsible exclusion checklist of the heat map card.

The list itself is not written here: `script.js' builds it from the
report's own tables, so the file stays small and every count in the
checklist is the same number the table below the map shows.  What is
written here is only the shell the script fills in."
  (concat
   "<details class=\"exclude-panel\" id=\"exclude-panel\">\n"
   "<summary>Exclude commands"
   "<span class=\"exclude-summary\" id=\"exclude-summary\">none</span>"
   "</summary>\n"
   "<div class=\"exclude-tools\">\n"
   "<input type=\"search\" id=\"exclude-filter\" "
   "placeholder=\"find a command\" autocomplete=\"off\" "
   "aria-label=\"Find a command to exclude\">\n"
   "<button type=\"button\" id=\"exclude-clear\">Clear all</button>\n"
   "</div>\n"
   "<div class=\"exclude-list\" id=\"exclude-list\" role=\"group\" "
   "aria-label=\"Commands to exclude\"></div>\n"
   "<p class=\"hint\">Ticked commands leave the heat map, the tables and "
   "the counters above; the counts shown here are all-time.  A reload "
   "clears the ticks.</p>\n"
   "</details>\n"))

(defun keyfreq-html (filename &optional confirm)
  "Save a plain HTML report of the statistics as FILENAME.

When CONFIRM is non-nil and FILENAME exists, ask before overwriting it.
Kept for compatibility; the interactive keyboard report is
`keyfreq-html-v2', which this now shares its implementation with."
  (interactive
   (list (read-file-name "Write HTML file: " nil nil nil
                         (expand-file-name "keyfreq.html" default-directory))
         (not current-prefix-arg)))
  (and confirm
       (file-exists-p filename)
       (or (y-or-n-p (format "File `%s' exists; overwrite? " filename))
           (error "Canceled")))
  (keyfreq-html-v2 filename nil))

(defun keyfreq--html-table-cell (list shortcut key-attr)
  "Render LIST as a table string, hiding the shortcut column when empty.

SHORTCUT and KEY-ATTR are the accessors of `keyfreq--html-insert-table'."
  (let ((with-shortcut 0)
        (rows 0))
    (dolist (entry (cdr list))
      (setq rows (1+ rows))
      (let ((command (car entry)))
        (when (or (not (equal "" (or (funcall shortcut command) "")))
                  (not (equal "" (or (funcall key-attr command) ""))))
          (setq with-shortcut (1+ with-shortcut)))))
    (with-temp-buffer
      (keyfreq--html-insert-table
       list shortcut key-attr
       (if (zerop rows) 0 (/ with-shortcut rows 1.0)))
      (buffer-string))))

(defun keyfreq-html-v2 (&optional filename open)
  "Save a self-contained HTML report with a keyboard heat map.

The report embeds `style.css' and `script.js', so it can be moved,
mailed or committed as a single file.  A single canvas shows the heat
map for the major mode picked in the Mode menu.

FILENAME defaults to a fresh file in variable
`temporary-file-directory', and the previously generated temporary
report is removed.  When OPEN is
non-nil the report is shown with `browse-url'.

Interactively, use a prefix argument to choose FILENAME."
  (interactive
   (list (when current-prefix-arg
           (read-file-name "Write HTML report: " nil nil nil
                           "keyfreq-report.html"))
         t))
  ;; One reverse index per keymap is shared by the shortcut column, the
  ;; unbound graph and every table of this report.  It is dropped again
  ;; when the report is done, so a later key rebinding is always seen.
  (setq keyfreq--keymap-index-cache (make-hash-table :test 'eq))
  (keyfreq--fast-flush)
  (let ((table (copy-hash-table keyfreq-table)))
    (keyfreq-table-load table)
    (let* ((modes (keyfreq--html-modes table))
           (used (make-hash-table :test 'equal))
           (ids (make-hash-table :test 'eq))
           (total (car (keyfreq-list table 'no-sort)))
           (recorded (keyfreq--recorded-keys))
           (all-recorded (keyfreq--html-merge-recorded recorded))
           (index (keyfreq--html-shortcut-index table modes recorded))
           (per-mode (car index))
           (all-keys (cdr index))
           (snapshots (keyfreq--report-snapshots keyfreq-file))
           (payload (keyfreq--history-payload snapshots))
           (file (or filename
                     (make-temp-file
                      (expand-file-name "keyfreq-" temporary-file-directory)
                      nil ".html")))
           (cell (lambda (list shortcut key-attr)
                   (keyfreq--html-table-cell list shortcut key-attr))))
      (dolist (entry modes)
        (puthash (car entry)
                 (keyfreq--html-id (symbol-name (car entry)) used)
                 ids))
      ;; bind the coding system around the whole writer: `with-temp-file'
      ;; writes after its body, so a `let' inside would be too late.
      (let ((coding-system-for-write 'utf-8-unix))
        (with-temp-file file
          (insert "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n")
          (insert "<meta charset=\"utf-8\">\n")
          (insert "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n")
          (insert (format "<title>Keyfreq Report - %s commands in %d modes</title>\n"
                          (keyfreq--html-number (hash-table-count table))
                          (length modes)))
          (insert "<style>\n")
          (keyfreq--html-insert-asset "style.css")
          (insert "\n</style>\n</head>\n<body>\n")
          (insert "<main class=\"content\">\n")
          (insert "<h1>Keyfreq Report</h1>\n")
          (insert (format "<p class=\"summary\">%s mode/command pairs &middot; %d modes &middot; %s invocations &middot; generated %s</p>\n"
                          (keyfreq--html-number (hash-table-count table))
                          (length modes)
                          (keyfreq--html-number total)
                          (format-time-string "%Y-%m-%d %H:%M")))
          (keyfreq--html-insert-card modes (car payload))
          (keyfreq--html-insert-graph table modes recorded per-mode)
          (insert "<section id=\"anchor-all-modes\" data-mode=\"all\">\n")
          (insert "<h2 id=\"anchor-all\">All major modes</h2>\n")
          (insert (funcall cell
                           (keyfreq-list (keyfreq-groups-major-modes table))
                           (lambda (command) (or (gethash command all-keys) ""))
                           (lambda (command)
                             (keyfreq--html-keys-attr
                              (gethash command all-recorded)))))
          (insert "</section>\n")
          (dolist (entry modes)
            (let* ((mode (car entry))
                   (keys (gethash mode per-mode)))
              (insert (format "<section id=\"anchor-%s\" data-mode=\"%s\">\n"
                              (gethash mode ids)
                              (keyfreq--html-escape (symbol-name mode))))
              (insert (format "<h2>%s</h2>\n" (keyfreq--html-escape mode)))
              (insert (funcall cell
                               (keyfreq-list (keyfreq-filter-major-mode table mode))
                               (lambda (command)
                                 (or (gethash command keys) ""))
                               (lambda (command)
                                 (keyfreq--html-keys-attr
                                  (gethash (list mode command) recorded)))))
              (insert "</section>\n")))
          (keyfreq--html-insert-characters recorded)
          (insert "</main>\n")
          (when (> (length (car payload)) 1)
            ;; escape < > & so the payload can never close the script tag
            (insert "<script type=\"application/json\" id=\"keyfreq-data\">")
            (insert (keyfreq--json-history (car payload) (nth 1 payload)
                                           (nth 2 payload) (nth 3 payload)
                                           (nth 4 payload)))
            (insert "</script>\n"))
          (insert "<script>\n")
          (keyfreq--html-insert-asset "script.js")
          (insert "\n</script>\n")
          (insert "</body>\n</html>\n")))
      ;; drop the previous temporary report so the temp dir does not fill up
      (when (and (null filename)
                 keyfreq-html--last-temp-report
                 (not (equal keyfreq-html--last-temp-report file))
                 (file-exists-p keyfreq-html--last-temp-report))
        (ignore-errors (delete-file keyfreq-html--last-temp-report)))
      (setq keyfreq-html--last-temp-report (unless filename file))
      (setq keyfreq--keymap-index-cache nil)
      (message "keyfreq: wrote %s" file)
      (when open (browse-url file))
      file)))

(defun keyfreq-json-encode (table)
  "Return a JSON representation of the table of frequencies.

The shape is

    {\"format\":2,
     \"commands\":[\"forward-char\", ...],
     \"frequencies\":[[\"org-mode\",[[0,10],[1,3]]], ...]}

where every pair is [COMMAND-INDEX COUNT] and the index points into
\"commands\".  Format 1 flattened indices and counts into a single list
and tested both with `member', so an entry was dropped whenever a count
happened to equal an index or a count already recorded; format 2 keeps
each pair together, and orders both the commands and the modes by name so
that the same data always produces the same bytes.

One pass over TABLE fills one bucket per mode; the old code called
`keyfreq-list' once per mode, each walking the whole table and sorting
it, which made the export quadratic in the number of modes.  The
serialisation is `json-serialize' when Emacs has it (27 and later): the
Lisp encoder is several times slower for no different output."
  (when (eq table keyfreq-table)
    (keyfreq--fast-flush))
  (let* ((all-commands nil)
         (by-mode (make-hash-table :test 'equal))
         (index (make-hash-table :test 'equal)))
    (maphash (lambda (key _count) (push (cdr key) all-commands)) table)
    (let ((commands (sort (delete-dups all-commands)
                          (lambda (a b)
                            (string< (keyfreq--command-name a)
                                     (keyfreq--command-name b)))))
          (i 0))
      (dolist (command commands)
        (puthash command i index)
        (setq i (1+ i)))
      ;; Bucket every (MODE . COMMAND) entry under its mode, in one walk.
      (maphash (lambda (key count)
                 (let* ((mode (car key))
                        (pair (vector (gethash (cdr key) index) count))
                        (cell (gethash mode by-mode)))
                   (if cell
                       (push pair (cdr cell))
                     (puthash mode (cons 0 (list pair)) by-mode))))
               table)
      (let ((mode-names (sort (let (names)
                                (maphash (lambda (mode _) (push mode names))
                                         by-mode)
                                names)
                              (lambda (a b)
                                (string< (keyfreq--command-name a)
                                         (keyfreq--command-name b)))))
            (frequencies nil))
        (dolist (mode mode-names)
          (push (vector (keyfreq--command-name mode)
                        (vconcat (sort (cdr (gethash mode by-mode))
                                       (lambda (a b) (< (aref a 0) (aref b 0)))))
                        )
                frequencies))
        (let ((payload (list (cons 'format 2)
                             (cons 'commands
                                   (vconcat (mapcar #'keyfreq--command-name
                                                    commands)))
                             (cons 'frequencies (vconcat (nreverse frequencies))))))
          (if (fboundp 'json-serialize)
              (json-serialize payload)
            (let ((json-encoding-pretty-print nil))
              (json-encode payload))))))))


(defun keyfreq-json (filename &optional confirm)
  "Save a JSON rendering of the data to FILENAME.

When CONFIRM is non-nil and FILENAME exists, ask before overwriting it."

  (interactive
   (list (if buffer-file-name
             (read-file-name "Write JSON file: "
                             nil nil nil nil)
           (read-file-name "Write JSON file: " default-directory
                           (expand-file-name
                            (file-name-nondirectory (buffer-name))
                            default-directory)
                           nil nil))
         (not current-prefix-arg)))

  (and confirm
       (file-exists-p filename)
       (or (y-or-n-p (format "File `%s' exists; overwrite? " filename))
           (error "Canceled")))

  (keyfreq--fast-flush)
  (let ((table (copy-hash-table keyfreq-table)))

    ;; Merge with the values in `keyfreq-file'
    (keyfreq-table-load table)

    ;; JSON is Unicode by definition, whatever the locale says.
    (let ((coding-system-for-write 'utf-8-unix))
      (with-temp-file filename
        (insert (keyfreq-json-encode table))))))


(defvar keyfreq--char-logged nil
  "Copy of `keyfreq-char-table' as of the last appended record.")

(defvar keyfreq--key-logged nil
  "Copy of `keyfreq-key-table' as of the last appended record.")

(defvar keyfreq--archive-pending nil
  "Counter deltas that reached the log but not today's archive.")

(defvar keyfreq--archive-keys-pending nil
  "Key deltas that reached the log but not today's key archive.")

(defun keyfreq-reset ()
  "Reset all statistics, including the files on disk.

Deletes `keyfreq-file', its log and any compaction leftovers, the
recorded keys, and the daily archives with their baseline, and clears
both in-memory tables.  The .corrupt-* backups, if any, are left alone."
  (interactive)
  (when (yes-or-no-p
         (concat
          "Delete all keyfreq statistics?  This removes the data file, "
          "the recorded keys and the daily archives. "))
    (if (not (keyfreq-file-is-unlocked))
        (message "keyfreq: %s is locked by another Emacs; nothing was deleted"
                 keyfreq-file)
      (keyfreq-file-claim-lock)
      (if (not (eq (keyfreq-file-owner) (emacs-pid)))
          (message "keyfreq: could not lock %s; nothing was deleted"
                   keyfreq-file)
        (unwind-protect
            (progn
              (keyfreq--fast-reset)
              (clrhash keyfreq-table)
              (clrhash keyfreq-key-table)
              (clrhash keyfreq-char-table)
              (setq keyfreq--archive-pending nil
                    keyfreq--archive-keys-pending nil
                    keyfreq--char-logged nil
                    keyfreq--key-logged nil)
              (ignore-errors (delete-file (keyfreq--log-path)))
              (dolist (aside (keyfreq--log-aside-files))
                (ignore-errors (delete-file aside)))
              (when (file-exists-p keyfreq-file)
                (delete-file keyfreq-file))
              (let ((keys (keyfreq--key-file)))
                (when (file-exists-p keys)
                  (delete-file keys)))
              (let ((chars (keyfreq--char-file)))
                (when (file-exists-p chars)
                  (delete-file chars)))
              (let ((dir (keyfreq--daily-dir)))
                (when (file-directory-p dir)
                  (delete-directory dir t)))
              (setq keyfreq--rollup-dirty nil))
          (keyfreq-file-release-lock))))))


(defun keyfreq-file-owner ()
  "Return the PID of the Emacs process that owns the table file lock file."
  (let (owner)
    (and (file-exists-p keyfreq-file-lock)
         (ignore-errors
           (with-temp-buffer
             (insert-file-contents-literally keyfreq-file-lock)
             (goto-char (point-min))
             (setq owner (read (current-buffer)))
             (integerp owner)))
         owner)))

(defun keyfreq--lock-owner-start ()
  "Return the start time recorded in the lock file, or nil.

Newer lock files hold `PID START', where START is the process start time.
It tells a live Emacs apart from an unrelated process that happens to
carried the same PID after the original one exited -- the case where the
lock would otherwise look held forever and every save would be skipped
in silence.  Lock files written by an older keyfreq hold only the PID."
  (when (file-exists-p keyfreq-file-lock)
    (ignore-errors
      (with-temp-buffer
        (insert-file-contents-literally keyfreq-file-lock)
        (goto-char (point-min))
        (read (current-buffer))          ; the pid
        (let ((start (read (current-buffer))))
          (and (numberp start) start))))))

(defun keyfreq--process-start (pid)
  "Return the start time of PID in whole seconds, or nil.

`process-attributes' does not always hand back a plain integer: on
some builds the start time arrives as a (NUMERATOR . DENOMINATOR)
pair.  Comparing that with `=' signals, so normalise it here once and
keep the lock code dealing in one type."
  (let ((start (alist-get 'start (ignore-errors (process-attributes pid)))))
    (cond ((integerp start) start)
          ((and (consp start) (integerp (car start)) (integerp (cdr start))
                (/= 0 (cdr start)))
           (truncate (/ (car start) (cdr start))))
          (t nil))))

(defun keyfreq--lock-stale-p ()
  "Return non-nil when the lock file belongs to a process that is gone."
  (let ((owner (keyfreq-file-owner)))
    (cond
     ((null owner) t)                   ; empty or unreadable: nobody's
     ((not (memql owner (list-system-processes))) t)
     (t
      ;; The PID is alive, but it may not be the process that took the
      ;; lock: compare the start time when both sides have one.
      (let ((recorded (keyfreq--lock-owner-start))
            (actual (keyfreq--process-start owner)))
        (and recorded actual
             (/= (truncate recorded) (truncate actual))))))))

(defvar keyfreq--lock-failure nil
  "The last error from trying to create the lock file, for the report.")

(defvar keyfreq--lock-warned nil
  "Non-nil once the un-creatable lock file has been reported.

Autosave runs every ten minutes; a message on every run would bury the
one time it matters.  The flag is cleared as soon as a lock is created
again, so a directory that becomes writable starts reporting afresh.")

;;; ------------------------------------------------------------------
;;; Append-only log: one line per save, snapshot rebuilt by compaction
;;; ------------------------------------------------------------------
;;
;; Counters used to be written by patching a sexp file in place, with a
;; second file for keys, a third for characters, and a lock around all of
;; them.  Three files that must agree cannot be committed together in
;; Emacs, so a crash between two of them was a silent hole.
;;
;; Now a save appends one JSON line and commits nothing else; reading is
;; snapshot + replay; compaction folds the log into the snapshot and is
;; the only operation that takes the lock, because appends never need
;; mutual exclusion -- two Emacsen can only add lines.

(defcustom keyfreq-log-file nil
  "File the deltas are appended to.
Nil means `<keyfreq-file>.log'."
  :group 'keyfreq
  :type '(choice (const :tag "Next to the snapshot" nil) file))

(defcustom keyfreq-log-compact-records 32
  "How many log lines accumulate before they are folded into the snapshot."
  :group 'keyfreq
  :type 'integer)

(defvar keyfreq--log-boot nil
  "Identifier of this Emacs run, written into every record.")

(defvar keyfreq--log-seq 0
  "Number of the last record this process appended.")

(defvar keyfreq--log-absorbed nil
  "Basename of the log file the snapshot already contains.

Compaction renames the log aside and only then names it in the snapshot
header.  Until that header exists the aside file is replayed, so a crash
in between can neither lose a record nor count it twice.")

(defun keyfreq--log-path ()
  "Return the log file: the deltas the snapshot does not hold yet."
  (or keyfreq-log-file (concat (expand-file-name keyfreq-file) ".log")))

(defun keyfreq--log-boot-id ()
  "Return this run's identifier, stable for the session."
  (or keyfreq--log-boot
      (setq keyfreq--log-boot
            (format "%d-%s" (emacs-pid)
                    (or (keyfreq--process-start (emacs-pid)) 0)))))

(defun keyfreq--log-delta (table logged)
  "Return what TABLE holds beyond LOGGED, as a hash of differences.

Neither argument is modified: LOGGED is only replaced after the record
reached the disk, so a failed append is retried with the same delta
instead of losing it or writing it twice."
  (let ((delta (make-hash-table :test 'equal)))
    (when table
      (maphash (lambda (key count)
                 (let ((old (if logged (gethash key logged 0) 0)))
                   (when (and (numberp count) (> count old))
                     (puthash key (- count old) delta))))
               table))
    delta))

(defun keyfreq--log-record (pending chars keys)
  "Return one JSON line holding PENDING, CHARS and KEYS.

Names are stored as their printed form, so a symbol with an odd name --
or a string used as a command key by an older file -- comes back as the
same object after a round trip."
  (let ((d nil) (k nil))
    (maphash (lambda (key count)
               (push (vector (format "%S" (car key))
                             (format "%S" (cdr key))
                             count
                             (or (and chars (gethash key chars)) 0))
                     d))
             pending)
    (maphash (lambda (key count)
               (push (vector (format "%S" (nth 0 key))
                             (format "%S" (nth 1 key))
                             (format "%s" (or (nth 2 key) ""))
                             count)
                     k))
             keys)
    (setq keyfreq--log-seq (1+ keyfreq--log-seq))
    ;; Built by hand: `json-serialize' wants symbol keys in an alist, and
    ;; the field names are strings in the format.
    (concat "{\"v\":1,\"b\":" (json-serialize (keyfreq--log-boot-id))
            ",\"s\":" (number-to-string keyfreq--log-seq)
            ",\"t\":" (number-to-string (truncate (float-time)))
            ",\"d\":" (json-serialize (vconcat (nreverse d)))
            ",\"k\":" (json-serialize (vconcat (nreverse k)))
            "}")))

(defun keyfreq--log-append (pending chars keys)
  "Append one record for PENDING, CHARS and KEYS.

Return non-nil when the bytes reached the disk.  Nothing is cleared and
no delta is forgotten until that is true."
  (let ((file (keyfreq--log-path)))
    (condition-case err
        (progn
          (make-directory (file-name-directory (expand-file-name file)) t)
          ;; Emacs' own lockfiles would serialise two Emacsen appending at
          ;; the same instant, and in batch mode they are fatal.  Ordinary
          ;; O_APPEND writes are enough: a line is one write, a loser waits
          ;; for the other's byte range, and nobody loses a record.
          (let ((create-lockfiles nil))
            (write-region (concat (keyfreq--log-record pending chars keys) "\n")
                          nil file t 'nomessage))
          (setq keyfreq--char-logged (copy-hash-table keyfreq-char-table)
                keyfreq--key-logged (copy-hash-table keyfreq-key-table))
          t)
      (error
       (message "keyfreq: cannot append to %s: %s; the counters stay in memory"
                file (error-message-string err))
       nil))))

(defun keyfreq--log-read (file)
  "Return (RECORDS . DAMAGED) for FILE.

A line that does not parse is counted rather than signalled: an
interleaved or half-written line must not make the rest of the file
unreadable, and the process that appended it reports its own failure."
  (let ((records nil) (damaged 0))
    (when (let ((size (keyfreq--file-size file)))
            (and size (> size 0)))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (while (not (eobp))
          (let ((line (string-trim
                       (buffer-substring-no-properties
                        (line-beginning-position) (line-end-position)))))
            (unless (string-empty-p line)
              (condition-case nil
                  (push (json-parse-string line :object-type 'hash-table) records)
                (error (setq damaged (1+ damaged)))))
            (forward-line 1))))
    (cons (nreverse records) damaged))))

(defun keyfreq--log-apply (records counters chars keys)
  "Add RECORDS into COUNTERS, CHARS and KEYS.  Any of them may be nil."
  (dolist (record records)
    (let ((d (gethash "d" record))
          (k (gethash "k" record)))
      (when (and counters d)
        (dotimes (i (length d))
          (let* ((row (aref d i))
                 (mode (car (read-from-string (aref row 0))))
                 (command (car (read-from-string (aref row 1))))
                 (key (cons mode command))
                 (count (aref row 2))
                 (chars-count (aref row 3)))
            (puthash key (+ (gethash key counters 0) count) counters)
            (when (and chars (> chars-count 0))
              (puthash key (+ (gethash key chars 0) chars-count) chars)))))
      (when (and keys k)
        (dotimes (i (length k))
          (let* ((row (aref k i))
                 (mode (car (read-from-string (aref row 0))))
                 (command (car (read-from-string (aref row 1))))
                 (keys-text (aref row 2))
                 (entry (list mode command keys-text)))
            (puthash entry (+ (gethash entry keys 0) (aref row 3)) keys)))))))

(defun keyfreq--log-aside-files ()
  "Return the log files a crash could have left behind."
  (let* ((log (keyfreq--log-path))
         (dir (file-name-directory log))
         (base (file-name-nondirectory log)))
    (ignore-errors
      (directory-files dir t (concat (regexp-quote base) "\\.compacting-")))))

(defun keyfreq--log-absorbed-of ()
  "Return the aside file the snapshot header names, or nil."
  (when (let ((size (keyfreq--file-size keyfreq-file)))
          (and size (> size 0)))
    (with-temp-buffer
      (insert-file-contents keyfreq-file)
      (goto-char (point-min))
      (when (looking-at ";; keyfreq-absorbed: \\(.*\\)$")
        (let ((name (match-string 1)))
          (unless (string-empty-p name) name))))))

(defun keyfreq--log-replay-into (table)
  "Add every record the snapshot does not already hold into TABLE."
  (let* ((log (keyfreq--log-path))
         (absorbed (keyfreq--log-absorbed-of))
         (files (cons log (keyfreq--log-aside-files)))
         (own (eq table keyfreq-table)))
    (dolist (file files)
      (when (and (file-exists-p file)
                 (not (equal (file-name-nondirectory file) absorbed)))
        (let ((read (keyfreq--log-read file)))
          (when (> (cdr read) 0)
            (message "keyfreq: %s had %d unreadable records"
                     file (cdr read)))
          (keyfreq--log-apply (car read) table
                              (and own keyfreq-char-table)
                              (and own keyfreq-key-table))))
      (when (and absorbed
                 (equal (file-name-nondirectory file) absorbed))
        (ignore-errors (delete-file file)))
      )))

(defun keyfreq--log-line-count ()
  "Return how many lines the log currently holds."
  (let ((file (keyfreq--log-path)))
    ;; nil, not 0, when the path exists but cannot be read: a directory
    ;; where the log belongs, or a permissions problem.  Callers must not
    ;; read that as "nothing to compact".
    (if (let ((size (keyfreq--file-size file)))
          (and size (> size 0)))
        (condition-case nil
            (with-temp-buffer
              (insert-file-contents file)
              (count-lines (point-min) (point-max)))
          (error nil))
      0)))

(defun keyfreq--log-write-snapshot (table absorbed)
  "Write TABLE to `keyfreq-file', naming ABSORBED in a header.

ABSORBED is the log the snapshot just absorbed, or nil when the snapshot
stands alone."
  (let ((content
         (with-temp-buffer
           (insert ";; keyfreq-absorbed: " (or absorbed "") "\n")
           (insert "(")
           (dolist (entry (keyfreq--table-entries table))
             (insert (prin1-to-string entry) "\n"))
           (insert ")")
           (buffer-string))))
    (keyfreq--write-file content keyfreq-file
                         (keyfreq--writing-coding-system
                          (keyfreq--file-coding-system keyfreq-file)))))

(defun keyfreq--backup-damaged-sidecar (file)
  "Copy FILE aside when it cannot be read as a keyfreq list.

A damaged .keys or .chars file would otherwise be overwritten by the
fold with no trace of what it held, and the old reader made the same
promise before rewriting one."
  (let ((read (keyfreq--read-counts file)))
    (when (and (cdr read) (file-exists-p file))
      (let ((backup (format "%s.corrupt-%s" file
                            (format-time-string "%Y%m%d%H%M%S"))))
        (condition-case nil
            (progn (copy-file file backup t) backup)
          (error nil))))))

(defun keyfreq--log-fold (records absorbed)
  "Write the snapshot and the sidecars that include RECORDS.

The snapshot names ABSORBED, so a reader deletes that file instead of
replaying it."
  (let ((counters (make-hash-table :test 'equal))
        (chars (make-hash-table :test 'equal))
        (keys (make-hash-table :test 'equal)))
    (dolist (entry (car (keyfreq--read-counts keyfreq-file)))
      (puthash (car entry) (cdr entry) counters))
    (keyfreq--backup-damaged-sidecar (keyfreq--char-file))
    (keyfreq--backup-damaged-sidecar (keyfreq--key-file))
    (dolist (entry (car (keyfreq--read-counts (keyfreq--char-file))))
      (puthash (car entry) (cdr entry) chars))
    (dolist (entry (car (keyfreq--read-counts (keyfreq--key-file))))
      (puthash (car entry) (cdr entry) keys))
    (keyfreq--log-apply records counters chars keys)
    (keyfreq--log-write-snapshot counters absorbed)
    ;; The snapshot is the authoritative copy: it has just been written
    ;; and names this aside.  The two sidecars are views, so a failure to
    ;; write one must not abort the fold and strand the counters -- it is
    ;; reported, and the daily archives still hold the same deltas.
    (dolist (job (list (cons chars (keyfreq--char-file))
                       (cons keys (keyfreq--key-file))))
      (when (> (hash-table-count (car job)) 0)
        (condition-case err
            (keyfreq--write-table (car job) (cdr job))
          (error (message "keyfreq: cannot write %s: %s"
                          (cdr job) (error-message-string err))))))
    ;; `keyfreq-key-table' means "pressed, not yet in the .keys file".  The
    ;; fold just put the log's keys there, so subtract them; presses made
    ;; since the log was read stay, and are the only remaining delta.
    (dolist (record records)
      (let ((k (gethash "k" record)))
        (when k
          (dotimes (i (length k))
            (let* ((row (aref k i))
                   (entry (list (car (read-from-string (aref row 0)))
                                (car (read-from-string (aref row 1)))
                                (aref row 2)))
                   (left (- (gethash entry keyfreq-key-table 0)
                            (aref row 3))))
              (if (> left 0)
                  (puthash entry left keyfreq-key-table)
                (remhash entry keyfreq-key-table)))))))))

(defun keyfreq--log-compact-1 ()
  "Fold the log into the snapshot while the caller holds the lock."
  (let* ((log (keyfreq--log-path))
         (aside (concat log ".compacting-"
                        (format-time-string "%Y%m%d%H%M%S"))))
    (if (not (file-exists-p log))
        t
      ;; The log is moved aside first: from here on every byte is still
      ;; replayable, so writing the snapshot cannot lose them.
      (rename-file log aside t)
      ;; Read the aside until it stops growing: another Emacs may have been
      ;; in the middle of writing when the file was renamed out from under
      ;; it, and that record is sitting at the end of this aside, not in the
      ;; fresh log.
      (let ((read nil) (size 0) (rounds 0))
        ;; Re-read only until the aside stops growing; folding each round
        ;; would apply the same records to the snapshot twice.
        (while (and (< rounds 3)
                    (let ((now (keyfreq--file-size aside)))
                      (and now (/= now size))))
          (setq size (keyfreq--file-size aside)
                read (keyfreq--log-read aside))
          (when (> (cdr read) 0)
            (message "keyfreq: %s had %d unreadable records; dropping them"
                     aside (cdr read)))
          (setq rounds (1+ rounds)))
        ;; One final read closes the gap left by the last growth check.
        (when (file-exists-p aside)
          (setq read (keyfreq--log-read aside)))
        (let ((absorbed 0))
          (when (car read)
            (keyfreq--log-fold (car read) (file-name-nondirectory aside))
            (setq absorbed (length (car read))))
          ;; A writer that opened the log just before the rename still
          ;; holds the old inode and lands its line *after* our last read.
          ;; Give it two quiet moments, and fold only the new tail: folding
          ;; the whole file again would add the absorbed records twice.
          (dotimes (_ 2)
            (sleep-for 0.01)
            (let* ((reread (keyfreq--log-read aside))
                   (total (length (car reread))))
              (when (> total absorbed)
                (keyfreq--log-fold (nthcdr absorbed (car reread))
                                   (file-name-nondirectory aside))
                (setq absorbed total)))))
        (delete-file aside)
        ;; The live log path is not touched here: anything appended after
        ;; the rename belongs to the next save, and deleting it would take
        ;; another Emacs' counters with it.
        ;; The records are in the snapshot now; the in-memory tables are
        ;; one step ahead of the log, and the next save must not resend
        ;; what compaction just folded in.
        (setq keyfreq--char-logged (copy-hash-table keyfreq-char-table)
              keyfreq--key-logged (copy-hash-table keyfreq-key-table))
        t))))

(defun keyfreq--log-compact ()
  "Fold the log into the snapshot.

This is the only operation that needs the lock.  Returning t means the
snapshot is on disk and the log is empty."
  (interactive)
  (let ((log (keyfreq--log-path)))
    (cond
     ((not (file-exists-p log)) t)
     ((not (keyfreq-file-is-unlocked))
      ;; Another Emacs is compacting.  The log is still readable, so
      ;; skipping is safe: nothing waits for the snapshot to be fresh.
      (when (called-interactively-p 'interactive)
        (message "keyfreq: %s is locked; compaction skipped" keyfreq-file-lock))
      nil)
     (t
      (condition-case err
          (keyfreq--with-file-lock #'keyfreq--log-compact-1)
        (error
         (message "keyfreq: compaction failed: %s" (error-message-string err))
         nil))))))

(defvar keyfreq--last-save nil
  "Cons of (RESULT . TIME) from the last `keyfreq-table-save'.

RESULT is t when every counter reached the disk and nil when some are
still in memory.  `keyfreq-diagnose' prints it, because at 3 am the
first question is \"did the save that ran ten minutes ago actually
write?\", and nothing else in the state says so.")

(defun keyfreq-diagnose ()
  "Return, and echo, one screen describing where the counters live.

Every line answers a question that otherwise takes a shell session:

  file      does the file exist, how big is it, how many rows does it hold
  lock      who holds it, is that PID still the process that wrote it
  dense     rows and keys not yet on disk, i.e. what a failed save costs
  last save when it ran and whether it wrote

Call it from `M-x keyfreq-diagnose', or from batch, where the string it
returns is easier to grep than a buffer."
  (interactive)
  (let* ((file (expand-file-name keyfreq-file))
         (owner (keyfreq-file-owner))
         (size (keyfreq--file-size file))
         (log-count (or (keyfreq--log-line-count) 0))
         (lock-text
          (cond
           ((not (file-exists-p keyfreq-file-lock)) "absent")
           ((null owner) "present but unreadable")
           ((eq owner (emacs-pid)) (format "held by this Emacs (PID %d)" owner))
           ((not (memql owner (list-system-processes)))
            (format "stale: PID %d is gone" owner))
           (t (format "held by PID %d (start %s)"
                      owner (or (keyfreq--lock-owner-start) "unrecorded")))))
         (lines
          (list
           (format "keyfreq: state at %s" (format-time-string "%F %T"))
           (format "  file       %s (%s bytes, %d rows)"
                   (cond ((file-exists-p file) file)
                         ((> log-count 0) "not compacted yet, counters live in the log")
                         (t "MISSING"))
                   (or size 0)
                   (hash-table-count keyfreq-table))
           (format "  lock       %s (%s)" keyfreq-file-lock lock-text)
           (format "  log        %d record(s) not folded into the snapshot"
                   log-count)
           (format "  dense      %d dirty mode(s), %d journal entr%s not on disk"
                   keyfreq--fast-dirty-count
                   (length keyfreq--fast-key-journal)
                   (if (= 1 (length keyfreq--fast-key-journal)) "y" "ies"))
           (format "  char table %d entries" (hash-table-count keyfreq-char-table))
           (format "  rollup     %s"
                   (if (keyfreq--rollup-dirty-p)
                       "DIRTY: the file lags behind the archives" "clean"))
           (format "  last save  %s"
                   (if keyfreq--last-save
                       (format "%s, %s"
                               (format-time-string "%F %T"
                                                   (cdr keyfreq--last-save))
                               (if (car keyfreq--last-save)
                                   "wrote every counter"
                                 "FAILED: counters still in memory"))
                     "never ran"))))
         (text (mapconcat #'identity lines "\n")))
    (message "%s" text)
    text))

(defun keyfreq-file-claim-lock ()
  "Create the lock file, holding this process's PID and start time.

Return non-nil when the lock was created.  A nil return means the lock
could not be created at all -- the directory does not exist or is not
writable -- which is a different failure from \"another Emacs holds it\"
and must not be reported as the latter."
  (condition-case err
      (progn
        ;; `create-lockfiles' must be nil here too: Emacs would otherwise
        ;; write its own `.#lock' beside the lock file we are creating, and
        ;; in batch mode that conflict is fatal rather than retried.
        (let ((create-lockfiles nil))
          (write-region (format "%d %s\n" (emacs-pid)
                                (or (keyfreq--process-start (emacs-pid)) ""))
                        nil keyfreq-file-lock nil 'nomessage nil 'excl))
        (setq keyfreq--lock-warned nil)
        t)
    (file-error
     ;; Exclusive creation lost to another Emacs is not a permissions
     ;; problem, and saying "not writable" here sends the reader to
     ;; `ls -ld` on a directory that is perfectly writable.
     (if (file-exists-p keyfreq-file-lock) 'held
       (progn (setq keyfreq--lock-failure (error-message-string err)) 'failed)))))

(defun keyfreq--report-lock-failure ()
  "Say once that the lock file itself cannot be created."
  (unless keyfreq--lock-warned
    (setq keyfreq--lock-warned t)
    (message "keyfreq: cannot create %s: %s"
             keyfreq-file-lock (or keyfreq--lock-failure "unknown error"))))


(defun keyfreq-file-release-lock ()
  "Release the lock file when this process owns it.

The file may already be gone: a stale-lock reclaim in another Emacs, or
an earlier failure in this one, must not make the cleanup path signal
from inside `unwind-protect'."
  (when (eq (keyfreq-file-owner) (emacs-pid))
    (ignore-errors (delete-file keyfreq-file-lock))))


(defun keyfreq-file-is-unlocked ()
  "Return non-nil when no live process holds the lock file.

A lock left behind by a dead process -- or by a process whose PID a
different program has since reused -- is removed rather than keeping
every save skipped for the rest of the session."
  (when (file-exists-p keyfreq-file-lock)
    (when (keyfreq--lock-stale-p)
      ;; Another Emacs may have removed it between the check and the
      ;; delete, which is a win, not an error.
      (ignore-errors (delete-file keyfreq-file-lock))))
  (not (file-exists-p keyfreq-file-lock)))

(defun keyfreq--with-file-lock (function)
  "Call FUNCTION while holding `keyfreq-file-lock'."
  (unless (keyfreq-file-is-unlocked)
    (user-error "Keyfreq file is locked by another Emacs"))
  (let ((claimed (keyfreq-file-claim-lock)))
    (unless (eq claimed t)
      (user-error "%s"
                  (if (eq claimed 'held)
                      (format "%s is held by another Emacs" keyfreq-file-lock)
                    (format "Cannot create %s: %s"
                            keyfreq-file-lock
                            (or keyfreq--lock-failure "unknown error"))))))
  (unless (eq (keyfreq-file-owner) (emacs-pid))
    (user-error "Could not lock %s" keyfreq-file))
  (unwind-protect
      (funcall function)
    (keyfreq-file-release-lock)))


;;; ------------------------------------------------------------------
;;; Persistence
;;; ------------------------------------------------------------------

(defvar keyfreq--corrupt-backup nil
  "Backup file created by the last `keyfreq-table-load' call, if any.")

(defun keyfreq--entry-key-p (key)
  "Return non-nil when KEY looks like a `(major-mode . command)' pair."
  (and (consp key) (symbolp (car key)) (symbolp (cdr key))))

(defun keyfreq--writable-table (table)
  "Return a copy of TABLE keeping only the entries keyfreq wants to keep."
  (let ((copy (make-hash-table :test 'equal
                               :size (max 16 (hash-table-count table)))))
    (maphash (lambda (key count)
               (when (keyfreq--entry-key-p key)
                 (unless (keyfreq-match-p (cdr key))
                   (puthash key count copy))))
             table)
    copy))

(defun keyfreq--reading-coding-system ()
  "Coding system to read `keyfreq-file' with."
  (or keyfreq-coding-system 'undecided))

(defun keyfreq--writing-coding-system (&optional detected)
  "Coding system to write `keyfreq-file' with.
DETECTED is what Emacs found while reading the file; a concrete
coding system wins so that the file keeps its original encoding."
  (if (and detected (not (eq (coding-system-base detected) 'undecided)))
      detected
    (or keyfreq-coding-system 'utf-8-unix)))

(defun keyfreq--file-coding-system (&optional file)
  "Detect the coding system of an existing FILE, default `keyfreq-file'."
  (let ((target (or file keyfreq-file)))
    (when (file-exists-p target)
      (with-temp-buffer
        (condition-case nil
            (progn
              (insert-file-contents target nil 0 65536)
              buffer-file-coding-system)
          (error nil))))))

(defun keyfreq--counter-span (start end)
  "Return the (BEG . END) of the counter token at the tail of START..END.

Return nil when the entry is not laid out the way `prin1' writes
it, so that the caller can fall back to a full rewrite."
  (save-excursion
    (goto-char end)
    (skip-chars-backward " \t\n\r" start)
    (when (and (> (point) start) (eq (char-before) ?\)))
      (goto-char (1- (point)))
      (skip-chars-backward " \t\n\r" start)
      (let ((num-end (point)))
        (skip-chars-backward "0-9" start)
        (when (and (< (point) num-end)
                   (> (point) start)
                   (memq (char-before) '(?\s ?\t ?\n ?\r)))
          (cons (point) num-end))))))

(defun keyfreq--scan-entries ()
  "Index the entries of the current buffer.

Return a cons (INDEX . SEEN).  INDEX maps an entry key to the
buffer span of its counter; SEEN holds every key found in the
file, including the ones whose counter could not be located.

Signal an error when the buffer is not a complete keyfreq list.
Writing an in-place patch into a damaged file would corrupt it
further, so the caller falls back to a full rewrite instead."
  (let ((index (make-hash-table :test 'equal :size 512))
        (seen (make-hash-table :test 'equal :size 512))
        (form nil))
    (goto-char (point-min))
    (skip-chars-forward " \t\n\r")
    (unless (eq (char-after) ?\()
      (error "Keyfreq file does not start with a list"))
    (forward-char 1)                    ; step into the outer list
    (while (progn
             (skip-chars-forward " \t\n\r")
             (not (or (eobp) (eq (char-after) ?\)))))
      (let ((start (point)))
        (setq form (read (current-buffer)))     ; signals on damage
        (when (and (consp form) (consp (car form)) (integerp (cdr form)))
          (puthash (car form) t seen)
          (when (not (gethash (car form) index))
            (let ((span (keyfreq--counter-span start (point))))
              (when span
                (puthash (car form) span index)))))))
    (skip-chars-forward " \t\n\r")
    (unless (eq (char-after) ?\))
      (error "Keyfreq file is not terminated by a closing parenthesis"))
    (cons index seen)))

(defun keyfreq--closing-paren-pos ()
  "Return the position of the `)' that closes the entry list."
  (save-excursion
    (goto-char (point-max))
    (skip-chars-backward " \t\n\r")
    (when (eq (char-before) ?\))
      (1- (point)))))

(defun keyfreq--write-file (contents file &optional coding)
  "Write CONTENTS to FILE atomically, preserving FILE's file modes.

CODING, when non-nil, is the coding system used for the temporary file.
When FILE is a symbolic link the target is replaced, not the link, so
that a dotfile symlinked into a version-controlled directory keeps
working after the first save."
  (let* ((target (expand-file-name file))
         (target (if (file-symlink-p target) (file-truename target) target))
         (dir (file-name-directory target))
         (modes (or (ignore-errors (file-modes target))
                    (logand #o666 (default-file-modes))))
         (coding (or coding keyfreq-coding-system 'utf-8-unix))
         (tmp (make-temp-file (expand-file-name ".keyfreq-" dir) nil ".tmp")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write coding))
            (write-region contents nil tmp nil 'nomessage))
          (when modes (ignore-errors (set-file-modes tmp modes)))
          (condition-case nil
              (rename-file tmp target t)
            ;; Windows refuses to rename onto an existing file.
            (error
             (let ((coding-system-for-write coding))
               (write-region contents nil target nil 'nomessage))
             (ignore-errors (delete-file tmp)))))
      (when (file-exists-p tmp)
        (ignore-errors (delete-file tmp))))))

(defun keyfreq--merge-in-place (pending &optional file)
  "Merge the deltas of PENDING into FILE without regenerating it.

Existing counters are rewritten in place and unknown keys are
appended as new lines.  Signals an error if the file cannot be
patched safely; the caller then falls back to a full rewrite."
  (let* ((target (or file keyfreq-file))
         (updates nil)
        (additions nil)
        (buffer (generate-new-buffer " *keyfreq-merge*" t)))
    (unwind-protect
        (with-current-buffer buffer
          (let ((coding-system-for-read (keyfreq--reading-coding-system)))
            (insert-file-contents target))
          (when (zerop (buffer-size))
            (error "Keyfreq file is empty"))
          (let ((coding (keyfreq--writing-coding-system buffer-file-coding-system)))
            (let* ((scan (keyfreq--scan-entries))
                   (index (car scan))
                   (seen (cdr scan)))
              (maphash
               (lambda (key count)
                 (let ((span (gethash key index)))
                   (cond
                    ((null span)
                     (if (gethash key seen)
                         ;; The entry is in the file but its counter could
                         ;; not be located: fall back to a full rewrite.
                         (error "Cannot locate the counter of %S" key)
                       (push (cons key count) additions)))
                    (t
                     (let* ((old (string-to-number
                                  (buffer-substring-no-properties
                                   (car span) (cdr span))))
                            (new (+ old count)))
                       (unless (= old new)
                         (push (list (car span) (cdr span) (number-to-string new))
                               updates)))))))
               pending)
              ;; Nothing to change means do not touch the file at all, so
              ;; the mtime (and any file watcher) stays quiet.
              (when (or updates additions)
                ;; Rewrite counters from the end of the buffer backwards so
                ;; that the spans taken from the index stay valid.
                (dolist (update (sort updates (lambda (a b) (> (car a) (car b)))))
                  (goto-char (nth 0 update))
                  (delete-region (nth 0 update) (nth 1 update))
                  (insert (nth 2 update)))
                ;; Append keys that are not in the file yet, in a stable
                ;; order, just before the closing parenthesis.
                (when additions
                  (setq additions
                        (sort additions
                              (lambda (a b)
                                (string< (prin1-to-string (car a))
                                         (prin1-to-string (car b))))))
                  (goto-char (or (keyfreq--closing-paren-pos)
                                 (error "Keyfreq file has no closing parenthesis")))
                  (unless (or (bobp) (bolp)) (insert "\n"))
                  (dolist (entry additions)
                    (prin1 (cons (car entry) (cdr entry)) (current-buffer))
                    (insert "\n")))
                (keyfreq--write-file (buffer-string) target coding)))))
      (kill-buffer buffer))))

(defun keyfreq--rollup-dirty-p ()
  "Return non-nil when `keyfreq-file' is known to lag behind the archives."
  (and keyfreq--rollup-dirty
       keyfreq-daily-archive
       (equal keyfreq--rollup-dirty (expand-file-name keyfreq-file))))

(defun keyfreq--log-maintenance ()
  "Repair the rollup and age the daily archives once a day.

Both are background chores that must not run after the append: a
failure here cannot lose a counter, so it only reports."
  (when (keyfreq--rollup-dirty-p)
    (condition-case err
        (keyfreq--rebuild-rollup-locked)
      (error (message "keyfreq: rollup rebuild failed: %s"
                      (error-message-string err)))))
  ;; Compacting is daily work at most, and it never touches today's
  ;; archive, so it cannot race with what this save is writing.  It is
  ;; tried once a day even when it fails, or a broken archive directory
  ;; would be retried on every save.
  (when (and keyfreq-daily-archive
             (or keyfreq-daily-retention keyfreq-monthly-retention)
             (not (equal keyfreq--compact-attempt (keyfreq--daily-date))))
    (setq keyfreq--compact-attempt (keyfreq--daily-date))
    (condition-case err
        (keyfreq--compact-locked keyfreq-daily-retention
                                 keyfreq-monthly-retention)
      (error (message "keyfreq: compaction failed: %s"
                      (error-message-string err))))))

(defun keyfreq--archive-logged-deltas (pending keys)
  "Write the archive views for the deltas in PENDING and KEYS.

PENDING is the leftover of an earlier archive write and KEYS the key
counters of the same save.  The archive is additive, so the same delta
must never be written twice: a failure parks it in
`keyfreq--archive-pending' and the next save writes that leftover, not
the whole in-memory table again.  Nothing here can lose a counter -- the
log already holds them."
  (when keyfreq-daily-archive
    (dolist (job (list (list pending 'keyfreq--archive-pending
                              #'keyfreq--archive-day "counter")
                       (list keys 'keyfreq--archive-keys-pending
                              #'keyfreq--archive-day-keys "key")))
      (let ((delta (nth 0 job))
            (symbol (nth 1 job))
            (writer (nth 2 job)))
        (let ((leftover (or (symbol-value symbol)
                            (set symbol (make-hash-table :test 'equal)))))
          (when (and delta (> (hash-table-count delta) 0))
            (maphash (lambda (key count)
                       (puthash key (+ (gethash key leftover 0) count) leftover))
                     delta))
          ;; A leftover from an earlier failed save is retried here even
          ;; when this save counted nothing: the archive must catch up on
          ;; its own, without waiting for a new key press to arrive.
          (when (> (hash-table-count leftover) 0)
            (condition-case err
                (progn (funcall writer leftover) (clrhash leftover))
              (error
               (message "keyfreq: cannot write the %s archive (%s); will retry next save"
                        (nth 3 job) (error-message-string err))))))))))

(defun keyfreq-table-save (table &optional _mustsave)
  "Append the deltas in TABLE to the log, then clear TABLE.

One line of JSON is written; the snapshot, the all-time files and the
daily views are materialised later, by compaction.  That order is what
makes a crash cost at most the last two seconds: a record that reached
the log is never re-derived from memory again.

MUSTSAVE used to mean “wait for the file lock”.  Appends need no lock --
two Emacsen interleave whole lines on an O_APPEND write -- so the argument
is accepted for compatibility and ignored; only compaction takes the lock.

Return non-nil when the record reached the log, including when there was
nothing to write.  A nil return means the counters are still in memory
only, and the caller must not claim they were saved.  A failed daily
archive does not affect the return value: its deltas wait in
`keyfreq--archive-pending' and the next save writes them."

  ;; Materialise the hot-path counters before deciding whether there is
  ;; anything to write.
  (when (eq table keyfreq-table)
    (keyfreq--fast-flush))
  (keyfreq--log-maintenance)
  (let* ((pending (keyfreq--writable-table table))
         (chars (keyfreq--log-delta keyfreq-char-table keyfreq--char-logged))
         (keys (keyfreq--log-delta keyfreq-key-table keyfreq--key-logged))
         (anything (or (> (hash-table-count pending) 0)
                       (> (hash-table-count chars) 0)
                       (> (hash-table-count keys) 0)))
         (result nil))
    (cond
     ((not anything)
      (clrhash table)
      ;; Even an idle save retries an archive view that failed earlier.
      (keyfreq--archive-logged-deltas nil nil)
      (setq result t))
     ;; The append comes first: one line, the cheapest write in the whole
     ;; path, and the thing that makes the counters durable.  Archives are
     ;; views written afterwards; if they fail their deltas wait in the
     ;; pending tables and the next save writes those, not this delta again.
     ((keyfreq--log-append pending chars keys)
      (clrhash table)
      (keyfreq--archive-logged-deltas pending keys)
      (setq result t))
     (t
      (setq result nil)))
    (when (let ((n (keyfreq--log-line-count)))
            (and n (> n keyfreq-log-compact-records)))
      (keyfreq--log-compact))
    (setq keyfreq--last-save (cons result (current-time)))
    result))


(defun keyfreq-sort-file (&optional filename)
  "Rewrite FILENAME (default `keyfreq-file') with entries sorted by key.

This is a one-off normalisation.  Sorting the file makes later
in-place updates produce minimal, line-aligned diffs."
  (interactive)
  (keyfreq--with-file-lock
   (lambda ()
     (keyfreq--sort-file-locked filename))))

(defun keyfreq--sort-file-locked (&optional filename)
  "Sort FILENAME while holding `keyfreq-file-lock'."
  (let* ((file (expand-file-name (or filename keyfreq-file)))
         (entries nil))
    (unless (file-exists-p file)
      (if (and (null filename)
               (file-exists-p (keyfreq--log-path)))
          ;; The append-only log can hold every counter before the first
          ;; compaction.  Materialise the snapshot here instead of telling
          ;; the user that the table they just saved does not exist.
          (let ((table (make-hash-table :test 'equal)))
            (keyfreq-table-load table)
            (keyfreq--write-table table file))
        (user-error "No such file: %s" file)))
    (with-temp-buffer
      (let ((coding-system-for-read (or keyfreq-coding-system 'undecided)))
        (insert-file-contents file))
      (goto-char (point-min))
      (let ((form (read (current-buffer))))
        (unless (listp form)
          (user-error "Invalid keyfreq list in %s" file))
        (condition-case nil
            (progn
              (read (current-buffer))
              (user-error "Unexpected trailing data in %s" file))
          (end-of-file nil))
        (setq entries form)))
    (unless entries
      (user-error "No entries found in %s" file))
    (let ((content
           (with-temp-buffer
             (insert "(")
             (dolist (entry (sort entries
                                  (lambda (a b)
                                    (string< (prin1-to-string a)
                                             (prin1-to-string b)))))
               (prin1 entry (current-buffer))
               (insert "\n"))
             (insert ")")
             (buffer-string))))
      (keyfreq--write-file content file
                           (keyfreq--writing-coding-system
                            (keyfreq--file-coding-system file)))
      (message "keyfreq: sorted %d entries in %s"
               (length entries) file))))


(defun keyfreq--backup-file (&optional file)
  "Copy FILE (default `keyfreq-file') aside and return the backup name."
  (let* ((source (or file keyfreq-file))
         (base (concat source ".corrupt-"
                       (format-time-string "%Y%m%d-%H%M%S")))
         (name base)
         (i 1))
    (while (file-exists-p name)
      (setq name (format "%s-%d" base (setq i (1+ i)))))
    (copy-file source name t)
    name))

(defun keyfreq--read-counts (file)
  "Return (ENTRIES . DAMAGED) read from FILE.

ENTRIES is a list of ((MODE . COMMAND) . COUNT) in the order FILE holds
them, salvaged as far as it can be read; DAMAGED is non-nil when FILE is
not a complete keyfreq list.  Nothing is written, copied or reported:
callers decide what to do about a damaged file."
  (let ((entries nil)
        (damaged nil))
    (when (file-exists-p file)
      (with-temp-buffer
        (let ((coding-system-for-read (keyfreq--reading-coding-system)))
          (insert-file-contents file))
        (goto-char (point-min))
        ;; The snapshot may carry a header comment naming the absorbed log;
        ;; `read' skips it, so the shape check has to as well.  Done by hand:
        ;; in a mode where `;' is not a comment character `forward-comment'
        ;; would step over nothing at all.
        (while (progn (skip-chars-forward " \t\n\r")
                      (when (eq (char-after) ?\;) (forward-line 1) t)))
        (cond
         ((eobp))                       ; empty file: nothing to load
         ((eq (char-after) ?\()         ; the expected shape
          (forward-char 1)
          (condition-case nil
              (while (progn
                       (skip-chars-forward " \t\n\r")
                       (not (or (eobp) (eq (char-after) ?\)))))
                (push (read (current-buffer)) entries))
            (end-of-file nil)           ; truncated tail: keep the prefix
            (error (setq damaged t)))
          ;; A complete keyfreq list always ends with a parenthesis.
          (save-excursion
            (goto-char (point-max))
            (skip-chars-backward " \t\n\r")
            (unless (eq (char-before) ?\)) (setq damaged t))))
         (t                             ; not a list at all
          (setq damaged t)
          (condition-case nil
              (let ((form (read (current-buffer))))
                ;; Only pairs are entries; a bare symbol is damage, not data.
                (setq entries (and (listp form)
                                   (delq nil (mapcar (lambda (e)
                                                       (and (consp e) e))
                                                     form)))))
            (error nil))))))
    (cons (nreverse entries) damaged)))

(defun keyfreq--add-counts (table entries)
  "Add ENTRIES, a list of ((MODE . COMMAND) . COUNT), to TABLE."
  (dolist (entry entries)
    (let ((count (keyfreq--entry-count entry)))
      (when count
        (unless (keyfreq-match-p (cdr (car entry)))
          (puthash (car entry)
                   (+ (gethash (car entry) table 0) count)
                   table))))))

(defun keyfreq--merge-file-into (table file)
  "Add the counts in FILE to TABLE, salvaging a damaged FILE quietly.

The quiet counterpart of `keyfreq-table-load': a damaged FILE is
salvaged and copied aside, because the snapshot is about to be rewritten
replace it, but nothing is reported -- saving must not pop up a message."
  (let* ((read (keyfreq--read-counts file))
         (entries (car read))
         (damaged (cdr read)))
    (when (and damaged (> (length entries) 0))
      (setq keyfreq--corrupt-backup
            (ignore-errors (keyfreq--backup-file file))))
    (keyfreq--add-counts table entries)))

(defun keyfreq-table-load (table)
  "Load all values from the `keyfreq-file' and add them in the TABLE.
The table is not reset, so the values are appended to the table.
An empty file simply contributes nothing.

A damaged or truncated file is never allowed to destroy the
statistics: the original is copied to
`keyfreq-file.corrupt-<timestamp>' first, and every entry that can
still be read is salvaged.  `keyfreq--corrupt-backup' names the
backup that was created, if any."
  (setq keyfreq--corrupt-backup nil
        keyfreq--load-coerced 0)
  (when (eq table keyfreq-table)
    (keyfreq--fast-flush))
  (let* ((read (keyfreq--read-counts keyfreq-file))
         (entries (car read))
         (damaged (cdr read)))
    (when (and damaged (> (length entries) 0))
      (setq keyfreq--corrupt-backup
            (ignore-errors (keyfreq--backup-file)))
      (message "keyfreq: %s looks damaged; kept a copy in %s and salvaged %d entries"
               keyfreq-file (or keyfreq--corrupt-backup "?") (length entries)))
    (keyfreq--add-counts table entries)
    ;; The snapshot is only half the truth: every save appended a record
    ;; that has not been folded into it yet.
    (keyfreq--log-replay-into table)
    (when (> keyfreq--load-coerced 0)
      ;; Truncated rather than dropped, but the number the user sees is
      ;; not the number the file held: say so instead of rounding in the dark.
      (message "keyfreq: %d counters in %s were not integers; kept them truncated"
               keyfreq--load-coerced keyfreq-file))
    (when (eq table keyfreq-table)
      (keyfreq--load-chars)
      ;; Whatever the two tables now hold is exactly what the disk holds:
      ;; snapshot, sidecars and replayed log.  Marking it here keeps the
      ;; next save from appending those counts a second time.
      (setq keyfreq--char-logged (copy-hash-table keyfreq-char-table)
            keyfreq--key-logged (copy-hash-table keyfreq-key-table)))))


(defcustom keyfreq-autosave-timeout 600
  "How often, in seconds, `keyfreq-table' should be saved.

The timer belongs to `keyfreq-autosave-mode', so setting this value takes
effect only after the mode is enabled again."
  :group 'keyfreq
  :type 'number)

(defvar keyfreq-autosave--timer nil)

;;;###autoload
(define-minor-mode keyfreq-autosave-mode
  "Toggle periodic saving of `keyfreq-table' in the background.

While the mode is on, the table is saved every `keyfreq-autosave-timeout'
seconds and once more when Emacs is killed."
  :global t
  :init-value nil
  :lighter nil
  :keymap nil
  :group 'keyfreq

  (when keyfreq-autosave--timer
    (cancel-timer keyfreq-autosave--timer)
    (setq keyfreq-autosave--timer nil))

  (if keyfreq-autosave-mode
      (progn
        (setq keyfreq-autosave--timer
              (run-at-time t keyfreq-autosave-timeout
                           'keyfreq-autosave--do))
        (add-hook 'kill-emacs-hook 'keyfreq-mustsave--do))
    (keyfreq-mustsave--do)
    ;; `keyfreq-mode' installs the same hook for its own exit flush; only
    ;; drop it when neither mode is left to use it.
    (unless (and (boundp 'keyfreq-mode) keyfreq-mode)
      (remove-hook 'kill-emacs-hook 'keyfreq-mustsave--do))))


(defun keyfreq-autosave--do ()
  "Function executed periodically to save the `keyfreq-table' in `keyfreq-file'."
  (keyfreq-table-save keyfreq-table))


(defun keyfreq-mustsave--do ()
  "Function executed when we close Emacs."
  (keyfreq-table-save keyfreq-table t))


;;;###autoload
(defun keyfreq-save-now ()
  "Save keyfreq data now, and say whether it reached the disk.

Return non-nil on success.  This used to print \"data saved\" whatever
happened, so a full disk or a lock that never freed looked like a
successful save right up to the moment the counters were lost."
  (interactive)
  (if (keyfreq-mustsave--do)
      (progn
        (message "keyfreq: saved into %s" keyfreq-file)
        t)
    (message "keyfreq: NOT saved -- %d counters are still in memory; see the warning above"
             (hash-table-count keyfreq-table))
    nil))

(provide 'keyfreq)

;;; keyfreq.el ends here
