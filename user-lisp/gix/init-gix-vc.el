;;; init-gix-vc.el --- Native VC actions for gix views -*- lexical-binding: t; -*-

(require 'vc)
(require 'vc-git nil t)

(defun iys/gix-vc--root (&optional dir)
  (let* ((path (expand-file-name (or dir default-directory)))
         (d (if (file-directory-p path) path (file-name-directory path))))
    (when d
      (when-let* ((root (locate-dominating-file d ".git")))
        (expand-file-name root)))))

(defun iys/gix-vc--backend (root)
  (or (ignore-errors (vc-responsible-backend root)) 'Git))

(defun iys/gix-vc-diff-commit (rev &optional dir)
  "Show REV's changeset diff in *vc-diff* using Emacs VC."
  (let* ((root (or (iys/gix-vc--root dir)
                   (user-error "Not in a git repository")))
         (default-directory root)
         (backend (iys/gix-vc--backend root))
         (parent (ignore-errors
                   (vc-call-backend backend 'previous-revision nil rev))))
    (vc-diff-internal nil (list backend (list root)) parent rev nil)))

(defun iys/gix-vc-file-diff (file)
  "Show FILE's working-tree diff using `vc-diff'."
  (let ((buf (find-file-noselect file)))
    (with-current-buffer buf
      (vc-diff nil t))))

(defun iys/gix-vc-log (&optional path rev limit is-start-revision)
  "Show native VC log for PATH (file or repo root).
REV positions point at that revision; LIMIT limits entries.
When IS-START-REVISION is non-nil, start the log at REV."
  (let* ((path (expand-file-name (or path default-directory)))
         (root (or (iys/gix-vc--root path)
                   (user-error "Not in a git repository")))
         (default-directory root)
         (backend (iys/gix-vc--backend root))
         (files (if (file-directory-p path) (list root) (list path)))
         (limit (or limit
                    (and (bound-and-true-p vc-log-show-limit)
                         (plusp vc-log-show-limit)
                         vc-log-show-limit))))
    (vc-print-log-internal backend files rev is-start-revision limit)))

(defun iys/gix-vc-show-commit (rev &optional dir)
  "Show REV's commit entry in a native VC log buffer."
  (let* ((root (or (iys/gix-vc--root dir)
                   (user-error "Not in a git repository")))
         (default-directory root)
         (backend (iys/gix-vc--backend root))
         (vc-log-short-style nil))
    (vc-print-log-internal backend (list root) rev t 1)))

(defun iys/gix-vc-find-file-at-rev (file rev)
  "Visit FILE at REV using native `vc-revision-other-window'."
  (let ((vc-find-revision-no-save t)
        (buf (find-file-noselect file)))
    (with-current-buffer buf
      (vc-revision-other-window rev))))

(defun iys/gix-vc-annotate (file &optional rev)
  "Run native `vc-annotate' for FILE, optionally at REV."
  (require 'vc-annotate)
  (let* ((file (expand-file-name file))
         (rev (or rev (vc-working-revision file))))
    (vc-annotate file rev)))

(defun iys/gix-vc-dir (&optional dir)
  "Open native `vc-dir' for the repository containing DIR."
  (interactive)
  (let* ((root (or (iys/gix-vc--root (or dir default-directory))
                   (user-error "Not in a git repository"))))
    (vc-dir root)))

(provide 'init-gix-vc)
