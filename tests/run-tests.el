;;; run-tests.el --- 批处理 ERT 运行器 -*- lexical-binding: t; -*-

;; 用法：emacs --batch --init-directory "$PWD" -l tests/run-tests.el

(load (expand-file-name "early-init.el" user-emacs-directory) nil t)
;; early-init 为启动期抑制回显，批处理下会连 ERT 报告一起吞掉
(setq inhibit-message nil)

(load (expand-file-name ".agent/load-path.el" user-emacs-directory) nil t)
(add-to-list 'load-path (expand-file-name "themes" user-emacs-directory))
(add-to-list 'load-path (expand-file-name "vendor/editor-toolkit/emacs" user-emacs-directory))
(add-to-list 'load-path (expand-file-name "tests" user-emacs-directory))

(require 'ert)

(let ((tests (directory-files (expand-file-name "tests" user-emacs-directory)
                              t "\\`test-.*\\.el\\'")))
  (unless tests
    (error "tests/ 下没有 test-*.el"))
  (dolist (f tests)
    (load f nil t)))

(ert-run-tests-batch-and-exit)

;;; run-tests.el ends here
