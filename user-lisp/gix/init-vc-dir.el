;;; init-vc-dir.el --- Native vc-dir enhancements -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'init-gix-status)

(declare-function vc-dir-marked-files "vc-dir")
(declare-function vc-dir-marked-only-files-and-states "vc-dir")
(declare-function vc-dir-child-files-and-states "vc-dir")
(declare-function vc-dir-refresh "vc-dir")
(declare-function vc-dir-busy "vc-dir")
(declare-function vc-dir-fileinfo->name "vc-dir")
(declare-function vc-dir-fileinfo->directory "vc-dir")
(declare-function vc-dir-fileinfo->marked "vc-dir")
(declare-function vc-dir-update "vc-dir" (entries buffer &optional noinsert))
(declare-function ewoc-nth "ewoc" (ewoc n))
(declare-function ewoc-next "ewoc" (ewoc node))
(declare-function ewoc-location "ewoc" (node))
(declare-function ewoc-data "ewoc" (node))

(defvar-local iys/vc-dir--root nil)
(defvar-local iys/vc-dir--overlays nil)

(defface iys/vc-dir-marked-line
  '((t :inherit secondary-selection :extend t))
  "Face for marked vc-dir rows.")

(defface iys/vc-dir-mark-explicit
  '((t :inherit success :weight bold))
  "Face for explicitly marked vc-dir entries.")

(defface iys/vc-dir-mark-implicit
  '((t :inherit font-lock-warning-face))
  "Face for entries selected via a marked parent directory.")

(defconst iys/vc-dir--update-commands
  '(vc-dir-mark vc-dir-unmark vc-dir-mark-all-files vc-dir-unmark-all-files
    vc-dir-toggle-mark vc-dir-mark-by-regexp vc-dir-unmark-file-up
    vc-dir-mark-file vc-dir-unmark-file vc-dir-mark-unregistered-files
    vc-dir-mark-registered-files vc-dir-mark-files vc-dir-mark-state-files
    vc-dir-hide-up-to-date vc-dir-hide-state vc-dir-kill-line
    iys/vc-dir-stage iys/vc-dir-unstage))

(defun iys/vc-dir--root-dir ()
  (or iys/vc-dir--root
      (and (fboundp 'iys/gix-status--root-for)
           (iys/gix-status--root-for default-directory))
      default-directory))

(defun iys/vc-dir--target-files ()
  (require 'vc-dir)
  (let ((files
         (if (vc-dir-marked-files)
             (mapcar #'car (vc-dir-marked-only-files-and-states))
           (mapcar #'car (vc-dir-child-files-and-states)))))
    (setq files (delete-dups (delq nil files)))
    (unless files
      (user-error "No files selected"))
    files))

(defun iys/vc-dir--refresh ()
  (when (derived-mode-p 'vc-dir-mode)
    (if (vc-dir-busy)
        (let ((buf (current-buffer)))
          (run-with-timer
           0.1 nil
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (unless (vc-dir-busy)
                   (vc-dir-refresh)))))))
      (vc-dir-refresh))))

(defun iys/vc-dir--run-git (args files)
  (let* ((root (file-name-as-directory (iys/vc-dir--root-dir)))
         (default-directory root)
         (rel (mapcar (lambda (f)
                        (replace-regexp-in-string
                         "\\\\" "/" (file-relative-name f root)))
                      files))
         (program (or (bound-and-true-p vc-git-program) "git"))
         (out (get-buffer-create " *iys-vc-dir-git*")))
    (with-current-buffer out (erase-buffer))
    (let ((coding-system-for-write
           (if (eq system-type 'windows-nt)
               locale-coding-system
             (or coding-system-for-write 'utf-8-unix))))
      (let ((status (apply #'process-file program nil out nil
                           (append args (list "--") rel))))
        (unless (zerop status)
          (user-error "git %s failed: %s"
                      (string-join args " ")
                      (with-current-buffer out
                        (string-trim (buffer-string)))))))
    (iys/gix-status-invalidate root)
    (iys/vc-dir--refresh)))

;;;###autoload
(defun iys/vc-dir-stage ()
  "Stage files marked in `vc-dir', or the entry at point."
  (interactive)
  (let ((files (iys/vc-dir--target-files)))
    (iys/vc-dir--run-git '("add") files)
    (message "Staged %d file(s)" (length files))))

;;;###autoload
(defun iys/vc-dir-unstage ()
  "Unstage files marked in `vc-dir', or the entry at point."
  (interactive)
  (let ((files (iys/vc-dir--target-files)))
    (iys/vc-dir--run-git '("reset" "-q") files)
    (message "Unstaged %d file(s)" (length files))))

(defun iys/vc-dir--clear-overlays ()
  (dolist (ov iys/vc-dir--overlays)
    (when (overlay-buffer ov)
      (delete-overlay ov)))
  (setq-local iys/vc-dir--overlays nil))

(defun iys/vc-dir--remember-overlay (ov)
  (push ov iys/vc-dir--overlays)
  ov)

(defun iys/vc-dir--status-entry (name sroot smap)
  (let ((rel (replace-regexp-in-string
              "\\\\" "/"
              (file-relative-name (expand-file-name name) sroot))))
    (gethash rel smap)))

(defun iys/vc-dir--header-string (entries root)
  (let ((n (length entries)))
    (if (zerop n)
        (propertize " Marked: 0" 'face 'shadow)
      (let* ((states (delete-dups
                      (delq nil (mapcar (lambda (e) (and (cdr e) (symbol-name (cdr e))))
                                        entries))))
             (names (mapcar (lambda (e)
                              (replace-regexp-in-string
                               "\\\\" "/" (file-relative-name (car e) root)))
                            entries))
             (shown (mapconcat #'identity (cl-subseq names 0 (min 4 n)) ", ")))
        (concat
         (propertize (format " Marked: %d" n)
                     'face 'font-lock-function-name-face)
         (when states
           (propertize (format " [%s]" (string-join states ", "))
                       'face 'font-lock-keyword-face))
         (propertize (format "  %s%s" shown (if (> n 4) ", …" ""))
                     'face 'default))))))

(defun iys/vc-dir--update ()
  (when (and (derived-mode-p 'vc-dir-mode)
             (bound-and-true-p vc-ewoc))
    (iys/vc-dir--clear-overlays)
    (let* ((root (iys/vc-dir--root-dir))
           (entries (ignore-errors (vc-dir-marked-only-files-and-states)))
           (selected (make-hash-table :test 'equal))
           (data (and (not (file-remote-p root))
                      (iys/gix-status--available-p)
                      (iys/gix-status--raw root)))
           (smap (and data (plist-get data :map)))
           (sroot (or (and data (plist-get data :root)) root))
           (node (ewoc-nth vc-ewoc 0)))
      (setq-local header-line-format
                  (iys/vc-dir--header-string entries root))
      (dolist (entry entries)
        (puthash (car entry) t selected))
      (save-excursion
        (while node
          (let* ((info (ewoc-data node))
                 (dir (vc-dir-fileinfo->directory info))
                 (name (vc-dir-fileinfo->name info))
                 (explicit (vc-dir-fileinfo->marked info))
                 (file (and (not dir) (expand-file-name name)))
                 (implicit (and (not explicit) file (gethash file selected)))
                 (marker (cond (explicit "✓")
                               (implicit "›")
                               (t " ")))
                 (marker-face (cond (explicit 'iys/vc-dir-mark-explicit)
                                    (implicit 'iys/vc-dir-mark-implicit)
                                    (t nil)))
                 (status (and (not dir) smap
                              (iys/vc-dir--status-entry name sroot smap)))
                 (code (if status (iys/gix-status--code status) "  "))
                 (code-face (and status
                                 (iys/gix-status--entry-face
                                  (car status) (cdr status))))
                 (loc (ewoc-location node))
                 (beg (save-excursion (goto-char loc) (line-beginning-position)))
                 (end (save-excursion (goto-char loc) (line-end-position)))
                 (mark-pos (text-property-any beg end 'face
                                              'vc-dir-mark-indicator)))
            (when mark-pos
              (let ((ov (make-overlay beg (1+ mark-pos))))
                (overlay-put ov 'before-string
                             (concat (propertize marker 'face marker-face)
                                     " "
                                     (propertize code 'face code-face)
                                     " "))
                (overlay-put ov 'invisible t)
                (overlay-put ov 'priority 2)
                (iys/vc-dir--remember-overlay ov)))
            (when (or explicit implicit)
              (let ((ov (make-overlay beg end)))
                (overlay-put ov 'face 'iys/vc-dir-marked-line)
                (overlay-put ov 'priority 1)
                (iys/vc-dir--remember-overlay ov)))
            (setq node (ewoc-next vc-ewoc node))))))))

(defun iys/vc-dir--after-update (orig entries buffer &rest args)
  (prog1 (apply orig entries buffer args)
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (derived-mode-p 'vc-dir-mode)
          (iys/vc-dir--update))))))

(defun iys/vc-dir--post-command ()
  (when (memq this-command iys/vc-dir--update-commands)
    (iys/vc-dir--update)))

(defun iys/vc-dir-setup ()
  (display-line-numbers-mode -1)
  (setq-local truncate-lines t)
  (hl-line-mode 1)
  (setq-local iys/vc-dir--root
              (and (fboundp 'iys/gix-status--root-for)
                   (iys/gix-status--root-for default-directory)))
  (setq-local iys/vc-dir--overlays nil)
  (add-hook 'post-command-hook #'iys/vc-dir--post-command nil t)
  (add-hook 'vc-dir-refresh-hook #'iys/vc-dir--update nil t)
  (iys/vc-dir--update))

(defun iys/vc-dir--status-updated (root)
  (let ((root (file-name-as-directory (expand-file-name root))))
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (and (derived-mode-p 'vc-dir-mode)
                   (equal (file-name-as-directory
                           (expand-file-name (iys/vc-dir--root-dir)))
                          root))
          (iys/vc-dir--update))))))

(add-hook 'iys/gix-status-update-hook #'iys/vc-dir--status-updated)

(with-eval-after-load 'vc-dir
  (setq vc-dir-auto-hide-up-to-date t
        vc-dir-allow-mass-mark-changes t)
  (advice-add 'vc-dir-update :around #'iys/vc-dir--after-update)
  (add-hook 'vc-dir-mode-hook #'iys/vc-dir-setup))

(provide 'init-vc-dir)
