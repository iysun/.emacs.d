;; user-lisp/mode-line/init-mode-line.el 	-*- lexical-binding: t -*-

(defun iys/ui--ml-truncate (str &optional limit)
  "STR 超过 LIMIT（默认 20）字符时截断并加省略号。
对应 emacs-solo 的 `emacs-solo/shorten-vc-mode'，避免长分支名/项目名把
mode-line 挤爆。"
  (let ((limit (or limit 20)))
    (if (> (length str) limit)
        (concat (substring str 0 limit) (if (char-displayable-p ?…) "…" "..."))
      str)))

(defun iys/ui--ml-click (text help cmd)
  "把 TEXT 包成可点击段：悬浮显示 HELP，鼠标左键执行 CMD。"
  (let ((map (make-sparse-keymap)))
    (define-key map [mode-line mouse-1] cmd)
    (define-key map [follow-link] 'mouse-face)
    (propertize text
                'mouse-face 'mode-line-highlight
                'help-echo help
                'local-map map)))

(defvar evil-local-mode)
(defvar evil-mode-line-tag)
(defvar evil-state)

(defun iys/ui--ml-evil ()
  "Evil 状态标签，按当前状态取主题色。"
  (if (bound-and-true-p evil-local-mode)
      (concat
       (propertize evil-mode-line-tag
                   'face
                   (pcase evil-state
                     ('normal 'font-lock-keyword-face)
                     ('insert 'font-lock-string-face)
                     ('visual 'font-lock-constant-face)
                     ('replace 'error)
                     ('emacs 'font-lock-function-name-face)
                     ('motion 'font-lock-type-face)
                     ('operator 'font-lock-preprocessor-face)
                     (_ 'font-lock-keyword-face)))
       " ")
    ""))

(defvar-local iys/ui--ml-vc-cache nil)
(defvar-local iys/ui--ml-project-cache nil)

(defun iys/ui-ml-vc ()
  "分支名（纯文字，不带图标——对齐 emacs-solo 全篇无图标的风格）。点击开 vc-dir。"
  (or iys/ui--ml-vc-cache
      (setq iys/ui--ml-vc-cache
            (let* ((root (ignore-errors (vc-root-dir)))
                   (backend (and root (ignore-errors (vc-responsible-backend root))))
                   (branch (if backend
                               (let ((b (replace-regexp-in-string
                                         "\\`[A-Za-z]+[-:] ?" ""
                                         (or (ignore-errors
                                               (vc-call-backend backend 'mode-line-string root))
                                             ""))))
                                 (if (string-empty-p b) "?" b))
                             "-")))
              (iys/ui--ml-click
               (propertize (iys/ui--ml-truncate (substring-no-properties branch))
                           'face 'font-lock-string-face)
               "mouse-1: vc-dir"
               #'vc-dir)))))

(defun iys/ui-ml-project ()
  "当前 project 名。点击切换 project，不在 project 里时不显示。
仿 emacs-solo 的 project 段（那边用内建 `project-mode-line-format'，这里为
了跟 VC 段等其余分段风格一致，改成自定义函数 + buffer-local 缓存）。"
  (or iys/ui--ml-project-cache
      (setq iys/ui--ml-project-cache
            (let ((proj (ignore-errors (project-current))))
              (if proj
                  (iys/ui--ml-click
                   (propertize
                    (iys/ui--ml-truncate
                     (if (fboundp 'project-name)
                         (project-name proj)
                       (file-name-nondirectory
                        (directory-file-name (project-root proj)))))
                    'face 'font-lock-function-name-face)
                   "mouse-1: 切换 project"
                   #'project-switch-project)
                "")))))

(define-advice vc-refresh-state (:after (&rest _) iys/ui-reset-vc-cache)
  (setq iys/ui--ml-vc-cache nil))

;; ⚠ 不关掉 evil 会往共享 mode-line-format 插标签，一改全 buffer 变
(with-eval-after-load 'evil
  (setq evil-mode-line-format nil))

(defconst iys/ui-mode-line-format
  '("%e" "  "
    (:propertize
     (:eval (if (char-displayable-p ?λ) "λ  " "   "))
     face font-lock-preprocessor-face)
    (:eval (iys/ui--ml-evil))
    mode-line-frame-identification
    mode-line-buffer-identification
    "   "
    mode-line-position
    mode-line-format-right-align
    "  "
    (:eval (iys/ui-ml-project))
    "  "
    (:eval (iys/ui-ml-vc))
    "  "
      ;; ⚠ 非 flymake buffer 求值会抛 user-error
    (:eval (and (bound-and-true-p flymake-mode) flymake-mode-line-counters))
    "  "
    mode-line-misc-info
    "  "))

(setq-default mode-line-buffer-identification
              '(:propertize " %b" face mode-line-buffer-id)
              mode-line-position
              `((:propertize ("" mode-line-percent-position)
                             local-map ,mode-line-column-line-number-mode-map
                             mouse-face mode-line-highlight
                             help-echo "Window Scroll Percentage")
                (line-number-mode
                 (6 (:propertize " L%l" face font-lock-constant-face
                                 local-map ,mode-line-column-line-number-mode-map
                                 mouse-face mode-line-highlight
                                 help-echo "Line number")))
                (column-number-mode
                 (6 (:propertize " C%c" face font-lock-constant-face
                                 local-map ,mode-line-column-line-number-mode-map
                                 mouse-face mode-line-highlight
                                 help-echo "Column number")))))

(dolist (hook '(prog-mode-hook text-mode-hook conf-mode-hook dired-mode-hook))
  (add-hook hook (lambda ()
                   (setq iys/ui--ml-vc-cache nil
                         iys/ui--ml-project-cache nil))))

(setq-default mode-line-format iys/ui-mode-line-format)

(defun iys/ui--sync-mode-line ()
  "非 minibuffer buffer 使用自定义 mode-line。"
  (setq mode-line-format
        (unless (minibufferp)
          iys/ui-mode-line-format)))

(defun iys/ui--sync-all-mode-lines ()
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (iys/ui--sync-mode-line))))

(add-hook 'after-change-major-mode-hook #'iys/ui--sync-mode-line)
(iys/ui--sync-all-mode-lines)

(provide 'init-mode-line)
