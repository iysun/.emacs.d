;;; init-lsp.el --- tree-sitter 模式路由 + lspmux 客户端  -*- lexical-binding: t; -*-

(eval-when-compile (require 'evil))
(require 'seq)
(require 'init-lsp-symbols)

(declare-function lspmux-client-current-connection "lspmux-client")
(declare-function lspmux-client-request "lspmux-client")
(declare-function lspmux-client-path-to-uri "lspmux-client")
(declare-function lspmux-client-ensure "lspmux-client")
(defvar lspmux-client-config)
(defvar lspmux-client-auto-index)
(defvar lspmux-client-events-buffer-size)
(defvar lspmux-client-workspace-configuration)
(defvar lspmux-async-mode-map)

;; 客户端和协议一起钉在 submodule 里。路径只相对这份配置。
(require 'lspmux-client)
(require 'lspmux-async)

(defun iys/lsp--program-available-p (program)
  (and (stringp program)
       (or (and (file-name-absolute-p program)
                (file-executable-p program))
           (executable-find program))))

(defvar iys/lspmux-available-p
  (and (iys/lsp--program-available-p lspmux-client-program) t)
  "PATH 上是否有 lspmux；没有时退回内置 eglot。")

(declare-function lspmux-async--color "lspmux-async" (face attr))
(declare-function posframe-show "posframe")
(declare-function posframe-hide "posframe")
(declare-function posframe-poshandler-point-bottom-left-corner "posframe")
(defvar lspmux-async-doc-width)
(defvar lspmux-async-doc-rows)

(defconst iys/lsp-hover-buffer " *iys-lsp-hover*")
(defvar iys/lsp-hover--visible nil)
(defvar-local iys/lsp-hover--overlay nil)
(defvar iys/lsp-hover--last-text nil)

(defun iys/lsp-hover--hide ()
  "隐藏 hover 虚拟文本。"
  (when (overlayp iys/lsp-hover--overlay)
    (delete-overlay iys/lsp-hover--overlay))
  (setq iys/lsp-hover--overlay nil
        iys/lsp-hover--visible nil)
  (remove-hook 'pre-command-hook #'iys/lsp-hover--pre-command))

(defun iys/lsp-hover--pre-command ()
  (when (and iys/lsp-hover--visible
             (not (memq this-command '(iys/lsp-hover lspmux-async-hover
                                       iys/lsp-hover-copy iys/hover-ui-copy))))
    (iys/lsp-hover--hide)))

(defun iys/lsp-hover--show (text)
  "在行尾用虚拟文本显示 hover 文档 TEXT。"
  (iys/lsp-hover--hide)
  (let* ((clean (if (fboundp 'iys/hover-ui--clean-hover-text)
                    (iys/hover-ui--clean-hover-text text)
                  text))
         (lines (split-string clean "\n"))
         (shown (seq-take lines 40))
         (body (mapconcat (lambda (line)
                            (if (string-empty-p line)
                                ""
                              (concat "  " (propertize line 'face 'completion-preview))))
                          shown
                          "\n")))
    (when (and (> (length lines) 40) (not (string-empty-p body)))
      (setq body (concat body "\n  …")))
    (unless (string-empty-p body)
      (let ((ov (make-overlay (line-end-position) (line-end-position))))
        (overlay-put ov 'priority 1200)
        (overlay-put ov 'after-string (concat "\n" body))
        (setq iys/lsp-hover--overlay ov
              iys/lsp-hover--last-text clean
              iys/lsp-hover--visible t)
        (add-hook 'pre-command-hook #'iys/lsp-hover--pre-command)))))

(defun iys/lsp-hover--show-advice (orig text tick)
  (ignore orig tick)
  (iys/lsp-hover--show text))

(with-eval-after-load 'lspmux-async
  (advice-add 'lspmux-async--show-hover :around #'iys/lsp-hover--show-advice))

;; iys-hover-ui 自己也会 advice 同一个函数，须在它之后再加一次才能盖住 hover 面板。
(with-eval-after-load 'iys-hover-ui
  (advice-remove 'lspmux-async--show-hover #'iys/lsp-hover--show-advice)
  (advice-add 'lspmux-async--show-hover :around #'iys/lsp-hover--show-advice))

(defvar-local iys/lspmux-virtual-overlay nil
  "当前 buffer 的 lspmux 虚拟文本候选 overlay。")

(defun iys/lspmux-virtual--hide ()
  (when (overlayp iys/lspmux-virtual-overlay)
    (delete-overlay iys/lspmux-virtual-overlay))
  (setq iys/lspmux-virtual-overlay nil))

(defun iys/lspmux-virtual--text ()
  "当前 lspmux 候选相对已输入前缀的虚拟文本后缀。"
  (let* ((shown (bound-and-true-p lspmux-async--shown))
         (index (max 0 (min (or (bound-and-true-p lspmux-async--index) 0)
                            (1- (length shown)))))
         (item (and shown (nth index shown)))
         (label (or (and item (plist-get item :label)) ""))
         (prefix (if (fboundp 'lspmux-async--prefix)
                     (lspmux-async--prefix)
                   "")))
    (unless (string-empty-p label)
      (let ((suffix (if (and (not (string-empty-p prefix))
                             (string-prefix-p prefix label t))
                        (substring label (length prefix))
                      label)))
        (unless (string-empty-p suffix)
          (propertize suffix 'face 'completion-preview))))))

(defun iys/lspmux-virtual--show ()
  (iys/lspmux-virtual--hide)
  (when (and lspmux-async-menu-mode lspmux-async--shown)
    (when-let* ((text (iys/lspmux-virtual--text)))
      (when (fboundp 'completion-preview-hide)
        (completion-preview-hide))
      (let ((ov (make-overlay (point) (point))))
        (overlay-put ov 'priority 1200)
        (overlay-put ov 'after-string text)
        (setq iys/lspmux-virtual-overlay ov)))))

(defun iys/lspmux-virtual--around-popup (orig &rest args)
  "代码补全优先用 posframe 面板；不可用时用虚拟文本候选。"
  (if (or (and (fboundp 'iys/hover-ui-available-p)
               (iys/hover-ui-available-p))
          (lspmux-async--posframe-p))
      (apply orig args)
    (lspmux-async-menu-mode 1)
    (iys/lspmux-virtual--show)
    (when (fboundp 'lspmux-async--schedule-resolve)
      (lspmux-async--schedule-resolve))))

(with-eval-after-load 'lspmux-async
  (advice-add 'lspmux-async--popup :around #'iys/lspmux-virtual--around-popup)
  (advice-add 'lspmux-async--dismiss :after #'iys/lspmux-virtual--hide))

(defun iys/lsp-definition ()
  "跳到定义。有 lspmux 连接时发通知，否则走 xref。"
  (interactive)
  (if (lspmux-async--server)
      (call-interactively #'lspmux-async-definition)
    (call-interactively #'xref-find-definitions)))

(defun iys/lsp-hover-copy ()
  "复制当前 hover 文档（虚拟文本或 Rust 面板）到 kill-ring 与剪贴板。"
  (interactive)
  (cond
   ((and (fboundp 'iys/hover-ui-copy)
         (bound-and-true-p iys/hover-ui--visible))
    (iys/hover-ui-copy))
   ((and (bound-and-true-p iys/lsp-hover--visible)
         (stringp iys/lsp-hover--last-text)
         (not (string-empty-p iys/lsp-hover--last-text)))
    (kill-new iys/lsp-hover--last-text)
    (when (display-graphic-p)
      (ignore-errors (gui-set-selection 'CLIPBOARD iys/lsp-hover--last-text)))
    (message "已复制 hover 文档"))
   (t
    (user-error "没有可复制的 hover 文档"))))

(defun iys/lsp-hover ()
  "看光标处的文档。hover 卡片已显示时再按一次复制文档。"
  (interactive)
  (cond
   ((or (and (fboundp 'iys/hover-ui-copy)
             (bound-and-true-p iys/hover-ui--visible))
        (bound-and-true-p iys/lsp-hover--visible))
    (iys/lsp-hover-copy))
   ((lspmux-async--server)
    (call-interactively #'lspmux-async-hover))
   (t
    (call-interactively #'iys/doc-at-point))))

;; 子模块把 gd/M-./gh 绑死在 lspmux 上，没服务器就报「没有 LSP」；M-. 改回重复命令。
(with-eval-after-load 'evil
  (evil-define-minor-mode-key 'normal 'lspmux-async-mode
    (kbd "gd") #'iys/lsp-definition
    (kbd "M-.") #'repeat
    (kbd "gh") #'iys/lsp-hover
    (kbd "gy") #'iys/lsp-hover-copy))

(declare-function lspmux-async-complete "lspmux-async")
(declare-function lspmux-async-mode "lspmux-async")
(declare-function lspmux-async--server "lspmux-async")
(declare-function lspmux-async-definition "lspmux-async")
(declare-function lspmux-async-hover "lspmux-async")
(declare-function eglot-ensure "eglot")
(declare-function eglot--guess-contact "eglot" (&optional interactive))
(declare-function iys/doc-at-point "init-base")
(declare-function iys/hover-ui-copy "iys-hover-ui")
(defvar iys/hover-ui--visible)

;; ⚠ 必须 setopt（setq 不触发 defcustom 的 :set）；只有没有 maybe 路由的语言靠它才走 ts-mode
;; ⚠ 延迟到 startup hook：setopt 会载入 treesit 并生成 remap，占 init 时间
(add-hook 'emacs-startup-hook
          (lambda ()
            (setopt treesit-enabled-modes
                    '(go-ts-mode go-mod-ts-mode go-work-ts-mode
                      python-ts-mode js-ts-mode json-ts-mode
                      c++-ts-mode
                      css-ts-mode mhtml-ts-mode php-ts-mode
                      java-ts-mode lua-ts-mode ruby-ts-mode rust-ts-mode
                      yaml-ts-mode toml-ts-mode dockerfile-ts-mode
                      elixir-ts-mode heex-ts-mode)))
          -90)

;; ⚠ 这里与自带 recipe 同名的（go/gomod/c/cpp）会因 `add-to-list' 头插盖掉自带的 pin
(setq treesit-language-source-alist
      '((go         "https://github.com/tree-sitter/tree-sitter-go")
        (gomod      "https://github.com/camdencheek/tree-sitter-go-mod")
        (python     "https://github.com/tree-sitter/tree-sitter-python")
        (javascript "https://github.com/tree-sitter/tree-sitter-javascript" "master" "src")
        (c          "https://github.com/tree-sitter/tree-sitter-c")
        (cpp        "https://github.com/tree-sitter/tree-sitter-cpp")
        ;; ⚠ 钉在 2026-12-28 大重构前：zig-ts-mode 20261212.427 的 font-lock 规则与新 grammar 不兼容
        (zig        "https://github.com/tree-sitter-grammars/tree-sitter-zig"
                    "6479aa13f32f701c383083d8b28360ebd682fb7d")))

(setq read-process-output-max (* 4 1024 1024))    ; 4MB，减少 LSP 大响应的分批 I/O

(when (executable-find "rg")
  (setq xref-search-program 'ripgrep))

;; ⚠ 每个语言 ts-mode 与原生 mode 两条 hook 都挂：落点由 grammar + 白名单决定，可能落到原生 mode 或 fundamental-mode
(defconst iys/lsp-modes
  '(    (c-ts-mode          c-mode)        ; lspmux → clangd
    (c++-ts-mode        c++-mode)
    (python-ts-mode     python-mode)   ; lspmux → pyright
    (js-ts-mode         js-mode)       ; lspmux → typescript
    (typescript-ts-mode typescript-mode)
    (tsx-ts-mode        nil)           ; 无原生对应 mode
    (go-ts-mode         go-mode)       ; lspmux → gopls
    (go-mod-ts-mode     go-dot-mod-mode)
    (go-work-ts-mode    go-dot-work-mode)
    (rust-ts-mode       rust-mode)     ; lspmux → rust-analyzer
    (mhtml-ts-mode      mhtml-mode)    ; lspmux 聚合 html+css+ts
    (html-ts-mode       html-mode)
    (css-ts-mode        css-mode)      ; lspmux → vscode-css
    (bash-ts-mode       sh-mode)       ; lspmux → shfmt
    (zig-ts-mode        nil)           ; 本仓 init-zig.el 简易 mode；lspmux → zls
    (java-ts-mode       java-mode))    ; 连上 lspmux；jdtls 只在用户配置里声明
  "每个元素是 (TS-MODE 原生-MODE …)，nil 表示无对应 mode。")

(defvar iys/lspmux-config nil
  "叠到 lspmux 默认表上的配置，nil 表示不传。
结构同 lspmux.toml：:language 与 :server 是向量，工作区 lspmux.toml 仍后盖过。")
(setq lspmux-client-config iys/lspmux-config)

;; 保持 nil。哪些 mode 连 lspmux 由下面的 mode 表决定。
;; shfmt 在 lspmux 内置表里。jdtls 这类跟机器走的项写用户配置
;; （Linux ~/.config/lspmux/config.toml，Windows %AppData%\lspmux\config\config.toml），
;; 要同时写 [[language]] 和 [[server]]。Emacs 不写 servers = ["jdtls"]，
;; 否则没装的机器会关掉 Java 的 ctags。

(setq lspmux-client-auto-index nil)       ; 不自动跑 ctags；缓存仍会在保存时更新
(setq lspmux-client-events-buffer-size 0)

(defun iys/lspmux-index ()
  "让 lspmux 重新生成当前文件所在 content root 的 tags 索引（`lspmux/index`）。"
  (interactive)
  (unless buffer-file-name
    (user-error "没有访问文件"))
  (let ((conn (lspmux-client-current-connection)))
    (unless conn
      (user-error "当前 buffer 没有 lspmux 连接"))
    (lspmux-client-request conn :lspmux/index
                           (list :uri (lspmux-client-path-to-uri
                                       (expand-file-name buffer-file-name)))
                           :timeout 120)
    (message "lspmux 已重建索引")))

(defun iys/lsp--eglot-server-available-p ()
  (and buffer-file-name
       (condition-case nil
           (let ((contact (nth 3 (eglot--guess-contact))))
             (cond
              ((stringp contact) (iys/lsp--program-available-p contact))
              ((consp contact) (iys/lsp--program-available-p (car contact)))))
         (error nil))))

(defun iys/lsp--eglot-ensure ()
  (when (iys/lsp--eglot-server-available-p)
    (eglot-ensure)))

(if iys/lspmux-available-p
    (dolist (modes iys/lsp-modes)
      (dolist (m modes)
        (when m (add-hook (intern (format "%s-hook" m)) 'lspmux-client-ensure))))
  (require 'eglot)
  (dolist (modes iys/lsp-modes)
    (dolist (m modes)
      (when m (add-hook (intern (format "%s-hook" m)) #'iys/lsp--eglot-ensure)))))

;; 没有 jsconfig 的 JS 文件，typescript-language-server 默认 checkJs 为假，
;; 未定义名字（如单独一行的 dsaf）不算诊断。打开之后才会报 Cannot find name。
(setq lspmux-client-workspace-configuration
      '(:gopls (:staticcheck       :json-false
                :analyses          (:unusedparams t :shadow t)
                :usePlaceholders   t
                :completeUnimported t)
        :implicitProjectConfiguration (:checkJs t)))

(defun iys/lsp-complete ()
  "手动触发补全（C-M-i）。lspmux 可用时走异步通知，否则走 `completion-at-point'。"
  (interactive)
  (if iys/lspmux-available-p
      (progn
        (setq this-command 'lspmux-async-complete)
        (call-interactively #'lspmux-async-complete))
    (call-interactively #'completion-at-point)))

(define-key lspmux-async-mode-map (kbd "C-M-i") #'iys/lsp-complete)

(provide 'init-lsp)
