;;; init-git.el --- VC/git 杂项 -*- lexical-binding: t; -*-

(with-eval-after-load 'log-edit
  (setq log-edit-hook (remove 'log-edit-show-files log-edit-hook)))

;; ⚠ 不引入 diff-hl/flydiff：全局 idle timer 给每个改过的 buffer 起 git diff（Windows 贵），CRLF 警告还会误报 hunk

(defun iys/auto-smerge-mode ()
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^<<<<<<< " nil t)
      (smerge-mode 1))))
(add-hook 'find-file-hook #'iys/auto-smerge-mode)

(provide 'init-git)
