;; -*- lexical-binding: t; -*-

(declare-function lspmux-client-current-connection "lspmux-client")
(declare-function lspmux-client-format-buffer "lspmux-client")

(defun iys/format-buffer ()
  "格式化当前 buffer（lspmux）。"
  (interactive)
  (unless (lspmux-client-current-connection)
    (user-error "当前 buffer 没有 lspmux 连接"))
  (call-interactively #'lspmux-client-format-buffer))

(provide 'init-format)
