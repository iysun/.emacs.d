;; init-window.el 	-*- lexical-binding: t -*-
(add-hook 'after-init-hook 'winner-mode)

(windmove-default-keybindings)

(setq window-divider-default-places t
      window-divider-default-right-width 1
      window-divider-default-bottom-width 1)
(add-hook 'after-init-hook #'window-divider-mode)

;; ⚠ q 在 log-edit buffer 里须走 log-edit-kill-buffer 放弃提交
(defun iys/quit-window (arg)
  "关闭当前窗口：分屏时直接删窗，否则 bury。ARG 非 nil 时再 kill buffer。
在 VC 提交 buffer（`log-edit-mode'）里则放弃本次提交并关掉它。"
  (interactive "P")
  (if (derived-mode-p 'log-edit-mode)
      (log-edit-kill-buffer)
    (let ((buf (current-buffer)))
      (if (and (> (length (window-list nil 'nomini)) 1)
               (ignore-errors (delete-window) t))
          nil
        (quit-window nil))
      (when arg (kill-buffer buf)))))

(with-eval-after-load 'popper
  (setq popper-window-height 20)
  (setq popper-reference-buffers
        '("\\*Messages\\*"
          "Output\\*$"
          "\\*Async Shell Command\\*"
          "^\\*Copilot"
          "^\\*.*eshell.*\\*$" eshell-mode
          "^\\*.*shell.*\\*$"  shell-mode
          "^\\*.*term.*\\*$"   term-mode
          "^\\*.*vterm.*\\*$"  vterm-mode
          ;; ⚠ 须前缀匹配：eldoc 文档 buffer 显示时被改名
          "^\\*eldoc"
          "^\\*Buffer List.*\\*$"
          "\\*Ibuffer.*\\*" ibuffer-mode
          help-mode
          "^\\*vc-log\\*$"
          "^\\*vc-[a-z0-9]+ : "
          compilation-mode)))
;; 放 after-init 再加载 popper，避免 init 阶段 eager load
(add-hook 'after-init-hook #'popper-mode)

(provide 'init-window)
