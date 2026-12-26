;;; test-gix-status.el --- gix-status 纯函数测试 -*- lexical-binding: t; -*-

(require 'ert)
(require 'init-gix-status)

(ert-deftest iys-test-gix-status-parse ()
  (let* ((json '((entries .
                  (((path . "src/a.c") (staged . "M") (worktree . " "))
                   ((path . "src/b.c") (staged . " ") (worktree . "?"))
                   ((path . "src/new.c") (staged . "A") (worktree . " "))))
                 (branch . "main")
                 (head . "abc123")))
         (state (iys/gix-status--parse json "/repo/"))
         (map (plist-get state :map)))
    (should (equal (plist-get state :branch) "main"))
    (should (equal (plist-get state :head) "abc123"))
    (should (= (length (plist-get state :entries)) 3))
    (should (equal (gethash "src/a.c" map) '("M" . " ")))
    (should (equal (gethash "src/b.c" map) '(" " . "?")))
    (should (equal (iys/gix-status--code (gethash "src/b.c" map)) "??"))
    (should (eq (iys/gix-status--entry-face " " "?") 'iys/gix-status-untracked))
    (should (eq (iys/gix-status--entry-face "U" " ") 'iys/gix-status-conflict))
    (should (eq (iys/gix-status--entry-face "D" " ") 'iys/gix-status-deleted))
    (should (eq (iys/gix-status--entry-face "A" " ") 'iys/gix-status-added))
    (should (eq (iys/gix-status--entry-face "M" " ") 'iys/gix-status-modified))))

(provide 'test-gix-status)
;;; test-gix-status.el ends here
