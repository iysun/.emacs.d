;;; init-gix-diff.el --- Git gutter via vendored gix-diff module -*- lexical-binding: t; -*-

(defconst iys/gix-diff--dir
  (expand-file-name "vendor/gix-diff" user-emacs-directory))

(defun iys/gix-diff--available-p ()
  "Non-nil when the prebuilt module exists for this Emacs."
  (and module-file-suffix
       (file-exists-p (expand-file-name (concat "gix-diff" module-file-suffix)
                                        iys/gix-diff--dir))))

(when (iys/gix-diff--available-p)
  (add-to-list 'load-path iys/gix-diff--dir)
  (autoload 'gix-diff-mode "gix-diff-ui" "Git diff indicators in fringe or margin." t)
  (declare-function gix-diff-mode "gix-diff-ui" (&optional arg))
  (defvar gix-diff-mode nil))

(defun iys/gix-diff--maybe-enable ()
  "Enable `gix-diff-mode' for local files inside a git worktree."
  ;; `locate-dominating-file' is cheap enough for find-file-hook, but remote
  ;; TRAMP paths would hit the network; untracked files are safe (the module
  ;; errors, the wrapper swallows it and draws nothing).
  (when (and (iys/gix-diff--available-p)
             buffer-file-name
             (not (file-remote-p buffer-file-name))
             (not (bound-and-true-p gix-diff-mode))
             (locate-dominating-file buffer-file-name ".git"))
    (gix-diff-mode 1)))

(add-hook 'find-file-hook #'iys/gix-diff--maybe-enable)

(provide 'init-gix-diff)
