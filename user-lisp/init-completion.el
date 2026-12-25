;; init-completion.el   -*- lexical-binding: t -*-

;; ⚠ evil-define-key 是宏，须编译期 require evil，否则 .elc 报 Invalid function
(eval-when-compile (require 'evil))
(declare-function lspmux-async-next "lspmux-async")
(declare-function lspmux-async-prev "lspmux-async")
(declare-function lspmux-async-mode "lspmux-async")
(declare-function eglot-completion-at-point "eglot")
(defvar iys/lspmux-available-p)

(progn
  (setq completion-styles '(orderless basic))
  (setq completion-category-defaults nil)
  (setq completion-category-overrides '((file (styles basic partial-completion))))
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

;; 内置 icomplete-vertical-mode 当 minibuffer 补全界面（原先 vertico 的位置）。
;; 两项都只在 icomplete 加载后生效：空输入就列候选、超出可视行时滚动而不是循环。
(with-eval-after-load 'icomplete
  (setq icomplete-show-matches-on-no-input t)
  (setq icomplete-scroll t))
(add-hook 'after-init-hook 'icomplete-vertical-mode)

(add-hook 'after-init-hook 'which-key-mode)

(setq register-preview-delay 0.5)

;; ---- 搜索种子：单行选区优先，否则取光标处内容 ----
(defun iys/search-seed (&optional thing)
  "单行选区 → 选区文本；否则 → 光标处的 THING（默认 symbol）。"
  (cond
   ((use-region-p)
    (let ((beg (region-beginning)) (end (region-end)))
      (when (= (line-number-at-pos beg) (line-number-at-pos end))
        (string-trim (buffer-substring-no-properties beg end)))))
   (t (thing-at-point (or thing 'symbol) t))))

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

;; 下面每个 wrapper 都让 M-s 开头的搜索带上光标处内容，并在 minibuffer 里全选
(defun iys/occur (regexp)
  "`occur'，带光标处内容作为初始输入。"
  (interactive
   (list (minibuffer-with-setup-hook #'iys/search--select-seed
           (read-string "List lines matching regexp: "
                        (iys/search-seed) 'regexp-history))))
  (occur regexp))

(defun iys/multi-occur (bufregexp regexp)
  "`multi-occur-in-matching-buffers'：先按 BUFREGEXP 筛 buffer，再列出匹配 REGEXP 的行。"
  (interactive
   (list (read-regexp "Buffer name regexp: ")
         (minibuffer-with-setup-hook #'iys/search--select-seed
           (read-string "List lines matching regexp: "
                        (iys/search-seed) 'regexp-history))))
  (multi-occur-in-matching-buffers bufregexp regexp t))

(defun iys/locate (search-string)
  "`locate'，优先用光标处的文件名作为初始输入。"
  (interactive
   (list (minibuffer-with-setup-hook #'iys/search--select-seed
           (read-string "Locate: "
                        (or (iys/search-seed 'filename) (iys/search-seed))))))
  (locate search-string))

(defun iys/keep-lines (regexp)
  "`keep-lines'，带光标处内容作为初始输入。"
  (interactive
   (list (minibuffer-with-setup-hook #'iys/search--select-seed
           (read-string "Keep lines matching regexp: "
                        (iys/search-seed) 'regexp-history))))
  (keep-lines regexp))

(defvar-local iys/focus-lines--overlays nil
  "本 buffer 里 `iys/focus-lines' 建的隐藏行 overlay。")

(defun iys/focus-lines--reveal ()
  "删掉 `iys/focus-lines' 建的 overlay。"
  (mapc #'delete-overlay iys/focus-lines--overlays)
  (setq iys/focus-lines--overlays nil))

(defun iys/focus-lines (regexp)
  "只显示匹配 REGEXP 的行（overlay 隐藏其余行，不改 buffer）。空输入恢复全部。"
  (interactive
   (list (minibuffer-with-setup-hook #'iys/search--select-seed
           (read-string (if iys/focus-lines--overlays
                            "Focus lines (empty reveals all): "
                          "Focus lines: ")
                        (iys/search-seed) 'regexp-history))))
  (iys/focus-lines--reveal)
  (if (string-empty-p regexp)
      (message "All lines shown")
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let* ((beg (point))
               (line-end (line-end-position))
               (next (min (point-max) (1+ line-end)))
               (text (buffer-substring-no-properties beg line-end)))
          (goto-char next)
          (unless (string-match-p regexp text)
            (let ((ov (make-overlay beg next)))
              (overlay-put ov 'invisible t)
              (push ov iys/focus-lines--overlays))))))))

(defun iys/isearch-history (string)
  "从 isearch 历史补全选一条，直接开始增量搜索。"
  (interactive
   (list (completing-read "Isearch history: "
                          (delete-dups (append regexp-search-ring search-ring))
                          nil nil)))
  (isearch-forward nil 1)
  (isearch-yank-string string))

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
(defvar iys/completion-preview-capfs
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
  "只在参数位生效的 pcomplete capf，供行内预览用（理由见上面的注释）。
⚠ 必须补上 `:exclusive no'：`completion-preview--capf-wrapper' 在一个 capf 给不出
候选时会返回 \\='(nil) 来**阻断**后面的 capf（只有声明了 `:exclusive no' 的才放行），
而 pcomplete 没声明。不补的话，参数位上但 pcomplete 无候选的输入（如 `echo hel'）
会被它挡住，落不到 cape-dabbrev，历史提示就没了。plist 里先出现的键优先，所以万一
pcomplete 以后自己带了 `:exclusive'，这里追加的这份会被自动忽略，不会改变它的意图。"
  (when (and (fboundp 'pcomplete-completions-at-point)
             (iys/completion-preview--eshell-in-args-p))
    (when-let* ((res (pcomplete-completions-at-point)))
      (append res '(:exclusive no)))))

(defun iys/completion-preview--capfs ()
  "预览该用的 capf 列表。
eshell/comint 里最前面放 `cape-history'——补的是 shell 历史（eshell 走
`eshell-history-ring'，即 var/eshell/history 那份持久化历史；comint 走
`comint-input-ring'），从输入行开头整行匹配，这才是 fish 那种\"敲前几个字母就把上次
的整条命令灰着显示出来\"的行为，也正是当年 capf-autosuggest 干的事。
`cape-dabbrev' 顶替不了它：dabbrev 扫的是**当前 buffer 的文本**，只能补到本次会话里
还留在屏幕上的词，重开一个 eshell 就什么都没有。

`cape-history' 自带 `:exclusive no'（没候选时放行后面的 capf）和
`:display-sort-function' / `:cycle-sort-function' = `identity'，
`completion-preview--try-table' 会读这两个 metadata，所以候选保持**最近优先**而不是
被默认的\"按长度+字母序\"重排——历史补全必须最近优先才对。

eshell 里第二条是「只在参数位生效的 pcomplete」：历史没命中时才轮到它补文件名。
comint 不加 pcomplete：那边的命令补全同样要扫 PATH，坑一样，且没有 eshell 这种统一
入口，留待真需要时再单独处理。

emacs-lisp 没有语言服务器。菜单和灰字预览都读这份列表，不把
`elisp-completion-at-point' 放进来的话，C-M-i 只能看到缓冲区里出现过的词。

其它 buffer 只用本地词。LSP 候选在 `lspmux-async' 的菜单里，不走这条同步 capf；没有 lspmux 时改用 `eglot-completion-at-point' 兜底。"
  (cond
   ((minibufferp)
    (if (eq (current-local-map) minibuffer-local-shell-command-map)
        (cl-remove-if-not #'functionp completion-at-point-functions)
      iys/completion-preview-capfs))
   ((derived-mode-p 'eshell-mode)
    (append (list #'cape-history #'iys/completion-preview--eshell-pcomplete)
            iys/completion-preview-capfs))
   ((derived-mode-p 'comint-mode)
    (cons #'cape-history iys/completion-preview-capfs))
   ((derived-mode-p 'emacs-lisp-mode)
    (cons #'elisp-completion-at-point iys/completion-preview-capfs))
   (t
    (if (and (boundp 'iys/lspmux-available-p)
             (not iys/lspmux-available-p)
             (fboundp 'eglot-completion-at-point))
        (cons #'eglot-completion-at-point iys/completion-preview-capfs)
      iys/completion-preview-capfs))))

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
  '(prog-mode-hook text-mode-hook eshell-mode-hook comint-mode-hook))

(defun iys/completion--set-preview-hooks (enable)
  "把 completion-preview-mode 挂/摘到 prog/text/eshell/comint 四个 hook 上。"
  (dolist (hook (iys/completion--preview-hook-list))
    (if enable
        (add-hook hook #'completion-preview-mode)
      (remove-hook hook #'completion-preview-mode))))

(defun iys/completion--sync-preview-buffers (enable)
  "把已打开、属于上述四类 major-mode 的 buffer 里的 completion-preview-mode 同步到 ENABLE。"
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'prog-mode 'text-mode 'eshell-mode 'comint-mode)
        (completion-preview-mode (if enable 1 -1))))))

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
