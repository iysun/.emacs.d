;; init-keymaps.el 	-*- lexical-binding: t -*-

(defun iys/downcase-back()
  (interactive)
  (downcase-word -1))
(defun iys/upcase-back()
  (interactive)
  (upcase-word -1))
(defun iys/capitalize-back()
  (interactive)
  (capitalize-word -1))

(defun iys/copy-word-at-point ()
  "把光标下的词/符号复制到 kill-ring 和系统剪贴板。"
  (interactive)
  (let ((word (or (thing-at-point 'symbol t)
                  (thing-at-point 'word t))))
    (unless word
      (user-error "光标下没有词"))
    (let ((select-enable-clipboard t))
      (kill-new word))
    (message "Copied: %s" word)))

(global-set-key (kbd "C-c w") 'iys/copy-word-at-point)

;; `select-enable-clipboard' 为 nil（普通 kill 不碰系统剪贴板）；C-S-v 显式从系统剪贴板粘贴（含 minibuffer）
(global-set-key (kbd "C-S-v") 'clipboard-yank)

(global-set-key (kbd "M-.") 'repeat)

(global-set-key (kbd "M-k") 'mc/mark-previous-like-this)
(global-set-key (kbd "M-j") 'mc/mark-next-like-this)
(global-set-key (kbd "M-<down>") 'mc/mark-next-like-this-word)

(global-set-key (kbd "C-x C-r") 'project-switch-project)
(global-set-key (kbd "C-x C-b") 'ibuffer)
(global-set-key (kbd "C-x b") 'switch-to-buffer)
(global-set-key (kbd "C-x 4 b") 'switch-to-buffer-other-window)
(global-set-key (kbd "C-x 5 b") 'switch-to-buffer-other-frame)
(global-set-key (kbd "C-x t b") 'switch-to-buffer-other-tab)
(global-set-key (kbd "C-x p b") 'project-switch-to-buffer)
(global-set-key (kbd "C-x p t") 'ghostel-project)
(global-set-key (kbd "C-x C-k") 'iys/tab-line-kill-group-buffers)
(global-set-key (kbd "C-x C-o") 'iys/tab-line-kill-other-group-buffers)
(global-set-key (kbd "C-c k") 'kmacro-end-and-call-macro)
(global-set-key (kbd "C-c c") 'iys/compile)
(global-set-key (kbd "C-c C-c") 'iys/compile)
(global-set-key (kbd "C-c e") 'eshell)
(global-set-key (kbd "C-c t") 'ghostel)
(global-set-key (kbd "C-c u") 'winner-undo)
(global-set-key (kbd "C-c r") 'winner-redo)

(global-set-key (kbd "M-y") 'yank-pop)
(global-set-key (kbd "C-:") 'iys/ghostel-run)

(global-set-key (kbd "M-g b") 'bookmark-jump)
(global-set-key (kbd "M-g e") 'next-error)
(global-set-key (kbd "M-g f") 'flymake-show-buffer-diagnostics)
(global-set-key (kbd "M-g g") 'goto-line)
(global-set-key (kbd "M-g o") 'imenu)
(global-set-key (kbd "M-g m") 'pop-to-mark-command)
(global-set-key (kbd "M-g k") 'pop-global-mark)
(global-set-key (kbd "M-g i") 'imenu)
(global-set-key (kbd "M-g t") 'iys/tab-line-ace-jump)
(global-set-key (kbd "M-g p") 'project-switch-to-buffer)

(global-set-key (kbd "M-s f") 'project-find-file)
(global-set-key (kbd "M-s g") 'rgrep)
(global-set-key (kbd "M-s G") 'vc-git-grep)
(global-set-key (kbd "M-s r") 'project-find-regexp)
(global-set-key (kbd "M-s s") 'iys/lsp-symbols)

(global-set-key (kbd "C->") 'tab-line-switch-to-next-tab)
(global-set-key (kbd "C-<") 'tab-line-switch-to-prev-tab)

(global-set-key (kbd "C-M-k") 'bookmark-delete)
(global-set-key (kbd "C--") 'popper-toggle)
(global-set-key (kbd "C-=") 'popper-cycle)

;; ⚠ 必须 global-set-key：iys--mc-enter 会切 emacs-state，两态都要生效
(global-set-key (kbd "C-M-n") 'mc/mark-next-like-this)
(global-set-key (kbd "C-M-p") 'mc/mark-previous-like-this)
(global-set-key (kbd "C-M-m") 'mc/skip-to-next-like-this)
(global-set-key (kbd "C-M-a") 'mc/mark-all-like-this)
(global-set-key (kbd "C-M-l") 'mc/edit-lines)

(provide 'init-keymaps)
