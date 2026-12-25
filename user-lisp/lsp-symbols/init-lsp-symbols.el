;;; init-lsp-symbols.el --- LSP workspace/symbol 搜索（内置 xref）  -*- lexical-binding: t; -*-

;; 由 init-lsp.el require。lspmux-client 的 xref 后端实现 `xref-backend-apropos'
;; （发 workspace/symbol），结果走内置 `*xref*' buffer。

(defun iys/lsp-symbols ()
  "在 LSP 工作区符号里搜索（workspace/symbol）。
有 lspmux 连接时由 lspmux-client 的 xref 后端发出；没有 LSP/xref 后端时报错提示。
输入框不预填，光标处的符号只由内置 `xref-find-apropos' 作为默认值提供（RET 采用、M-n 拉进输入框）。"
  (interactive)
  (if (not (xref-find-backend))
      (user-error "当前 buffer 没有 LSP/xref 后端，M-s s 用不了：先 M-x lspmux-client-mode 或建 tags 索引")
    (call-interactively #'xref-find-apropos)))

(provide 'init-lsp-symbols)
;;; init-lsp-symbols.el ends here
