;;; init-lsp-symbols.el --- LSP workspace/symbol 搜索（内置 xref）  -*- lexical-binding: t; -*-

;; 由 init-lsp.el require。lspmux-client 的 xref 后端实现 `xref-backend-apropos'
;; （发 workspace/symbol），结果走内置 `*xref*' buffer。

(defun iys/lsp-symbols ()
  "在 LSP 工作区符号里搜索（workspace/symbol），用光标处的符号作初始输入。
有 lspmux 连接时由 lspmux-client 的 xref 后端发出；没有 LSP/xref 后端时报错提示。"
  (interactive)
  (if (not (xref-find-backend))
      (user-error "当前 buffer 没有 LSP/xref 后端，M-s s 用不了：先 M-x lspmux-client-mode 或建 tags 索引")
    (xref-find-apropos
     (minibuffer-with-setup-hook #'iys/search--select-seed
       (read-string "Search for pattern (word list or regexp): "
                    (iys/search-seed) 'xref--read-pattern-history)))))

(provide 'init-lsp-symbols)
;;; init-lsp-symbols.el ends here
