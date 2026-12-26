;; init-dired.el 	-*- lexical-binding: t -*-
(setq dired-dwim-target t
      dired-auto-revert-buffer #'dired-buffer-stale-p
      dired-recursive-deletes 'always
      dired-recursive-copies 'always
      dired-listing-switches "-alh --group-directories-first")

(defun iys/dired--git-root ()
  "返回当前 dired 条目（或目录）所在 git 仓库的根目录，找不到则 nil。"
  (let* ((entry (ignore-errors (dired-get-filename t t)))
         (path (expand-file-name (or entry default-directory) default-directory))
         (dir (if (file-directory-p path) path (file-name-directory path))))
    (when dir
      (when-let* ((root (locate-dominating-file dir ".git")))
        (file-name-as-directory (expand-file-name root))))))

(defun iys/dired-vc-dir ()
  "打开当前 dired 条目所在 git 仓库的 `vc-dir'。"
  (interactive)
  (let ((root (iys/dired--git-root)))
    (unless root
      (user-error "当前条目不在 git 仓库中"))
    (vc-dir root)))

(defun iys/dired-vc-root-diff ()
  "查看当前 dired 条目所在 git 仓库的整个工作树差异。"
  (interactive)
  (let ((root (iys/dired--git-root)))
    (unless root
      (user-error "当前条目不在 git 仓库中"))
    (let ((default-directory root))
      (vc-root-diff nil t))))

(defun iys/dired-vc-root-log ()
  "查看当前 dired 条目所在 git 仓库的提交历史。"
  (interactive)
  (let ((root (iys/dired--git-root)))
    (unless root
      (user-error "当前条目不在 git 仓库中"))
    (let ((default-directory root)
          (current-prefix-arg nil))
      (call-interactively #'vc-print-root-log))))

(with-eval-after-load 'dired
  ;; ⚠ 虚拟 buffer 无真实目录可 revert，须跳过自动 revert
  (define-advice dired-buffer-stale-p (:before-while (&rest args) iys/dired--no-revert-in-virtual-a)
    (not (eq revert-buffer-function #'dired-virtual-revert)))

  (defun iys/dired--vc-ignore-list ()
    (when-let* ((backend (and (vc-root-dir) (vc-responsible-backend default-directory)))
                (ignores (vc-call-backend backend 'ignore-completion-table default-directory)))
      ignores))
  (defun iys/dired--vc-font-lock-keywords ()
    (when-let* ((ignores (iys/dired--vc-ignore-list)))
      (mapcar (lambda (item)
                `(,dired-move-to-filename-regexp
                  (,(regexp-quote item) (dired-move-to-filename) nil (0 'dired-ignored t))))
              ignores)))
  (defun iys/dired--vc-ignores-setup ()
    (when-let* ((keywords (iys/dired--vc-font-lock-keywords)))
      (font-lock-add-keywords nil keywords 'add-to-end)))
  (add-hook 'dired-mode-hook #'iys/dired--vc-ignores-setup)

  (require 'dired-x)
  (setq dired-omit-files
        (concat "\\`[.]\\|[#~]\\'"
                (cond
                 ((eq system-type 'windows-nt)
                  "\\|^desktop\\.ini$\\|^Thumbs\\.db$\\|^System Volume Information$\\|^\\$RECYCLE\\.BIN$")
                 ((eq system-type 'darwin)
                  "\\|^\\.DS_Store$\\|^\\.localized$\\|^\\._")
                 (t ""))))
  (let ((cmd (cond ((eq system-type 'windows-nt) "start")
                    ((eq system-type 'darwin) "open")
                    ((eq system-type 'gnu/linux) "xdg-open")
                    (t ""))))
    (setq dired-guess-shell-alist-user
          `(("\\.pdf\\'" ,cmd)
            ("\\.docx\\'" ,cmd)
            ("\\.\\(?:jpg\\|jpeg\\|png\\|gif\\|xpm\\|webp\\)\\'" ,cmd)
            ("\\.csv\\'" ,cmd)
            ("\\.\\(?:mp4\\|mkv\\|avi\\|flv\\|mov\\)\\'" ,cmd)
            ("\\.\\(?:mp3\\|flac\\)\\'" ,cmd)
            ("\\.html?\\'" ,cmd)))))

(setq dired-compress-file-alist
      '(("\\.7z\\'" . "7z a -r %o %i")
        ("\\.zip\\'" . "7z a -r %o %i"))
      dired-compress-files-alist
      '(("\\.7z\\'" . "7z a -r %o %i")
        ("\\.zip\\'" . "7z a -r %o %i")))

(with-eval-after-load 'image-dired
  (setq image-dired-thumb-size 150)
  (add-to-list 'display-buffer-alist
               '("^\\*image-dired"
                 (display-buffer-in-side-window)
                 (side . bottom)
                 (slot . 20)
                 (window-width . 0.8))))

(provide 'init-dired)
