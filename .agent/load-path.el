;;; -*- lexical-binding: t; -*-
(dolist (d (list "user-lisp" "user-lisp/gix" "user-lisp/evil-plugins" "user-lisp/gcmh"
                 "user-lisp/mode-line" "user-lisp/tab-line" "user-lisp/eshell-prompt"
                 "user-lisp/eshell-syntax-highlighting" "user-lisp/lsp-symbols"))
  (add-to-list 'load-path (expand-file-name d user-emacs-directory)))
