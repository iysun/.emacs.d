;;; init-lsp-symbols.el --- LSP workspace/symbol 搜索（consult 界面）  -*- lexical-binding: t; -*-

;; 由 init-lsp.el require；lspmux-client 与 consult 都是按需加载。

(declare-function lspmux-client-current-connection "lspmux-client")
(declare-function lspmux-client-capability-p "lspmux-client")
(declare-function lspmux-client-uri-to-path "lspmux-client")
(declare-function lspmux-client-async-request "lspmux-client")

(defconst iys/lsp-symbol-kind-names
  ["Unknown" "File" "Module" "Namespace" "Package" "Class" "Method"
   "Property" "Field" "Constructor" "Enum" "Interface" "Function"
   "Variable" "Constant" "String" "Number" "Boolean" "Array" "Object"
   "Key" "Null" "EnumMember" "Struct" "Event" "Operator" "TypeParameter"])

(defun iys/lsp--servers ()
  "Return lspmux connections supporting workspace/symbol."
  (let ((conn (lspmux-client-current-connection)))
    (when (and conn (lspmux-client-capability-p conn :workspaceSymbolProvider))
      (list conn))))

(defconst iys/lsp-symbol-narrow
  '((?c . "Class") (?f . "Function") (?e . "Enum") (?i . "Interface")
    (?m . "Module") (?n . "Namespace") (?p . "Package") (?s . "Struct")
    (?t . "Type Parameter") (?v . "Variable")
    (?A . "Array") (?B . "Boolean") (?C . "Constant") (?E . "Enum Member")
    (?F . "Field") (?M . "Method") (?N . "Number") (?O . "Object")
    (?P . "Property") (?S . "String") (?o . "Other")))

(defvar iys/lsp-symbols--history nil)

(defun iys/lsp--candidate (info)
  "Turn an LSP SymbolInformation INFO into a consult candidate."
  (let* ((loc (plist-get info :location))
         (start (plist-get (plist-get loc :range) :start))
         (path (lspmux-client-uri-to-path (plist-get loc :uri)))
         (rel (file-relative-name path))
         (shown (if (string-prefix-p ".." rel) (abbreviate-file-name path) rel))
         (kind (aref iys/lsp-symbol-kind-names
                     (min (1- (length iys/lsp-symbol-kind-names))
                          (max 0 (or (plist-get info :kind) 0))))))
    (propertize (format "%s %s:%d" (plist-get info :name) shown
                        (1+ (or (plist-get start :line) 0)))
                'consult--type (or (car (rassoc kind iys/lsp-symbol-narrow)) ?o)
                'consult--candidate info)))

(defun iys/lsp--marker (info open)
  "Return the marker of INFO, using OPEN to visit files."
  (let* ((loc (plist-get info :location))
         (start (plist-get (plist-get loc :range) :start)))
    (consult--marker-from-line-column
     (funcall (or open #'find-file) (lspmux-client-uri-to-path (plist-get loc :uri)))
     (1+ (or (plist-get start :line) 0))
     (or (plist-get start :character) 0))))

(defun iys/lsp--state ()
  "Preview/jump state for `iys/lsp-symbols'."
  (let ((open (consult--temporary-files))
        (jump (consult--jump-state)))
    (lambda (action info)
      (when (eq action 'exit) (funcall open))
      (funcall jump action (and info (iys/lsp--marker info open))))))

(defun iys/lsp--async-source (servers)
  "Return a consult async source querying SERVERS for workspace symbols."
  (lambda (async)
    (lambda (action)
      (if (stringp action)
          (let (responses)
            (dolist (server servers)
              (lspmux-client-async-request
               server :workspace/symbol (list :query action)
               :success-fn (lambda (resp)
                             (setq responses (append responses (append resp nil)))
                             (funcall async 'flush)
                             (funcall async responses))
               :error-fn (lambda (&rest _) (message "workspace/symbol 失败"))
               :timeout-fn (lambda () (message "workspace/symbol 超时"))))
            (funcall async action))
        (funcall async action)))))

(defun iys/lsp--xref-find-apropos ()
  "`xref-find-apropos'，但把光标处内容作为初始输入（原生实现只放默认值，不填进 minibuffer）。"
  (if (not (xref-find-backend))
      (user-error "当前 buffer 没有 LSP/xref 后端，M-s s 用不了：先 M-x lspmux-client-mode 或建 tags 索引")
    (xref-find-apropos
     (minibuffer-with-setup-hook #'iys/search--select-seed
       (read-string "Search for pattern (word list or regexp): "
                    (iys/search-seed) 'xref--read-pattern-history)))))

(defun iys/lsp-symbols ()
  "在 LSP 工作区符号里搜索（workspace/symbol），用光标处的符号作初始输入。
没有 lspmux 连接时退化为 `xref-find-apropos'。"
  (interactive)
  (require 'consult)
  (let ((servers (iys/lsp--servers)))
    (if (not servers)
        (iys/lsp--xref-find-apropos)
      (let* ((project (project-current nil))
             (default-directory
              (or (and project (project-root project))
                  default-directory)))
        (minibuffer-with-setup-hook #'iys/search--select-seed
          (consult--read
           (consult--async-pipeline
            (consult--async-min-input)
            (consult--async-throttle)
            (iys/lsp--async-source servers)
            (consult--async-map #'iys/lsp--candidate)
            (consult--async-highlight))
           :require-match t
           :prompt "LSP Symbols: "
           :sort t
           :initial (iys/search-seed)
           :history '(:input iys/lsp-symbols--history)
           :category 'iys/lsp-symbols
           :lookup #'consult--lookup-candidate
           :group (consult--type-group iys/lsp-symbol-narrow)
           :narrow (consult--type-narrow iys/lsp-symbol-narrow)
           :state (iys/lsp--state))
          (run-hooks 'consult-after-jump-hook))))))

(provide 'init-lsp-symbols)
;;; init-lsp-symbols.el ends here
