;; init-completion.el   -*- lexical-binding: t -*-

;; ⚠ evil-define-key 是宏，须编译期 require evil，否则 .elc 报 Invalid function
(eval-when-compile (require 'evil))
(declare-function lspmux-async-next "lspmux-async")
(declare-function lspmux-async-prev "lspmux-async")
(declare-function lspmux-async-mode "lspmux-async")
(declare-function eglot-completion-at-point "eglot")
(defvar iys/lspmux-available-p)
(defvar completion-preview-overlay-priority)
(defvar completion-preview-inhibit-functions)
(defvar iys/lspmux-virtual-overlay)

(progn
  (setq completion-styles '(orderless basic))
  (setq completion-category-defaults nil)
  (setq completion-category-overrides '((file (styles basic partial-completion))))
  (setq completion-ignore-case t)
  )

;; 拼音首字母：z→[z中张…]，故 zw 命中「中文」；要求首字母连续
(defun iys/orderless-pinyin (component)
  "把纯 ASCII 字母组件按拼音首字母匹配中文候选。"
  (when (and (>= (length component) 2)
             (string-match-p "\\`[a-zA-Z]+\\'" component))
    (require 'pinyinlib)
    (orderless-regexp (pinyinlib-build-regexp-string component t))))

(with-eval-after-load 'orderless
  (add-to-list 'orderless-matching-styles #'iys/orderless-pinyin))

(add-hook 'after-init-hook 'marginalia-mode)

;; minibuffer 补全界面用内置 icomplete-vertical-mode：
;; 空输入就列候选、超出可视行数时滚动；TAB 插入当前候选，C-RET 接受并退出，RET 走内置逻辑。
(with-eval-after-load 'icomplete
  (defun iys/completion--display-string (str)
    "把 STR 转成单行显示串：省略空格对齐、去掉不可见文本，保留 string display 与 face。
此口径参考 vertico--display-string：`:align-to' 只占一个空格，不参与列定位。"
    (let ((pos 0) (end (length str)) chunks)
      (while (< pos end)
        (let* ((nextd (next-single-property-change pos 'display str end))
               (disp (get-text-property pos 'display str)))
          (cond
           ((stringp disp)
            (let ((copy (copy-sequence disp))
                  (face (get-text-property pos 'face str)))
              (when face
                (add-face-text-property 0 (length copy) face t copy))
              (push copy chunks)))
           ((and (consp disp) (eq (car disp) 'space))
            (push " " chunks)))
          ;; 跳过 invisible 区间
          (let ((p pos))
            (while (< p nextd)
              (let ((nexti (next-single-property-change p 'invisible str nextd)))
                (unless (get-text-property p 'invisible str)
                  (push (substring str p nexti) chunks))
                (setq p nexti))))
          (setq pos nextd)))
      (if chunks (apply #'concat (nreverse chunks)) (copy-sequence str))))

  (defun iys/completion--compact-annotation (suffix)
    "整理 SUFFIX：去掉对齐/换行，压缩连续空白并保留 face 属性。"
    (let* ((str (iys/completion--display-string suffix))
           (out "") (i 0) (n (length str)) (prev-blank nil))
      (while (< i n)
        (let* ((ch (aref str i))
               (blank (memq ch '(?\s ?\t ?\n ?\r))))
          (if blank
              (unless (or prev-blank (string-empty-p out))
                (setq out (concat out " ")))
            (setq out (concat out (substring str i (1+ i)))))
          (setq prev-blank blank
                i (1+ i))))
      (if (and (not (string-empty-p out)) (eq (aref out (1- (length out))) ?\s))
          (substring out 0 (1- (length out)))
        out)))

  (defun iys/completion--icomplete-flatten-align (result)
    "让 icomplete 竖排的候选行保持单行。
参考 vertico：剥离 `:align-to' 显示属性、压缩注释并按窗口宽度截断，避免
marginalia 的绝对列对齐与 icomplete 自己的列填充叠加后撑破窗口折行。"
    (when icomplete-vertical-mode
      (let* ((win (or (active-minibuffer-window) (minibuffer-window)))
             (width (if (and win (window-live-p win)) (window-body-width win) 80))
             (prefix-indicator (if icomplete-vertical-render-prefix-indicator
                                   (length icomplete-vertical-unselected-prefix-indicator)
                                 0))
             (max-prefix (apply #'max 0 (mapcar (lambda (e) (length (nth 1 e))) result)))
             (max-comp (apply #'max 0 (mapcar (lambda (e) (length (car e))) result)))
             ;; 注释与候选之间留 2 个空格，另留 1 列余量避免贴边折行
             (avail (- width prefix-indicator max-prefix max-comp 3)))
        (dolist (entry result)
          (let ((suffix (nth 2 entry)))
            (when (stringp suffix)
              (let* ((flat (iys/completion--compact-annotation suffix))
                     (flat (cond ((string-empty-p flat) "")
                                 ((<= avail 0) "")
                                 ((> (length flat) avail)
                                  (truncate-string-to-width flat avail nil nil "…"))
                                 (t flat))))
                (setcar (cddr entry)
                        (if (string-empty-p flat) "" (concat "  " flat)))))))))
    result)
  (advice-add 'icomplete--augment :filter-return
              #'iys/completion--icomplete-flatten-align)
  (add-hook 'icomplete-minibuffer-setup-hook
            (lambda () (when icomplete-vertical-mode (setq-local truncate-lines t))))
  (defun iys/completion--minibuffer-preview ()
    "minibuffer 直接使用 completion-preview 虚拟文本补全。"
    (setq-local completion-preview-overlay-priority 1200)
    (completion-preview-mode 1))
  (add-hook 'minibuffer-setup-hook #'iys/completion--minibuffer-preview)
  (setq icomplete-show-matches-on-no-input t)
  (setq icomplete-scroll t)
  ;; TAB 默认走 `minibuffer-complete'，orderless 下多个候选时等于没反应；改成插入当前候选。
  (keymap-set icomplete-minibuffer-map "TAB" #'icomplete-force-complete)
  (keymap-set icomplete-minibuffer-map "C-<return>" #'icomplete-force-complete-and-exit)
  (keymap-set icomplete-minibuffer-map "C-RET" #'icomplete-force-complete-and-exit))
(add-hook 'after-init-hook 'icomplete-vertical-mode)

(add-hook 'after-init-hook 'which-key-mode)

(setq register-preview-delay 0.5)

(defun iys/search--delete-seed ()
  "种子仍整段选中时，DEL/Delete 删掉整段而不是一个字符。"
  (when (and (use-region-p)
             (memq this-command '(delete-backward-char delete-char
                                  backward-delete-char-untabify))
             (= (region-beginning) (minibuffer-prompt-end))
             (= (region-end) (point-max)))
    (delete-region (region-beginning) (region-end))
    (deactivate-mark)
    (setq this-command 'ignore)))

(defun iys/search--select-seed ()
  "选中 minibuffer 里的初始输入，直接输入可替换，DEL/Delete 可一次清空。"
  (when (and (minibufferp) (> (point-max) (minibuffer-prompt-end)))
    (delete-selection-local-mode 1)
    (push-mark (minibuffer-prompt-end) nil t)
    (goto-char (point-max))
    (add-hook 'pre-command-hook #'iys/search--delete-seed nil t)))

(defun iys/compile--setup-prompt ()
  "编译提示预填命令全选，直接输入即可换成别的命令。"
  (iys/search--select-seed)
  (setq-local completion-preview-overlay-priority 1200)
  (completion-preview-mode 1))

(defun iys/compile ()
  "`compile'，但预填的命令全选，并在提示里提供补全菜单与行内预览。"
  (interactive)
  (minibuffer-with-setup-hook #'iys/compile--setup-prompt
    (call-interactively #'compile)))

;; 本地词和 LSP 进同一份菜单。capf 列表与灰字预览相同，不含 eglot。
(defvar lspmux-async-local-capfs)
(defvar lspmux-async-auto)
(setq lspmux-async-local-capfs #'iys/completion-preview--capfs)

;; ⚠ evil insert 的 C-n/C-p 优先级高于 minor mode map，只能在 evil-insert-state-map 里 filter 分流
(with-eval-after-load 'evil
  (evil-define-key 'insert 'global (kbd "C-n")
    `(menu-item "" evil-complete-next :filter
                ,(lambda (cmd)
                   (if (bound-and-true-p lspmux-async-menu-mode)
                       #'lspmux-async-next
                     cmd))))
  (evil-define-key 'insert 'global (kbd "C-p")
    `(menu-item "" evil-complete-previous :filter
                ,(lambda (cmd)
                   (if (bound-and-true-p lspmux-async-menu-mode)
                       #'lspmux-async-prev
                     cmd)))))

(setq text-mode-ispell-word-completion nil)

(setq read-extended-command-predicate #'command-completion-default-include-p)

(setq cape-dabbrev-check-other-buffers nil)
(add-to-list 'completion-at-point-functions #'cape-dabbrev)
(add-to-list 'completion-at-point-functions #'cape-file)
(add-to-list 'completion-at-point-functions #'cape-elisp-block)
(add-to-list 'completion-at-point-functions #'cape-keyword)
(add-to-list 'completion-at-point-functions #'cape-abbrev)

;; 不直接用全局 completion-at-point-functions：里面还有 elisp/abbrev，顺序也不是预览要的。
;; LSP 候选走 lspmux 仓库里的 `lspmux-async' 菜单，不进这条同步 capf；无 lspmux 时才在这里补 eglot。
(defvar iys/completion--preview-local-capfs
  (list #'cape-dabbrev #'cape-keyword #'cape-file)
  "行内预览用的本地 capf。")

;; ⚠ eshell 只有参数位能给 pcomplete（命令位会枚举 exec-path，很慢）；换掉它则文件名无候选
(defun iys/completion-preview--eshell-in-args-p ()
  "point 是否已经离开命令名那一段（命令名与 point 之间出现过空白）。
起点用 `field-beginning'：提示符文本带 `field' = \\='prompt（`eshell-emit-prompt' 加的），
输入区是另一个 field，所以这里取到的就是本次输入的开头，不会把提示符里的空格算进去。"
  (let ((beg (field-beginning (point) t)))
    (string-match-p "[ \t]" (buffer-substring-no-properties beg (point)))))

(defun iys/completion-preview--eshell-pcomplete ()
  "只在参数位生效的 pcomplete capf，供行内预览用。
⚠ 补 `:exclusive no'：`completion-preview--capf-wrapper' 对未声明它的 capf 返回 \\='(nil)
阻断后续 capf；不补的话，参数位但 pcomplete 无候选的输入落不到 cape-dabbrev。"
  (when (and (fboundp 'pcomplete-completions-at-point)
             (iys/completion-preview--eshell-in-args-p))
    (when-let* ((res (pcomplete-completions-at-point)))
      (append res '(:exclusive no)))))

(defun iys/completion--minibuffer-capf ()
  "把 minibuffer 当前补全表包装成 capf，供 completion-preview 预览。"
  (when (and (minibufferp) minibuffer-completion-table)
    (list (minibuffer-prompt-end) (point)
          minibuffer-completion-table
          :predicate minibuffer-completion-predicate
          :exclusive 'no)))

(defun iys/completion-preview--capfs ()
  "预览该用的 capf 列表。
eshell/comint 最前放 `cape-history'（整行补历史、最近优先）；
eshell 参数位再补 `pcomplete'，emacs-lisp 补 `elisp-completion-at-point'；
无 lspmux 时用 eglot 兜底，有 lspmux 时 LSP 候选走异步菜单，不进同步 capf。"
  (cond
   ((minibufferp)
    (cond
     ((eq (current-local-map) minibuffer-local-shell-command-map)
      (cl-remove-if-not #'functionp completion-at-point-functions))
     (minibuffer-completion-table
      (list #'iys/completion--minibuffer-capf))
     (t iys/completion--preview-local-capfs)))
   ((derived-mode-p 'eshell-mode)
    (append (list #'cape-history #'iys/completion-preview--eshell-pcomplete)
            iys/completion--preview-local-capfs))
   ((derived-mode-p 'comint-mode)
    (cons #'cape-history iys/completion--preview-local-capfs))
   ((derived-mode-p 'emacs-lisp-mode)
    (cons #'elisp-completion-at-point iys/completion--preview-local-capfs))
   (t
    (if (and (boundp 'iys/lspmux-available-p)
             (not iys/lspmux-available-p)
             (fboundp 'eglot-completion-at-point))
        (cons #'eglot-completion-at-point iys/completion--preview-local-capfs)
      iys/completion--preview-local-capfs))))

(defun iys/completion-preview--local-capfs (orig &rest args)
  "让 `completion-preview--update' 只看 `iys/completion-preview--capfs' 给出的列表。"
  (let ((completion-at-point-functions (iys/completion-preview--capfs)))
    (apply orig args)))

(with-eval-after-load 'completion-preview
  (advice-add 'completion-preview--update :around
              #'iys/completion-preview--local-capfs)
  (setq completion-preview-minimum-symbol-length 2)
  ;; ⚠ 默认 nil = 每键同步跑一遍 capf，零防抖
  (setq completion-preview-idle-delay 0.05)
  (defun iys/completion--inhibit-virtual-overlap-p ()
    "lspmux 虚拟文本候选显示时让 completion-preview 让位。"
    (and (bound-and-true-p lspmux-async-menu-mode)
         (bound-and-true-p iys/lspmux-virtual-overlay)
         t))
  (add-hook 'completion-preview-inhibit-functions
            #'iys/completion--inhibit-virtual-overlap-p)
  (dolist (cmd '(evil-delete-backward-char
                 evil-delete-backward-char-and-join
                 evil-delete-char))
    (push cmd completion-preview-commands))
  )

(defconst iys/completion-styles '(auto manual preview-only)
  "可选补全风格：
auto         打字停一下就弹 lspmux 菜单，关闭行内预览；
manual       菜单只在 C-M-i / iys/lsp-complete 时弹出，开启行内预览；
preview-only 不弹菜单，只保留行内预览。")

(defcustom iys/completion-style nil
  "启动时应用的补全风格；nil 表示 manual。"
  :type '(choice (const auto) (const manual) (const preview-only))
  :group 'completion)

(defun iys/completion--preview-hook-list ()
  '(prog-mode-hook text-mode-hook comint-mode-hook))

(defun iys/completion--set-preview-hooks (enable)
  "把 completion-preview-mode 挂/摘到 prog/text/comint 三个 hook 上。"
  (dolist (hook (iys/completion--preview-hook-list))
    (if enable
        (add-hook hook #'completion-preview-mode)
      (remove-hook hook #'completion-preview-mode))))

(defun iys/completion--eshell-preview ()
  "eshell 始终用虚拟文本提示补全。"
  (setq-local completion-preview-overlay-priority 1200)
  (completion-preview-mode 1))

(add-hook 'eshell-mode-hook #'iys/completion--eshell-preview)

(defun iys/completion--sync-preview-buffers (enable)
  "把已打开、属于上述几类 major-mode 的 buffer 里的 completion-preview-mode 同步到 ENABLE。"
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'prog-mode 'text-mode 'comint-mode 'eshell-mode)
        (completion-preview-mode
         (if (or enable (derived-mode-p 'eshell-mode)) 1 -1))))))

(defun iys/completion--menu-hooks ()
  '(prog-mode-hook text-mode-hook eshell-mode-hook comint-mode-hook))

(defun iys/completion--keep-eshell-manual ()
  "eshell 不自动弹 lspmux 菜单，保留 TAB/pcomplete 与手动 C-M-i。"
  (when (derived-mode-p 'eshell-mode)
    (setq-local lspmux-async-auto nil)))

(defun iys/completion--enable-menu ()
  "打开 lspmux 菜单。hook 里不能直接放 mode 函数，否则会来回切换。"
  (iys/completion--keep-eshell-manual)
  (lspmux-async-mode 1))

(defun iys/completion--set-menu (enable auto)
  "按风格打开或关掉 lspmux 菜单。AUTO 为真时打字停一下就弹。"
  (setq lspmux-async-auto auto)
  (dolist (hook (iys/completion--menu-hooks))
    (if enable
        (add-hook hook #'iys/completion--enable-menu)
      (remove-hook hook #'iys/completion--enable-menu)))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'prog-mode 'text-mode 'eshell-mode 'comint-mode)
        (when enable
          (iys/completion--keep-eshell-manual))
        (lspmux-async-mode (if enable 1 -1))))))

(defun iys--apply-completion-style (style)
  "按 STYLE（auto/manual/preview-only）应用补全行为，对已打开的 buffer 立即生效。"
  (let ((style (if (and (boundp 'iys/lspmux-available-p)
                        (not iys/lspmux-available-p)
                        (eq style 'auto))
                   'manual
                 style)))
    (pcase style
      ('auto
       (iys/completion--set-menu t t)
       (iys/completion--set-preview-hooks nil)
       (iys/completion--sync-preview-buffers nil))
      ('manual
       (iys/completion--set-menu t nil)
       (iys/completion--set-preview-hooks t)
       (iys/completion--sync-preview-buffers t))
      ('preview-only
       (iys/completion--set-menu nil nil)
       (iys/completion--set-preview-hooks t)
       (iys/completion--sync-preview-buffers t))
      (_ (error "未知补全风格: %s" style)))))

(defun iys/switch-completion-style (style)
  "交互切换补全风格并持久化到 custom.el（仿 iys/switch-emacs-theme）。"
  (interactive
   (list
    (intern (completing-read
             "select completion style: "
             (mapcar #'symbol-name iys/completion-styles)
             nil t))))
  (iys--apply-completion-style style)
  (customize-save-variable 'iys/completion-style style))

(defun iys/use-completion-style ()
  (iys--apply-completion-style
   (if (and (boundp 'iys/completion-style)
            (memq iys/completion-style iys/completion-styles))
       iys/completion-style
     'manual)))
(add-hook 'after-init-hook 'iys/use-completion-style)

(provide 'init-completion)
