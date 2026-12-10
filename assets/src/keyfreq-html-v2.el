;; -*- lexical-binding: t -*-
;; 只读生成 keyfreq HTML 报告，用于重画 assets/keyfreq-html-v2.png。
;; 配置照抄 ~/.emacs.d/package.org 的 keyfreq use-package 块。
;; 不启用 keyfreq-mode / keyfreq-autosave-mode，因此不装钩子、不建 timer、不落盘。

(setq user-emacs-directory "/Users/suliveevil/.emacs.d/")
;; 与 early-init.el:68 一致：keyfreq.elc 比 keyfreq.el 旧，必须加载源码。
(setq load-prefer-newer t)
(add-to-list 'load-path "/Users/suliveevil/.emacs.d/lib/keyfreq")
(require 'keyfreq)

(setq keyfreq-daily-archive t)
(setq keyfreq-daily-directory
      (expand-file-name "assets/keyfreq-days" user-emacs-directory))
(setq keyfreq-file
      (expand-file-name "assets/keyfreq-log" user-emacs-directory))
(setq keyfreq-file-lock
      (expand-file-name "var/keyfreq-log.lock" user-emacs-directory))
(setq keyfreq-excluded-commands nil)
(setq keyfreq-excluded-regexp nil)

(let ((out "/tmp/keyfreq-report-20261209.html"))
  (keyfreq-html-v2 out nil)
  (princ (format "WROTE %s %d bytes\n"
                 out
                 (if (file-exists-p out) (file-attribute-size (file-attributes out)) -1))))
