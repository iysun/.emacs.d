;;; init-gix-status.el --- Git status views, dired and marginalia integration -*- lexical-binding: t; -*-

(require 'init-gix-diff)
(require 'seq)

(defgroup iys/gix-status nil
  "Git status display and completion annotations."
  :group 'vc
  :prefix "iys/gix-status-")

(defcustom iys/gix-status-cache-ttl 2.0
  "Seconds to cache repository status before recomputing."
  :type 'number)

(defface iys/gix-status-added
  '((t :inherit diff-added))
  "Face for added files.")

(defface iys/gix-status-modified
  '((t :inherit diff-changed))
  "Face for modified files.")

(defface iys/gix-status-deleted
  '((t :inherit diff-removed))
  "Face for deleted files.")

(defface iys/gix-status-untracked
  '((t :inherit font-lock-warning-face))
  "Face for untracked files.")

(defface iys/gix-status-conflict
  '((t :inherit error))
  "Face for conflicted files.")

(defvar iys/gix-status--cache (make-hash-table :test 'equal))
(defvar iys/gix-status--pending (make-hash-table :test 'equal))
(defvar iys/gix-status-update-hook nil
  "Hook run with ROOT after an asynchronous status refresh completes.")

(defun iys/gix-status--available-p ()
  (and (iys/gix-diff--available-p)
       (condition-case nil (require 'gix-diff nil t) (error nil))
       (fboundp 'gix-diff-status-async)
       (fboundp 'gix-diff-poll)))

(defun iys/gix-status--entry-rank (staged worktree)
  (cond
   ((or (equal staged "U") (equal worktree "U")) 5)
   ((or (equal staged "D") (equal worktree "D")) 4)
   ((or (member staged '("M" "R" "C" "T"))
        (member worktree '("M" "R" "C" "T"))) 3)
   ((or (equal staged "A") (equal worktree "?")) 2)
   (t 1)))

(defun iys/gix-status--entry-face (staged worktree)
  (pcase (iys/gix-status--entry-rank staged worktree)
    (5 'iys/gix-status-conflict)
    (4 'iys/gix-status-deleted)
    (3 'iys/gix-status-modified)
    (2 (if (equal worktree "?")
           'iys/gix-status-untracked
         'iys/gix-status-added))
    (_ nil)))

(defun iys/gix-status--code (entry)
  (let ((staged (or (car entry) " "))
        (worktree (or (cdr entry) " ")))
    (if (equal worktree "?")
        "??"
      (concat staged worktree))))

(defun iys/gix-status--put (map path entry)
  (let ((old (gethash path map)))
    (when (or (null old)
              (> (iys/gix-status--entry-rank (car entry) (cdr entry))
                 (iys/gix-status--entry-rank (car old) (cdr old))))
      (puthash path entry map))))

(defun iys/gix-status--parse (json root)
  (let* ((entries-json (alist-get 'entries json))
         (map (make-hash-table :test 'equal))
         (entries nil))
    (dolist (e entries-json)
      (let* ((path (alist-get 'path e))
             (staged (alist-get 'staged e))
             (worktree (alist-get 'worktree e))
             (entry (cons staged worktree)))
        (push (list path staged worktree) entries)
        (iys/gix-status--put map path entry)
        (let ((dir (file-name-directory path)))
          (while dir
            (iys/gix-status--put map dir entry)
            (setq dir (file-name-directory (directory-file-name dir)))))))
    (list :root root
          :branch (alist-get 'branch json)
          :head (alist-get 'head json)
          :entries (nreverse entries)
          :map map)))

(defun iys/gix-status--root-for (path)
  (let* ((path (expand-file-name (or path default-directory)))
         (dir (if (file-directory-p path)
                  path
                (file-name-directory path))))
    (when dir
      (when-let* ((root (locate-dominating-file dir ".git")))
        (file-name-as-directory (expand-file-name root))))))

(defun iys/gix-status--cancel (root)
  (when-let* ((id (gethash root iys/gix-status--pending)))
    (iys/gix-diff--cancel id)
    (remhash root iys/gix-status--pending)))

(defun iys/gix-status--start (root)
  (when (and (iys/gix-status--available-p)
             (not (file-remote-p root)))
    (let ((id (iys/gix-diff--call-async
               #'gix-diff-status-async
               (list root)
               (lambda (json)
                 (remhash root iys/gix-status--pending)
                 (condition-case err
                     (let* ((parsed (json-parse-string
                                     json
                                     :array-type 'list
                                     :object-type 'alist
                                     :null-object nil
                                     :false-object nil))
                            (canonical (or (alist-get 'root parsed) root))
                            (data (iys/gix-status--parse parsed canonical)))
                       (puthash root (cons (float-time) data)
                                iys/gix-status--cache)
                       (run-hook-with-args 'iys/gix-status-update-hook root))
                   (error
                    (message "gix-status failed: %s"
                             (error-message-string err)))))
               (lambda (msg)
                 (remhash root iys/gix-status--pending)
                 (message "gix-status failed: %s" msg)))))
      (puthash root id iys/gix-status--pending)
      id)))

(defun iys/gix-status--raw (root &optional force)
  (let* ((root (file-name-as-directory (expand-file-name root)))
         (cached (gethash root iys/gix-status--cache))
         (now (float-time)))
    (when (and force (gethash root iys/gix-status--pending))
      (iys/gix-status--cancel root))
    (when (or force (null cached)
              (> (- now (car cached)) iys/gix-status-cache-ttl))
      (unless (gethash root iys/gix-status--pending)
        (iys/gix-status--start root)))
    (cdr (gethash root iys/gix-status--cache))))

(defun iys/gix-status--for-dir (dir)
  (when-let* ((root (iys/gix-status--root-for dir)))
    (iys/gix-status--raw root)))

(defun iys/gix-status--for-file (file)
  (let* ((path (expand-file-name file))
         (dir (if (file-directory-p path)
                  path
                (file-name-directory path))))
    (when-let* ((root (iys/gix-status--root-for path))
                (data (iys/gix-status--raw root)))
      (let* ((rel (file-relative-name path root))
             (rel (replace-regexp-in-string "\\\\" "/" rel))
             (map (plist-get data :map)))
        (or (gethash rel map)
            (and (file-directory-p path)
                 (gethash (concat (directory-file-name rel) "/") map)))))))

(defun iys/gix-status-invalidate (&optional root)
  "Clear cached git status. With ROOT, clear only that repository."
  (interactive)
  (if root
      (let ((root (file-name-as-directory (expand-file-name root))))
        (remhash root iys/gix-status--cache)
        (iys/gix-status--cancel root))
    (maphash (lambda (root id)
               (iys/gix-diff--cancel id))
             iys/gix-status--pending)
    (setq iys/gix-status--pending (make-hash-table :test 'equal)
          iys/gix-status--cache (make-hash-table :test 'equal))))

(defun iys/gix-dired--annotate ()
  "Annotate the current dired buffer with git status markers."
  (when (and (derived-mode-p 'dired-mode)
             (not (file-remote-p default-directory))
             (iys/gix-status--available-p))
    (when-let* ((root (iys/gix-status--root-for default-directory))
                (data (iys/gix-status--raw root)))
      (let ((map (plist-get data :map)))
        (remove-overlays (point-min) (point-max) 'iys/gix-status t)
        (save-excursion
          (goto-char (point-min))
          (while (not (eobp))
            (let* ((p (ignore-errors (dired-move-to-filename)))
                   (name (and p (ignore-errors (dired-get-filename t t)))))
              (when (and p name (not (member name '("." ".."))))
                (let* ((full (expand-file-name name default-directory))
                       (is-dir (eq (char-after
                                    (save-excursion
                                      (goto-char (line-beginning-position))
                                      (skip-chars-forward " \t")
                                      (point)))
                                   ?d))
                       (rel (file-relative-name full root))
                       (rel (replace-regexp-in-string "\\\\" "/" rel))
                       (key (if is-dir
                                (concat (directory-file-name rel) "/")
                              rel))
                       (entry (gethash key map))
                       (code (if entry
                                 (iys/gix-status--code entry)
                               "  "))
                       (face (and entry
                                  (iys/gix-status--entry-face
                                   (car entry) (cdr entry))))
                       (prefix-ov (make-overlay p p))
                       (name-ov (make-overlay p (line-end-position))))
                  (overlay-put prefix-ov 'iys/gix-status t)
                  (overlay-put prefix-ov 'before-string
                               (propertize (concat code " ") 'face face))
                  (when face
                    (overlay-put name-ov 'iys/gix-status t)
                    (overlay-put name-ov 'face face)))))
            (forward-line 1)))))))

(defun iys/gix-status--marginalia-path (cand)
  (when (fboundp 'marginalia--full-candidate)
    (with-current-buffer (if-let* ((win (active-minibuffer-window)))
                            (window-buffer win)
                          (current-buffer))
      (let ((full (marginalia--full-candidate cand)))
        (unless (marginalia--remote-file-p full)
          (expand-file-name full))))))

(defun iys/gix-status--marginalia-annotate (orig cand)
  (let ((base (funcall orig cand)))
    (if-let* ((path (iys/gix-status--marginalia-path cand))
              (entry (iys/gix-status--for-file path)))
        (let* ((code (iys/gix-status--code entry))
               (face (iys/gix-status--entry-face (car entry) (cdr entry)))
               (prefix (propertize code 'face face))
               (base (or base "")))
          (if (and (> (length base) 0)
                   (eq (get-text-property 0 'marginalia--align base) t))
              (concat (substring base 0 1) prefix (substring base 1))
            (concat prefix " " base)))
      base)))

(defun iys/gix-dired--status-updated (root)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'dired-mode)
                 (not (file-remote-p default-directory))
                 (equal (iys/gix-status--root-for default-directory) root))
        (iys/gix-dired--annotate)))))

(add-hook 'dired-after-readin-hook #'iys/gix-dired--annotate)
(add-hook 'iys/gix-status-update-hook #'iys/gix-dired--status-updated)

(with-eval-after-load 'marginalia
  (advice-add 'marginalia-annotate-file :around
              #'iys/gix-status--marginalia-annotate))

(provide 'init-gix-status)
