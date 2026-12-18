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

(defvar iys/gix-diff--timers (make-hash-table :test 'eql))

(defun iys/gix-diff--cancel (id)
  (when id
    (when-let* ((timer (gethash id iys/gix-diff--timers)))
      (cancel-timer timer)
      (remhash id iys/gix-diff--timers))
    (when (fboundp 'gix-diff-cancel)
      (ignore-errors (gix-diff-cancel id)))))

(defun iys/gix-diff--call-async (start-fn args on-success &optional on-error)
  "Call START-FN with ARGS on a worker thread and poll for its result.
ON-SUCCESS receives the returned string; ON-ERROR receives an error
message. Return the request id."
  (let* ((req (apply start-fn args))
         (timer nil))
    (setq timer
          (run-with-timer
           0.03 0.03
           (lambda ()
             (when (timerp timer)
               (condition-case err
                   (let ((res (gix-diff-poll req)))
                     (pcase (aref res 0)
                       (?0 nil)
                       (?1
                        (cancel-timer timer)
                        (remhash req iys/gix-diff--timers)
                        (funcall on-success (substring res 1)))
                       (?2
                        (cancel-timer timer)
                        (remhash req iys/gix-diff--timers)
                        (when on-error
                          (funcall on-error (substring res 1))))
                       (_
                        (cancel-timer timer)
                        (remhash req iys/gix-diff--timers)
                        (when on-error
                          (funcall on-error "invalid poll response")))))
                 (error
                  (cancel-timer timer)
                  (remhash req iys/gix-diff--timers)
                  (when on-error
                    (funcall on-error (error-message-string err)))))))))
    (puthash req timer iys/gix-diff--timers)
    req))

(provide 'init-gix-diff)
