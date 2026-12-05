;; -*- lexical-binding: t; -*-
;; 有 lspmux 连接时 gd/M-. 发 lspmux/definition，不走会在主线程上等待的 xref。
;; 没有服务器（如 emacs-lisp）时 `iys/lsp-definition' 仍走 xref。

(provide 'init-navigation)
