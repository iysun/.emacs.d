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

(defun iys/register-load (&optional arg)
  "选个寄存器：能跳就 `jump-to-register'，文本/数字则 `insert-register'。"
  (interactive "P")
  (let ((reg (register-read-with-preview "Load register: ")))
    (condition-case nil
        (jump-to-register reg arg)
      (user-error (insert-register reg (not arg))))))

(defun iys/register-store ()
  "有选区时 `copy-to-register'，否则 `point-to-register'。"
  (interactive)
  (call-interactively (if (use-region-p) #'copy-to-register #'point-to-register)))

(defun iys/history ()
  "从当前 buffer 的历史里取一条：eshell/comint 用各自的内置搜索，minibuffer 用历史元素。"
  (interactive)
  (cond
   ((derived-mode-p 'eshell-mode) (call-interactively #'eshell-previous-matching-input))
   ((derived-mode-p 'comint-mode) (call-interactively #'comint-previous-matching-input))
   ((minibufferp) (call-interactively #'previous-history-element))
   (t (user-error "当前 buffer 没有输入历史"))))

(global-set-key (kbd "M-.") 'repeat)

(global-set-key (kbd "M-k") 'mc/mark-previous-like-this)
(global-set-key (kbd "M-j") 'mc/mark-next-like-this)
(global-set-key (kbd "M-<down>") 'mc/mark-next-like-this-word)

(global-set-key (kbd "C-x C-r") 'project-switch-project)
(global-set-key (kbd "C-x C-b") 'ibuffer)
(global-set-key (kbd "C-x M-:") 'repeat-complex-command)
(global-set-key (kbd "C-x b") 'switch-to-buffer)
(global-set-key (kbd "C-x 4 b") 'switch-to-buffer-other-window)
(global-set-key (kbd "C-x 5 b") 'switch-to-buffer-other-frame)
(global-set-key (kbd "C-x t b") 'switch-to-buffer-other-tab)
(global-set-key (kbd "C-x p b") 'project-switch-to-buffer)
(global-set-key (kbd "C-x p t") 'ghostel-project)
(global-set-key (kbd "C-x C-k") 'iys/tab-line-kill-group-buffers)
(global-set-key (kbd "C-x C-o") 'iys/tab-line-kill-other-group-buffers)
(global-set-key (kbd "M-#") 'iys/register-load)
(global-set-key (kbd "M-'") 'iys/register-store)
(global-set-key (kbd "C-M-#") 'list-registers)
(global-set-key (kbd "C-c M-x") 'execute-extended-command-for-buffer)
(global-set-key (kbd "C-c h") 'iys/history)
(global-set-key (kbd "C-c k") 'kmacro-end-and-call-macro)
(global-set-key (kbd "C-c c") 'iys/compile)
(global-set-key (kbd "C-c C-c") 'iys/compile)
(global-set-key (kbd "C-c m") 'man)
(global-set-key (kbd "C-c i") 'info)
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
(global-set-key (kbd "M-s c") 'iys/locate)
(global-set-key (kbd "M-s g") 'rgrep)
(global-set-key (kbd "M-s G") 'vc-git-grep)
(global-set-key (kbd "M-s r") 'project-find-regexp)
(global-set-key (kbd "M-s s") 'iys/lsp-symbols)
(global-set-key (kbd "M-s l") 'iys/occur)
(global-set-key (kbd "M-s L") 'iys/multi-occur)
(global-set-key (kbd "M-s k") 'iys/keep-lines)
(global-set-key (kbd "M-s u") 'iys/focus-lines)
(global-set-key (kbd "M-s e") 'iys/isearch-history)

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
