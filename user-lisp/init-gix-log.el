;;; init-gix-log.el --- Git commit search and graph log -*- lexical-binding: t; -*-

(require 'init-gix-diff)
(require 'init-gix-vc)
(require 'seq)

(defgroup iys/gix-log nil
  "Git commit search and graph views."
  :group 'vc
  :prefix "iys/gix-log-")

(defcustom iys/gix-log-limit 200
  "Maximum number of commits returned by commit search."
  :type 'natnum)

(defcustom iys/gix-graph-limit 300
  "Maximum number of commits shown in the graph view."
  :type 'natnum)

(defconst iys/gix-graph--lane-faces
  '(font-lock-function-name-face
    font-lock-keyword-face
    font-lock-string-face
    font-lock-builtin-face
    font-lock-variable-name-face
    font-lock-type-face
    font-lock-constant-face)
  "Faces cycled over graph lanes.")

(defun iys/gix-log--available-p ()
  (and (iys/gix-diff--available-p)
       (condition-case nil (require 'gix-diff nil t) (error nil))
       (fboundp 'gix-diff-log-async)
       (fboundp 'gix-diff-graph-async)
       (fboundp 'gix-diff-poll)))

(defun iys/gix-log--parse (json)
  (json-parse-string json
                     :array-type 'list
                     :object-type 'alist
                     :null-object nil
                     :false-object nil))

(defun iys/gix-log--format-time (seconds)
  (if (numberp seconds)
      (format-time-string "%Y-%m-%d %H:%M" seconds)
    ""))

(defun iys/gix-log--candidate (commit)
  (propertize
   (format "%s  %s  %-12s  %s"
           (or (alist-get 'short commit) "")
           (format-time-string "%Y-%m-%d" (or (alist-get 'time commit) 0))
           (or (alist-get 'author commit) "")
           (or (alist-get 'summary commit) ""))
   'consult--candidate commit))

(defun iys/gix-log--async-source (dir)
  (lambda (async)
    (let ((req nil)
          (generation 0))
      (lambda (action)
        (if (stringp action)
            (let ((gen (setq generation (1+ generation))))
              (when req
                (iys/gix-diff--cancel req)
                (setq req nil))
              (setq req
                    (iys/gix-diff--call-async
                     #'gix-diff-log-async
                     (list dir action iys/gix-log-limit nil)
                     (lambda (json)
                       (when (= gen generation)
                         (setq req nil)
                         (let ((commits
                                (condition-case err
                                    (iys/gix-log--parse json)
                                  (error
                                   (message "gix-log failed: %s"
                                            (error-message-string err))
                                   nil))))
                           (funcall async 'flush)
                           (funcall async commits))))
                     (lambda (msg)
                       (when (= gen generation)
                         (setq req nil)
                         (message "gix-log failed: %s" msg)
                         (funcall async 'flush)
                         (funcall async nil))))))
          (when (and req (memq action '(cancel destroy exit)))
            (iys/gix-diff--cancel req)
            (setq req nil
                  generation (1+ generation)))
          (funcall async action))))))

(defun iys/gix-log--details (commit)
  (let* ((refs (alist-get 'refs commit))
         (parents (alist-get 'parents commit))
         (uncommitted (alist-get 'uncommitted commit))
         (id (or (alist-get 'id commit)
                 (alist-get 'commit commit)
                 ""))
         (author (or (alist-get 'author commit) ""))
         (email (or (alist-get 'email commit) ""))
         (time (if uncommitted
                   "uncommitted"
                 (format-time-string "%Y-%m-%d %H:%M:%S"
                                     (or (alist-get 'time commit) 0))))
         (message (or (alist-get 'message commit)
                      (alist-get 'summary commit)
                      "")))
    (concat
     (format "commit %s\n" id)
     (format "Author: %s%s\n" author
             (if (string-empty-p email) "" (format " <%s>" email)))
     (format "Date:   %s\n" time)
     (when refs
       (format "Refs:   %s\n" (string-join refs ", ")))
     (when parents
       (format "Parents: %s\n" (string-join parents " ")))
     "\n"
     message "\n")))

(defun iys/gix-log--preview (commit)
  (when (and (fboundp 'posframe-show)
             (fboundp 'posframe-delete)
             (display-graphic-p))
    (let ((buf " *iys-gix-commit-preview*"))
      (if (null commit)
          (ignore-errors (posframe-delete buf))
        (let ((b (get-buffer-create buf)))
          (with-current-buffer b
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert (iys/gix-log--details commit))))
          (posframe-show
           b
           :poshandler 'posframe-poshandler-frame-center
           :font-height 1.0
           :font-width 1.0
           :border-width 2
           :background-color (face-attribute 'default :background)
           :border-color (face-attribute 'highlight :background)))))))

(defun iys/gix-log--state (root)
  (lambda (action cand)
    (pcase action
      ('preview (iys/gix-log--preview cand))
      ('exit (iys/gix-log--preview nil))
      ('return (when cand
                 (iys/gix-vc-show-commit
                  (or (alist-get 'id cand) (alist-get 'commit cand))
                  root))))))

;;;###autoload
(defun iys/consult-git-log ()
  "Search commits in the current git repository with consult."
  (interactive)
  (require 'consult)
  (unless (iys/gix-log--available-p)
    (user-error "gix-diff module is not available"))
  (let* ((root (and-let* ((dir (locate-dominating-file default-directory ".git")))
                     (expand-file-name dir))))
    (unless root
      (user-error "Not in a git repository"))
    (consult--read
     (consult--async-pipeline
      (consult--async-min-input)
      (consult--async-throttle)
      (iys/gix-log--async-source root)
      (consult--async-map #'iys/gix-log--candidate))
     :prompt "Git Log: "
     :require-match t
     :sort nil
     :lookup #'consult--lookup-candidate
     :category 'iys/gix-log
     :history '(:input iys/gix-log--history)
     :state (iys/gix-log--state root))))

(defun iys/gix-graph--color-graph (graph)
  (let ((i 0)
        (len (length graph))
        (pieces nil))
    (while (< i len)
      (let* ((lane (/ i 2))
             (face (nth (mod lane (length iys/gix-graph--lane-faces))
                        iys/gix-graph--lane-faces))
             (ch (aref graph i)))
        (push (propertize (char-to-string ch) 'face face) pieces))
      (setq i (1+ i)))
    (apply #'concat (nreverse pieces))))

(defun iys/gix-graph--format-row (row)
  (let* ((refs (alist-get 'refs row))
         (graph (or (alist-get 'graph row) ""))
         (short (or (alist-get 'short row) ""))
         (time (or (alist-get 'time row) 0))
         (author (or (alist-get 'author row) ""))
         (summary (or (alist-get 'summary row) "")))
    (concat
     (iys/gix-graph--color-graph graph)
     " "
     (propertize short 'face 'font-lock-constant-face)
     (if refs
         (concat " " (propertize (format "(%s)" (string-join refs ", "))
                                 'face 'font-lock-keyword-face))
       "")
     " "
     (propertize (format-time-string "%Y-%m-%d" time)
                 'face 'font-lock-comment-face)
     " "
     (propertize author 'face 'font-lock-function-name-face)
     " "
     summary)))

(define-derived-mode iys/gix-graph-mode special-mode "Gix-Graph"
  "Major mode for `*gix-graph*'."
  (setq-local truncate-lines t)
  (display-line-numbers-mode -1))

(defvar-keymap iys/gix-graph-mode-map
  :parent special-mode-map
  "d" #'iys/gix-graph-diff
  "=" #'iys/gix-graph-diff
  "l" #'iys/gix-graph-log
  "w" #'iys/gix-graph-copy-id)

(defvar-local iys/gix-graph--dir nil)
(defvar-local iys/gix-graph--limit nil)
(defvar-local iys/gix-graph--request-id nil)

(defun iys/gix-graph--current-id ()
  (or (get-text-property (line-beginning-position) 'iys/gix-graph-commit)
      (user-error "No commit on this line")))

(defun iys/gix-graph-diff ()
  "Show this commit's changeset diff using native VC."
  (interactive)
  (iys/gix-vc-diff-commit (iys/gix-graph--current-id)
                          (or iys/gix-graph--dir default-directory)))

(defun iys/gix-graph-log ()
  "Show native VC log positioned at this commit."
  (interactive)
  (iys/gix-vc-log (or iys/gix-graph--dir default-directory)
                  (iys/gix-graph--current-id)))

(defun iys/gix-graph-copy-id ()
  "Copy this commit id to the kill ring."
  (interactive)
  (let ((id (iys/gix-graph--current-id)))
    (kill-new id)
    (message "%s" id)))

(defun iys/gix-graph--render (buf dir limit)
  (let ((root (or (and-let* ((d (locate-dominating-file dir ".git")))
                     (expand-file-name d))
                   dir))
        (loading (propertize (format "Git graph %s (loading...)\n\n" dir)
                             'face 'font-lock-variable-name-face)))
    (with-current-buffer buf
      (when iys/gix-graph--request-id
        (iys/gix-diff--cancel iys/gix-graph--request-id))
      (setq-local iys/gix-graph--request-id nil)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert loading))
      (setq-local iys/gix-graph--request-id
                  (iys/gix-diff--call-async
                   #'gix-diff-graph-async
                   (list dir limit nil)
                   (lambda (json)
                     (when (buffer-live-p buf)
                       (with-current-buffer buf
                         (setq-local iys/gix-graph--request-id nil)
                         (condition-case err
                             (let ((rows (iys/gix-log--parse json))
                                   (inhibit-read-only t))
                               (erase-buffer)
                               (insert (propertize
                                        (format "Git graph %s (%d commits)\n\n"
                                                root (length rows))
                                        'face 'font-lock-variable-name-face))
                               (dolist (row rows)
                                 (insert (propertize (iys/gix-graph--format-row row)
                                                     'iys/gix-graph-commit (alist-get 'id row))
                                         "\n"))
                               (goto-char (point-min)))
                           (error
                            (message "gix-graph failed: %s"
                                     (error-message-string err)))))))
                   (lambda (msg)
                     (when (buffer-live-p buf)
                       (with-current-buffer buf
                         (setq-local iys/gix-graph--request-id nil)
                         (let ((inhibit-read-only t))
                           (erase-buffer)
                           (insert (propertize (format "Git graph %s failed: %s\n" root msg)
                                               'face 'error)))))))))))

;;;###autoload
(defun iys/gix-graph (&optional arg)
  "Show a graph log of the current git repository.
With numeric prefix ARG, show ARG commits."
  (interactive "P")
  (unless (iys/gix-log--available-p)
    (user-error "gix-diff module is not available"))
  (let* ((root (and-let* ((dir (locate-dominating-file default-directory ".git")))
                     (expand-file-name dir))))
    (unless root
      (user-error "Not in a git repository"))
    (let* ((limit (if (numberp arg) (max 1 arg) iys/gix-graph-limit))
           (buf (get-buffer-create "*gix-graph*")))
      (with-current-buffer buf
        (iys/gix-graph-mode)
        (setq-local iys/gix-graph--dir root)
        (setq-local iys/gix-graph--limit limit))
      (condition-case err
          (iys/gix-graph--render buf root limit)
        (error
         (message "gix-graph failed: %s" (error-message-string err))))
      (display-buffer buf))))

;;;###autoload
(defun iys/gix-graph-refresh ()
  "Refresh the current gix graph buffer."
  (interactive)
  (unless (derived-mode-p 'special-mode)
    (user-error "Not in a graph buffer"))
  (let ((buf (current-buffer))
        (dir (and (boundp 'iys/gix-graph--dir) iys/gix-graph--dir))
        (limit (and (boundp 'iys/gix-graph--limit) iys/gix-graph--limit)))
    (unless dir
      (user-error "Not in a gix graph buffer"))
    (iys/gix-graph--render buf dir limit)))

(provide 'init-gix-log)
