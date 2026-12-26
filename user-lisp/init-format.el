;;; init-format.el --- 格式化当前 buffer -*- lexical-binding: t; -*-

(declare-function lspmux-client-current-connection "lspmux-client")
(declare-function lspmux-client-format-buffer "lspmux-client")
(declare-function eglot-current-server "eglot")
(declare-function eglot-format-buffer "eglot")

(defun iys/format-buffer ()
  "格式化当前 buffer（lspmux，缺失时走 eglot）。"
  (interactive)
  (cond
   ((lspmux-client-current-connection)
    (call-interactively #'lspmux-client-format-buffer))
   ((and (fboundp 'eglot-current-server)
         (eglot-current-server))
    (call-interactively #'eglot-format-buffer))
   (t (user-error "当前 buffer 没有 LSP 连接"))))

(provide 'init-format)
