;;; keyfreq-html-tests.el --- ERT suite for the HTML report  -*- lexical-binding: t -*-
;;
;; Run with:
;;
;;   emacs -Q --batch -l test/keyfreq-html-tests.el -f ert-run-tests-batch-and-exit
;;
;; It builds its own fixtures in a temporary directory and never touches
;; your real `keyfreq-file'.

(require 'ert)
;; keyfreq.el is loaded when the tests run, so the byte compiler cannot know
;; the functions they call; the calls are dynamic and work all the same, and
;; a wrong name still fails loudly at run time.
(eval-when-compile
  (when (boundp 'byte-compile-warnings)     ; only while compiling
    (setq byte-compile-warnings
          (remq 'unresolved
                (if (eq byte-compile-warnings t)
                    byte-compile-warning-types
                  byte-compile-warnings)))))
;; The keyfreq options and internals these tests rebind are special
;; variables.  Declaring them here lets the byte compiler bind them
;; dynamically in a compiled copy of this file; keyfreq.el is only
;; loaded when the tests run, which is too late for the compiler.
(defvar keyfreq--git)
(defvar keyfreq--git-repo)
(defvar keyfreq--git-versions)
(defvar keyfreq--history-snapshots)
(defvar keyfreq-daily-directory)
(defvar keyfreq-file)
(defvar keyfreq-folder)
(defvar keyfreq-html--last-temp-report)
(defvar keyfreq-html-history)
(defvar keyfreq-key-file)

(require 'cl-lib)

(defvar kfh-here (file-name-directory
                  (expand-file-name (or load-file-name buffer-file-name))))

(defvar kfh-el (expand-file-name "../keyfreq.el" kfh-here))

(defvar kfh-tmp (make-temp-file "keyfreq-html-tests-" t))

(defun kfh-slurp (file)
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8-unix)) (insert-file-contents file))
    (buffer-string)))

(defun kfh-fixture (entries)
  "Write ENTRIES (a list of ((mode . cmd) . count)) as `keyfreq-file'."
  (let ((file (make-temp-file (expand-file-name "log-" kfh-tmp))))
    (with-temp-file file
      (insert "(")
      (dolist (e entries) (prin1 e (current-buffer)) (insert "\n"))
      (insert ")"))
    file))

(defun kfh-ids (html)
  (let ((ids nil) (p 0))
    (while (string-match " id=\"\\([^\"]*\\)\"" html p)
      (push (match-string 1 html) ids) (setq p (match-end 0)))
    ids))

(defun kfh-hrefs (html)
  (let ((hrefs nil) (p 0))
    (while (string-match " href=\"#\\([^\"]*\\)\"" html p)
      (push (match-string 1 html) hrefs) (setq p (match-end 0)))
    hrefs))

(load kfh-el nil t)

(unless (fboundp 'keyfreq--html-escape)
  (error "keyfreq.el did not load from %s" kfh-el))

(setq keyfreq-folder (expand-file-name ".." kfh-here))

(ert-deftest keyfreq-html-escaping-helpers ()
  "escaping helpers"
  (should
   (equal "a&amp;b&lt;c&gt;d&quot;e" (keyfreq--html-escape "a&b<c>d\"e")))
  (should (equal "org-return" (keyfreq--html-escape 'org-return)))
  (should (equal "57,708" (keyfreq--html-number 57708)))
  (should (equal "999" (keyfreq--html-number 999)))
  (should
   (equal "benchmark-init-tree-mode"
          (let ((used (make-hash-table :test 'equal)))
            (keyfreq--html-id "benchmark-init/tree-mode" used))))
  (should
   (let ((used (make-hash-table :test 'equal)))
     (not
      (equal (keyfreq--html-id "a/b-mode" used)
             (keyfreq--html-id "a-b-mode" used)))))
)

(ert-deftest keyfreq-html-recorded-key-attributes-preserve-separators ()
  "recorded key attributes preserve separator characters"
  (should
   (equal " data-keys=\"[[&quot;|&quot;,2],[&quot;C-n&quot;,3]]\""
          (keyfreq--html-keys-attr '(("|" . 2) ("C-n" . 3)))))
)

(ert-deftest keyfreq-html-shortcuts-resolved-in-the-mode-keymap ()
  "shortcuts are resolved in the mode's own keymap"
  (require 'dired)
  (should (keymapp (keyfreq--mode-keymap 'dired-mode)))
  (should
   (equal (list global-map) (keyfreq--mode-keymaps 'no-such-mode)))
  (should (equal "" (keyfreq--where-is-string 'dired-toggle-marks nil)))
  (should
   (string-match-p "\\`t"
                   (keyfreq--where-is-string 'dired-toggle-marks
                                             (keyfreq--mode-keymap
                                              'dired-mode))))
  (should
   (progn
     (require 'org)
     (string-match-p "\\`RET"
                     (keyfreq--where-is-string 'org-return
                                               (keyfreq--mode-keymap
                                                'org-mode)))))
)

(ert-deftest keyfreq-html-pseudo-bindings-never-reach-the-report ()
  "pseudo bindings and unprintable keys never reach the report"
  (should
   (not
    (string-match-p "menu-bar"
                    (keyfreq--where-is-string 'save-buffer nil))))
  (should
   (equal "(unbound key)" (keyfreq--where-is-string 'undefined nil)))
  (let*
      ((log (kfh-fixture '(((dired-mode . dired-toggle-marks) . 9))))
       (keyfreq-file log) (out (expand-file-name "pseudo.html" kfh-tmp)))
    (require 'dired) (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (equal html
              (decode-coding-string (encode-coding-string html 'utf-8)
                                    'utf-8)))
      (should
       (not (string-match-p "data-count=\"9\">[^<]*menu-bar" html)))
      (should (string-match-p "data-count=\"9\">t" html)))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-report-is-well-formed-and-self-contained ()
  "report is a well formed, self-contained document"
  (let*
      ((log
        (kfh-fixture
         '(((fundamental-mode . next-line) . 57708)
           ((fundamental-mode . save-buffer) . 3200)
           ((org-mode . org-return) . 12))))
       (keyfreq-file log) (out (expand-file-name "report.html" kfh-tmp))
       (html nil))
    (keyfreq-html-v2 out nil) (setq html (kfh-slurp out))
    (should
     (string-prefix-p "<!DOCTYPE html>\n<html lang=\"en\">\n<head>" html))
    (should (string-match-p "<meta charset=\"utf-8\">" html))
    (should (string-match-p "<title>Keyfreq Report" html))
    (should
     (< (string-match-p "<head>" html) (string-match-p "<body>" html)))
    (should (string-match-p "<style>" html))
    (should (string-match-p "<script>" html))
    (should (string-match-p "canvas\\[hidden\\]" html))
    (should
     (not
      (string-match-p "\\(src\\|href\\)=\"[^\"]*\\.\\(js\\|css\\)\""
                      html)))
    (should (not (string-match-p "<xmp" html)))
    (should (string-match-p ">57,708<" html))
    (should (string-match-p "<td data-count=\"57708\">" html))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-exactly-one-heat-map ()
  "there is exactly one heat map, driven by a mode menu"
  (let*
      ((log
        (kfh-fixture
         '(((org-mode . next-line) . 40)
           ((dired-mode . dired-toggle-marks) . 7))))
       (keyfreq-file log) (out (expand-file-name "card.html" kfh-tmp)))
    (require 'dired) (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (= 1
          (let ((n 0) (p 0))
            (while (string-match "<canvas id=\"heatmap\"" html p)
              (setq n (1+ n) p (match-end 0)))
            n)))
      (should (string-match-p "id=\"mode-select\"" html))
      (should
       (and (string-match-p "<option value=\"all\">" html)
            (string-match-p "<option value=\"org-mode\">" html)
            (string-match-p "<option value=\"dired-mode\">" html)))
      (should (string-match-p "id=\"scale-select\"" html))
      (should (not (string-match-p "<canvas></canvas>" html))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-tables-are-sortable ()
  "tables are sortable by command, shortcut and count"
  (let*
      ((log
        (kfh-fixture
         '(((org-mode . next-line) . 7) ((org-mode . save-buffer) . 2))))
       (keyfreq-file log)
       (out (expand-file-name "sortable.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (dolist (key '("count" "percent" "command" "shortcut"))
        (should
         (string-match-p (format "class=\"sort\" data-sort=\"%s\"" key)
                         html)))
      (should (string-match-p "aria-sort=\"descending\"" html))
      (should
       (and (string-match-p "id=\"mode-select\"" html)
            (not (string-match-p "id=\"mode-order\"" html))))
      (should
       (and (string-match-p "data-mode=\"all\"" html)
            (string-match-p "data-mode=\"org-mode\"" html))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-recorded-keys-win-over-resolving ()
  "recorded keys win over resolving the command"
  (let*
      ((log
        (kfh-fixture
         '(((org-mode . self-insert-command) . 100)
           ((org-mode . next-line) . 15))))
       (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
       (out (expand-file-name "keys.html" kfh-tmp)))
    (with-temp-file keyfreq-key-file
      (insert "(((org-mode self-insert-command \"a\") . 60)\n"
              " ((org-mode self-insert-command \"b\") . 40)\n"
              " ((org-mode next-line \"C-n\") . 10)\n"
              " ((org-mode next-line \"<down>\") . 5))"))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (string-match-p
        "data-keys=\"\\[\\[&quot;a&quot;,60\\],\\[&quot;b&quot;,40\\]\\]\""
        html))
      (should
       (string-match-p
        "data-keys=\"\\[\\[&quot;C-n&quot;,10\\],\\[&quot;&lt;down&gt;&quot;,5\\]\\]\""
        html))
      (should (string-match-p ">a, b</td>" html)))
    (delete-file log) (delete-file keyfreq-key-file) (delete-file out))
)

(ert-deftest keyfreq-html-keymap-is-resolved-without-recorded-keys ()
  "without recorded keys the keymap is resolved as before"
  (let*
      ((log (kfh-fixture '(((org-mode . next-line) . 9))))
       (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
       (out (expand-file-name "nokeys.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (not (string-match-p "<td data-count=\"[0-9]+\" data-keys=" html)))
      (should (string-match-p "data-count=\"9\">C-n" html)))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-no-archives-means-no-period-menu ()
  "no archives and no history means no period menu and no data blob"
  (let*
      ((log (kfh-fixture '(((org-mode . next-line) . 3))))
       (keyfreq-file log) (out (expand-file-name "nohist.html" kfh-tmp)))
    (let
        ((keyfreq-html-history nil)
         (keyfreq-daily-directory
          (expand-file-name "no-such-days" kfh-tmp)))
      (keyfreq-html-v2 out nil))
    (let ((html (kfh-slurp out)))
      (should (not (string-match-p "id=\"keyfreq-data\"" html)))
      (should (not (string-match-p "id=\"period-select\"" html)))
      (should (string-match-p "id=\"mode-select\"" html)))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-report-does-not-depend-on-git ()
  "nothing in the report depends on git"
  (let ((source (kfh-slurp kfh-el)))
    (should
     (not
      (or (fboundp 'keyfreq--git) (fboundp 'keyfreq--git-repo)
          (fboundp 'keyfreq--git-versions)
          (fboundp 'keyfreq--history-snapshots))))
    (should (not (string-match-p "(git\\b" source)))
    (should (not (string-match-p "\"git\"" source))))
)

(ert-deftest keyfreq-html-year-periods-come-from-the-archives ()
  "year periods come from the archives, own counts and in order"
  (let*
      ((dir (make-temp-file "kfh-months-" t))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (log (kfh-fixture '(((org-mode . next-line) . 30))))
       (keyfreq-file log))
    (make-directory keyfreq-daily-directory t)
    (dolist
        (cell
         '(("2026-08-30" . 5) ("2026-09-02" . 4) ("2026-09-30" . 3)))
      (with-temp-file
          (expand-file-name (concat (car cell) ".log")
                            keyfreq-daily-directory)
        (insert "(((org-mode . next-line) . "
                (number-to-string (cdr cell)) ")\n)")))
    (let*
        ((snapshots (keyfreq--archive-snapshots log))
         (year (assoc "2026" snapshots)) (now (assoc "now" snapshots)))
      (should (equal '("now" "2026") (mapcar #'car snapshots)))
      (should
       (= 12
          (gethash '(org-mode . next-line)
                   (keyfreq--snapshot-count year))))
      (should
       (= 30
          (gethash '(org-mode . next-line) (keyfreq--snapshot-count now)))))
    (with-temp-file
        (expand-file-name ".baseline.log" keyfreq-daily-directory)
      (insert "(((org-mode . next-line) . 100)\n)"))
    (should
     (= 112
        (gethash '(org-mode . next-line)
                 (keyfreq--snapshot-count
                  (assoc "2026" (keyfreq--archive-snapshots log))))))
    (delete-directory dir t) (delete-file log))
)

(ert-deftest keyfreq-html-period-carries-its-own-keys ()
  "a period carries the keys pressed during it, not the all-time split"
  (let*
      ((dir (make-temp-file "kfh-periodkeys-" t))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (log (kfh-fixture '(((org-mode . next-line) . 10))))
       (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
       (out (expand-file-name "periodkeys.html" kfh-tmp)))
    (make-directory keyfreq-daily-directory t)
    (with-temp-file (keyfreq--daily-file)
      (insert "(((org-mode . next-line) . 10)\n)"))
    (with-temp-file (keyfreq--key-daily-file)
      (insert
       "(((org-mode next-line \"C-n\") . 6)\n ((org-mode next-line \"<down>\") . 4)\n)"))
    (with-temp-file keyfreq-key-file
      (insert "(((org-mode next-line \"C-n\") . 1)\n)"))
    (let*
        ((snapshots (keyfreq--report-snapshots log))
         (today (assoc "today" snapshots))
         (payload (keyfreq--history-payload snapshots)))
      (should (not (null today)))
      (should
       (= 6
          (gethash (list 'org-mode 'next-line "C-n")
                   (keyfreq--snapshot-keys today))))
      (should
       (= 4
          (gethash (list 'org-mode 'next-line "<down>")
                   (keyfreq--snapshot-keys today))))
      (should (> (length (nth 4 payload)) 0))
      (should
       (and (member "C-n" (nth 3 payload))
            (member "<down>" (nth 3 payload))))
      (should
       (cl-every
        (lambda (row)
          (and (< (nth 1 row) (length (nth 1 payload)))
               (< (nth 2 row) (length (nth 1 payload)))
               (< (nth 3 row) (length (nth 3 payload)))))
        (nth 4 payload))))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should (string-match-p "\"keyRows\":\\[" html))
      (should (string-match-p "\"keyNames\":\\[" html))
      (should (string-match-p "u003cdown.u003e" html))
      (should (not (string-match-p "\"keyNames\":\\[[^]]*<" html))))
    (delete-directory dir t) (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-period-without-keys-falls-back ()
  "a period without recorded keys falls back to the all-time split"
  (let*
      ((dir (make-temp-file "kfh-nokeys-" t))
       (keyfreq-daily-directory (expand-file-name "days" dir))
       (log (kfh-fixture '(((org-mode . next-line) . 10))))
       (keyfreq-file log))
    (make-directory keyfreq-daily-directory t)
    (with-temp-file (keyfreq--daily-file)
      (insert "(((org-mode . next-line) . 10)\n)"))
    (let ((today (assoc "today" (keyfreq--report-snapshots log))))
      (should (not (null today)))
      (should
       (= 10
          (gethash '(org-mode . next-line)
                   (keyfreq--snapshot-count today))))
      (should (zerop (hash-table-count (keyfreq--snapshot-keys today))))
      (should (hash-table-p (keyfreq--snapshot-keys today))))
    (delete-directory dir t) (delete-file log))
)

(ert-deftest keyfreq-html-mode-names-are-escaped ()
  "mode names are escaped everywhere they appear"
  (let*
      ((weird (intern (concat "weird<mode>&" "\"" "name")))
       (log (kfh-fixture (list (cons (cons weird 'next-line) 11))))
       (keyfreq-file log) (out (expand-file-name "weird.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (string-match-p "data-mode=\"weird&lt;mode&gt;&amp;&quot;name\""
                       html))
      (should
       (string-match-p ">weird&lt;mode&gt;&amp;&quot;name</h2>" html))
      (should (not (string-match-p "weird<mode>" html))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-anchors-resolve-and-ids-are-unique ()
  "anchors resolve and ids are unique"
  (let*
      ((log
        (kfh-fixture
         '(((org-mode . org-return) . 5) ((text-mode . next-line) . 3)
           ((fundamental-mode . save-buffer) . 1))))
       (keyfreq-file log)
       (out (expand-file-name "anchors.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let*
        ((html (kfh-slurp out)) (ids (kfh-ids html))
         (hrefs (kfh-hrefs html)))
      (should (not (string-match-p "<nav class=\"header\"" html)))
      (should (cl-every (lambda (h) (member h ids)) hrefs))
      (should
       (= (length ids) (length (delete-dups (copy-sequence ids))))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-mode-name-with-a-slash-is-safe ()
  "a mode name containing / does not break anything"
  (let*
      ((log
        (kfh-fixture
         '(((benchmark-init/tree-mode . save-buffer) . 7)
           ((benchmark-init/tree-mode . keyboard-quit) . 2))))
       (keyfreq-file log) (out (expand-file-name "slash.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should
       (string-match-p "data-mode=\"benchmark-init/tree-mode\"" html))
      (should
       (not (string-match-p "id=\"benchmark-init/tree-mode\"" html)))
      (should
       (not (string-match-p "id=\"benchmark-init/tree-mode\"" html))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-html-v1-declares-its-encoding ()
  "keyfreq-html (v1) also declares its encoding"
  (let*
      ((log (kfh-fixture '(((org-mode . org-return) . 3))))
       (keyfreq-file log) (out (expand-file-name "v1.html" kfh-tmp)))
    (keyfreq-html out t)
    (let ((html (kfh-slurp out)))
      (should (string-prefix-p "<!DOCTYPE html>" html))
      (should (string-match-p "<meta charset=\"utf-8\">" html))
      (should (string-match-p "<title>" html))
      (should (not (string-match-p "<a name=" html))))
    (delete-file log) (delete-file out))
)

(ert-deftest keyfreq-html-previous-temp-report-is-cleaned-up ()
  "the previous temporary report is cleaned up"
  (let*
      ((log (kfh-fixture '(((org-mode . org-return) . 1))))
       (keyfreq-file log) (first nil) (second nil))
    (setq first (keyfreq-html-v2 nil nil))
    (should (file-exists-p first))
    (setq second (keyfreq-html-v2 nil nil))
    (should (file-exists-p second)) (should (not (file-exists-p first)))
    (should
     (let ((named (expand-file-name "named.html" kfh-tmp)))
       (keyfreq-html-v2 named nil)
       (and (file-exists-p named)
            (not (equal keyfreq-html--last-temp-report named)))))
    (delete-file log))
)

;; The fixtures live in a temporary directory, and the tests run after this
;; file has been loaded, so the directory is removed on exit.
(add-hook 'kill-emacs-hook
          (lambda ()
            (when (file-directory-p kfh-tmp)
              (ignore-errors (delete-directory kfh-tmp t)))))

(ert-deftest keyfreq-html-script-stays-inside-the-document ()
  "The renderer is loaded inside body, before the closing tags."
  (let ((log (kfh-fixture (list (cons (cons 'org-mode 'next-line) 4))))
        (html nil))
    (let ((keyfreq-file log)
          (out (expand-file-name "script-placement.html" kfh-tmp)))
      (keyfreq-html-v2 out nil)
      (setq html (kfh-slurp out))
      (let* ((script (string-match "<script>" html))
             (body (string-match "</body>" html))
             (end (string-match "</html>" html))
             (end-pos (match-end 0)))
        (should script)
        (should body)
        (should end)
        (should (< script body))
        (should (<= end-pos (length html)))
        (should (string-match-p "</body>\n</html>\n\\'" html)))
      (delete-file out))
    (delete-file log)))

(ert-deftest keyfreq-html-sections-have-deep-link-ids ()
  "Every mode section can be linked to, and the ids stay unique."
  (let ((log (kfh-fixture (list (cons (cons 'org-mode 'next-line) 4)
                                (cons (cons 'text-mode 'forward-char) 2))))
        (html nil))
    (let ((keyfreq-file log)
          (out (expand-file-name "section-ids.html" kfh-tmp)))
      (keyfreq-html-v2 out nil)
      (setq html (kfh-slurp out))
      (should (string-match-p "id=\"anchor-all-modes\"" html))
      (should (string-match-p "id=\"anchor-org-mode\"" html))
      (should (string-match-p "id=\"anchor-text-mode\"" html))
      (should (= (length (kfh-ids html))
                 (length (delete-dups (kfh-ids html)))))
      (delete-file out))
    (delete-file log)))

(ert-deftest keyfreq-html-empty-shortcuts-hide-the-column ()
  "No binding data means no 36% shortcut column full of dashes."
  (let ((log (kfh-fixture (list (cons (cons 'text-mode 'zzz-unbound-command) 8))))
        (html nil))
    (let ((keyfreq-file log)
          (out (expand-file-name "no-shortcuts.html" kfh-tmp)))
      (keyfreq-html-v2 out nil)
      (setq html (kfh-slurp out))
      (should (string-match-p "<table class=\"no-shortcuts\">" html))
      (should (string-match-p "table.no-shortcuts th:nth-child(4)" html))
      (should (string-match-p "<col style=\"width:12%\"><col style=\"width:10%\"><col></colgroup>" html))
      (delete-file out))
    (delete-file log)))

(ert-deftest keyfreq-html-canvas-has-a-text-alternative ()
  "The heat map is labelled, lists its top keys, and offers a filter."
  (let ((log (kfh-fixture (list (cons (cons 'org-mode 'next-line) 4)
                                (cons (cons 'org-mode 'self-insert-command)
                                      40))))
        (keyfile nil)
        (html nil))
    (let ((keyfreq-file log)
          (keyfreq-key-file (concat log ".keys"))
          (out (expand-file-name "a11y.html" kfh-tmp)))
      (setq keyfile keyfreq-key-file)
      (with-temp-file keyfile
        (insert "(((org-mode self-insert-command \"a\") . 40)\n"
                " ((org-mode next-line \"C-n\") . 4))"))
      (keyfreq-html-v2 out nil)
      (setq html (kfh-slurp out))
      (should (string-match-p "role=\"img\"" html))
      (should (string-match-p "aria-label=\"Keyboard heat map" html))
      (should (string-match-p "id=\"top-keys\"" html))
      (should (string-match-p "id=\"press-coverage\"" html))
      (should (string-match-p "id=\"command-filter\"" html))
      (should (string-match-p "aria-live=\"polite\"" html))
      (should (string-match-p ">Your browser does not support canvas.<" html))
      (should-not (string-match-p "compactNumber" html))
      (should (string-match-p "Math.round(pair\\[1\\] \\* scale)" html))
      (should (string-match-p "focusValue.toLocaleString()" html))
      (should (string-match-p "relative scale" html))
      (should-not (string-match-p "print the number" html))
      (should-not (string-match-p "skipbar" html))
      (delete-file out)
      (delete-file keyfile))
    (delete-file log)))

(ert-deftest keyfreq-html-sparse-shortcuts-narrow-the-column ()
  "A few bindings get a narrow column, not a third of the page."
  (let* ((bound '(next-line forward-char backward-char kill-line))
         (entries (mapcar (lambda (i)
                            (cons (if (<= i 4)
                                      (nth (1- i) bound)
                                    (intern (format "cmd-%d" i)))
                                  1))
                          (number-sequence 1 20)))
         (list (cons 20 entries))
         (shortcut (lambda (command)
                     (if (memq command bound) "C-x" "")))
         (html (keyfreq--html-table-cell list shortcut (lambda (_command) ""))))
    (should (string-match-p "class=\"sparse-shortcuts\"" html))
    (should-not (string-match-p "class=\"no-shortcuts\"" html))
    (should (string-match-p "width:20%" html))))

(ert-deftest keyfreq-html-dark-mode-keeps-text-readable ()
  "Dark mode must not paint headings or shortcut cells in near-black."
  (let ((css (with-temp-buffer
               (insert-file-contents
                (expand-file-name "style.css" (file-name-directory kfh-el)))
               (buffer-string))))
    (should (string-match-p "h2[ \t\n]*{[^}]*color:[ \t]*#e8e8ea" css))
    (should (string-match-p "tbody td:nth-child(4)[^}]*color:[ \t]*#d6d6dc" css))))

(ert-deftest keyfreq-html-bare-event-binding-is-described ()
  "A single-event binding can arrive as a bare symbol, not a vector."
  (should (equal "<down>" (keyfreq--describe-keys 'down)))
  (should-not (keyfreq--pseudo-binding-p 'down))
  ;; A list of keymaps is still handed to `where-is-internal' verbatim,
  ;; so its bare-symbol shapes must survive.
  (cl-letf (((symbol-function 'where-is-internal)
             (lambda (&rest _) '(down))))
    (should (equal "&lt;down&gt;"
                   (keyfreq--where-is-string 'next-line (list global-map)))))
  (cl-letf (((symbol-function 'where-is-internal)
             (lambda (&rest _) '(menu-bar))))
    (should (equal "" (keyfreq--where-is-string 'next-line (list global-map)))))
  ;; The reverse index sees the same event as a one-element vector.
  (let ((map (make-sparse-keymap)))
    (define-key map [down] 'keyfreq-html-test-unbound-command)
    (should (equal "&lt;down&gt;"
                   (keyfreq--where-is-string
                    'keyfreq-html-test-unbound-command map)))))

;;; The graph is drawn by script.js from a tab-separated data island, so
;;; the tests check what the writer emits, not a finished layout.

(ert-deftest keyfreq-html-index-matches-where-is-internal ()
  "The reverse index must answer exactly what `where-is-internal' answers.

The index is a cache over the keymaps, so its only defensible contract is
agreement with the function it replaced: same sequences, same order of
search (own map, then parents, then `global-map'), for every level of a
parent chain and for a command that only `global-map' binds."
  (let* ((command (make-symbol "keyfreq-html-test-command"))
         (grand (make-sparse-keymap))
         (parent (make-sparse-keymap))
         (mode-map (make-sparse-keymap)))
    (define-key grand "\C-ca" command)
    (define-key parent "\C-cb" command)
    (set-keymap-parent parent grand)
    (set-keymap-parent mode-map parent)
    (define-key mode-map "\C-cc" command)
    (cl-flet ((sequences (fn map)
                (sort (mapcar #'key-description (funcall fn command map))
                      #'string<)))
      (let ((keyfreq--keymap-index-cache (make-hash-table :test 'eq)))
        (dolist (map (list mode-map parent grand))
          (should (equal (sequences #'where-is-internal map)
                         (sequences #'keyfreq--where-is-sequences map)))
          ;; Second call comes from the cache and must not drift.
          (should (equal (sequences #'where-is-internal map)
                         (sequences #'keyfreq--where-is-sequences map))))
        ;; A mode keymap that binds nothing still reaches `global-map'.
        (should (equal (sort (mapcar #'key-description
                                     (where-is-internal 'next-line mode-map))
                             #'string<)
                       (sort (mapcar #'key-description
                                     (keyfreq--where-is-sequences
                                      'next-line mode-map))
                             #'string<)))))))

(ert-deftest keyfreq-html-graph-rows-carry-counts ()
  "one record per mode and per node"
  (with-temp-buffer
    (keyfreq--html-graph-rows
     '((org-mode 40 (("中" 3 char "self-insert-command")
                     ("foo" 5 command nil))
        1)))
    (should (equal (concat "M\torg-mode\t40\t\n"
                           "C\torg-mode\t3\t中\tself-insert-command\n"
                           "K\torg-mode\t5\tfoo\t\n")
                   (buffer-string)))))

(ert-deftest keyfreq-html-graph-shows-chars-and-unbound-commands ()
  "typed characters and unbound commands hang off their major mode"
  (let*
      ((log
        (kfh-fixture
         '(((org-mode . self-insert-command) . 4)
           ((org-mode . keyfreq-unbound-example) . 5)
           ((org-mode . next-line) . 9))))
       (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
       (out (expand-file-name "graph.html" kfh-tmp)))
    (with-temp-file keyfreq-key-file
      (insert "(((org-mode self-insert-command \"中\") . 3)\n"
              " ((org-mode self-insert-command \"文\") . 1))"))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should (string-match-p "id=\"unbound-card\"" html))
      (should (> (string-match-p "id=\"unbound-card\"" html)
                 (string-match-p "id=\"heatmap-card\"" html)))
      ;; the canvas the force layout draws on, with a tooltip and a data island
      (should (string-match-p "<canvas[^>]*id=\"unbound-graph\"" html))
      (should (string-match-p "<canvas[^>]*role=\"img\"" html))
      (should (string-match-p "id=\"graph-tip\"" html))
      (should (string-match-p "id=\"graph-data\"" html))
      ;; the card can be narrowed to a period; the note shows when that
      ;; period has nothing beyond the keyboard
      (should (string-match-p "id=\"graph-period-empty\" hidden" html))
      ;; a typed character is its own node, carrying its presses
      (should (string-match-p "^C\torg-mode\t3\t中\tself-insert-command$" html))
      (should (string-match-p "^C\torg-mode\t1\t文\tself-insert-command$" html))
      ;; a command with no key binding is a node too
      (should (string-match-p "^K\torg-mode\t5\tkeyfreq-unbound-example\t$" html))
      ;; the command that typed them carries the characters
      (should (string-match-p "^K\torg-mode\t4\tself-insert-command\t$" html))
      ;; the mode itself is the hub the nodes hang off
      (should (string-match-p "^M\torg-mode\t" html))
      ;; a bound command belongs to the heat map, not the graph
      (should-not (string-match-p "^K\torg-mode\t[0-9]+\tnext-line$" html))
      ;; no server-side layout survives in the page
      (should-not (string-match-p "class=\"graph-svg\"" html)))
    (delete-file log) (delete-file keyfreq-key-file) (delete-file out)))

(ert-deftest keyfreq-html-graph-empty-state ()
  "with nothing outside the keyboard the card says so"
  (let*
      ((log (kfh-fixture '(((org-mode . next-line) . 9))))
       (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
       (out (expand-file-name "graph-empty.html" kfh-tmp)))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should (string-match-p "id=\"unbound-card\"" html))
      (should (string-match-p "id=\"unbound-empty\"" html))
      (should-not (string-match-p "id=\"unbound-graph\"" html)))
    (delete-file log) (delete-file out)))

(ert-deftest keyfreq-html-graph-reads-presses-not-yet-compacted ()
  "characters typed since the last compaction are still drawn"
  (let* ((log (kfh-fixture '(((org-mode . self-insert-command) . 3))))
         (keyfreq-file log)
         (keyfreq-key-file (concat log ".keys"))
         (keyfreq-key-table (make-hash-table :test 'equal))
         (out (expand-file-name "graph-journal.html" kfh-tmp)))
    ;; the snapshot was compacted long ago; this press lives only in memory
    (puthash '(org-mode self-insert-command "测") 2 keyfreq-key-table)
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should (string-match-p "^C\torg-mode\t2\t测\tself-insert-command$" html)))
    (delete-file log) (delete-file out)))

(ert-deftest keyfreq-html-graph-keeps-characters-under-command-load ()
  "the graph has no cap: every character and unbound command is drawn"
  (let* ((entries '(((org-mode . self-insert-command) . 2)))
         (i 0)
         (log nil) (keyfreq-key-file nil) (out (expand-file-name "graph-heavy.html" kfh-tmp)))
    (dotimes (_ 20)
      (setq i (1+ i))
      (push (cons (cons 'org-mode (intern (format "kfh-unbound-%d" i))) 100)
            entries))
    (setq log (kfh-fixture entries)
          keyfreq-file log
          keyfreq-key-file (concat log ".keys"))
    (with-temp-file keyfreq-key-file
      (insert "(((org-mode self-insert-command \"中\") . 2))"))
    (keyfreq-html-v2 out nil)
    (let ((html (kfh-slurp out)))
      (should (string-match-p "^C\torg-mode\t2\t中\tself-insert-command$" html))
      ;; no truncation notice: nothing is dropped
      (should-not (string-match-p "Only the busiest" html))
      (should-not (string-match-p "quieter .* not drawn" html))
      (dotimes (n 20)
        (should (string-match-p
                 (format "^K\torg-mode\t100\tkfh-unbound-%d\t$" (1+ n))
                 html))))
    (delete-file log) (delete-file keyfreq-key-file) (delete-file out)))

(ert-deftest keyfreq-html-character-table-sums-self-insert-characters ()
  "one row per character typed by a self-insert command, named keys excluded"
  (let* ((log (kfh-fixture '(((org-mode . self-insert-command) . 10)
                             ((org-mode . org-self-insert-command) . 2)
                             ((org-mode . next-line) . 5))))
         (keyfreq-file log) (keyfreq-key-file (concat log ".keys"))
         (out (expand-file-name "chars.html" kfh-tmp)))
    (with-temp-file keyfreq-key-file
      (insert "(((org-mode self-insert-command \"中\") . 3)\n"
              " ((org-mode self-insert-command \"a\") . 2)\n"
              " ((org-mode self-insert-command \"SPC\") . 4)\n"
              " ((org-mode org-self-insert-command \"文\") . 1)\n"
              " ((org-mode next-line \"C-n\") . 5))"))
    (keyfreq-html-v2 out nil)
    (let* ((html (kfh-slurp out))
           (start (string-match-p "id=\"char-card\"" html))
           (end (string-match-p "</section>" html start))
           (section (substring html start end)))
      ;; the table sits below the mode tables
      (should (> start (string-match-p "id=\"anchor-all-modes\"" html)))
      (should (string-match-p "id=\"char-table\"" section))
      ;; the count lives in the first column, so `sortValue' can find it
      (should (string-match-p "<td data-count=\"4\">4</td><td>40.00%</td><td>␣</td>" section))
      (should (string-match-p "<td data-count=\"3\">3</td><td>30.00%</td><td>中</td>" section))
      (should (string-match-p "<td data-count=\"2\">2</td><td>20.00%</td><td>a</td>" section))
      (should (string-match-p "<td data-count=\"1\">1</td><td>10.00%</td><td>文</td>" section))
      ;; rows are written most typed first
      (should (< (string-match-p "40.00%" section)
                 (string-match-p "30.00%" section)))
      ;; named keys are not characters: C-n stays a shortcut
      (should-not (string-match-p "C-n" section))
      ;; a remapped self-insert command is included, and the space bar has
      ;; a visible label instead of SPC
      (should-not (string-match-p "SPC" section))
      (should (string-match-p "data-sort=\"command\">Character" section))
      (should (string-match-p "aria-sort=\"descending\"" section)))
    (delete-file log) (delete-file keyfreq-key-file) (delete-file out)))
