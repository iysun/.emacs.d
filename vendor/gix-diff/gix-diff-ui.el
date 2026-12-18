;;; gix-diff-ui.el --- Git gutter powered by the gix-diff module -*- lexical-binding: t; -*-

;;; Commentary:

;; The module calls run on worker threads; results are polled from an Emacs timer.
;; Recomputations are debounced with an idle timer.  Untracked / non-repo files
;; make the module signal an error; swallow it and just clear the overlays.

;;; Code:

(require 'diff-mode)
(require 'gix-diff)

(defvar text-scale-mode-step)
(defvar gix-diff-mode)

(defgroup gix-diff nil
  "Git diff indicators on the side of a window."
  :group 'vc
  :prefix "gix-diff-")

(defcustom gix-diff-revision nil
  "Git revision to compare against.
nil means the index; a string like \"HEAD\" compares against that revision."
  :type '(choice (const :tag "Index" nil) (string :tag "Revision")))

(defcustom gix-diff-delay 0.25
  "Idle seconds to wait after an edit before recomputing the diff."
  :type 'number)

(defcustom gix-diff-side 'left
  "Which side to put indicators on."
  :type '(choice (const left) (const right)))

(defcustom gix-diff-marker-width 3
  "Width in pixels of diff markers in the fringe."
  :type 'natnum)

(defcustom gix-diff-margin-symbols
  '((insert . "+") (delete . "-") (change . "!"))
  "Characters used in the margin on text terminals."
  :type '(alist :key-type symbol :value-type string))

(defvar gix-diff--last-error nil
  "Last module error for the current buffer.")
(make-variable-buffer-local 'gix-diff--last-error)

(defface gix-diff-insert
  '((default :inherit diff-added)
    (((class color)) :foreground "green4"))
  "Face for inserted lines.")

(defface gix-diff-delete
  '((default :inherit diff-removed)
    (((class color)) :foreground "red3"))
  "Face for deleted lines.")

(defface gix-diff-change
  '((default :foreground "blue3")
    (((class color) (min-colors 88) (background dark))
     :foreground "#c6c6ff"))
  "Face for changed lines.")

(defface gix-diff-margin-insert
  '((default :inherit gix-diff-insert))
  "Face for the insert indicator in the margin.")

(defface gix-diff-margin-delete
  '((default :inherit gix-diff-delete))
  "Face for the delete indicator in the margin.")

(defface gix-diff-margin-change
  '((default :inherit gix-diff-change))
  "Face for the change indicator in the margin.")

(defface gix-diff-fringe-insert
  '((default :foreground "green4"))
  "Foreground-only face for insert fringe markers.")

(defface gix-diff-fringe-delete
  '((default :foreground "red3"))
  "Foreground-only face for delete fringe markers.")

(defface gix-diff-fringe-change
  '((default :foreground "blue3")
    (((class color) (min-colors 88) (background dark))
     :foreground "#c6c6ff"))
  "Foreground-only face for change fringe markers.")

(defconst gix-diff--fringe-faces
  '((insert . gix-diff-fringe-insert)
    (delete . gix-diff-fringe-delete)
    (change . gix-diff-fringe-change)))

(defvar gix-diff--spec-cache (make-hash-table :test 'equal))
(defvar gix-diff--bitmap-width nil)

(defun gix-diff--define-bitmaps ()
  "Define fringe bitmaps from the current frame metrics."
  (let* ((scale (if (and (boundp 'text-scale-mode-amount)
                         (numberp text-scale-mode-amount))
                    (expt text-scale-mode-step text-scale-mode-amount)
                  1))
         (spacing (or (and (display-graphic-p) (default-value 'line-spacing)) 0))
         (total-spacing (pcase spacing
                          ((pred numberp) spacing)
                          (`(,above . ,below) (+ above below))))
         (h (+ (ceiling (* (frame-char-height) scale))
               (if (floatp total-spacing)
                   (truncate (* (frame-char-height) total-spacing))
                 total-spacing)))
         (w (min (or (frame-parameter nil (intern (format "%s-fringe" gix-diff-side)))
                     8)
                 16))
         (w (if (zerop w) 8 w))
         (bw (max 1 (min gix-diff-marker-width w)))
         (offset (/ (- w bw) 2))
         (row (logand (1- (ash 1 w)) (ash (1- (ash 1 bw)) offset)))
         (bar (make-vector h row)))
    (setq gix-diff--bitmap-width gix-diff-marker-width)
    (define-fringe-bitmap 'gix-diff-bmp-bar bar h w 'center)
    (define-fringe-bitmap 'gix-diff-bmp-empty [0] 1 1 'center)))

(defun gix-diff--ensure-bitmaps ()
  (when (window-system)
    (unless (and (fringe-bitmap-p 'gix-diff-bmp-empty)
                 (equal gix-diff--bitmap-width gix-diff-marker-width))
      (gix-diff--define-bitmaps))))

(defun gix-diff--fringe-spec (type)
  (let ((key (list 'fringe type gix-diff-side)))
    (or (gethash key gix-diff--spec-cache)
        (puthash key
                 (propertize " " 'display
                             `((,(intern (format "%s-fringe" gix-diff-side))
                                gix-diff-bmp-bar
                                ,(or (cdr (assq type gix-diff--fringe-faces))
                                     'gix-diff-fringe-change))))
                 gix-diff--spec-cache))))

(defun gix-diff--margin-spec (type)
  (let ((key (list 'margin type gix-diff-side)))
    (or (gethash key gix-diff--spec-cache)
        (puthash key
                 (propertize " " 'display
                             `((margin ,(intern (format "%s-margin" gix-diff-side)))
                               ,(propertize (or (cdr (assq type gix-diff-margin-symbols)) "?")
                                            'face (intern (format "gix-diff-margin-%s" type)))))
                 gix-diff--spec-cache))))

(defvar-local gix-diff--margin-shadow nil
  "Cons of the margin width variable we changed and its previous value.")

(defun gix-diff--ensure-margin-visible ()
  (let ((width-var (intern (format "%s-margin-width" gix-diff-side))))
    (when (zerop (symbol-value width-var))
      (unless gix-diff--margin-shadow
        (setq gix-diff--margin-shadow (cons width-var 0)))
      (set width-var 1)
      (dolist (win (get-buffer-window-list))
        (set-window-buffer win (current-buffer))))))

(defun gix-diff--restore-margin ()
  (when gix-diff--margin-shadow
    (let ((width-var (car gix-diff--margin-shadow)))
      (set width-var (cdr gix-diff--margin-shadow)))
    (setq gix-diff--margin-shadow nil)
    (dolist (win (get-buffer-window-list))
      (set-window-buffer win (current-buffer)))))

(defun gix-diff--remove-overlays ()
  (save-restriction
    (widen)
    (dolist (o (overlays-in (point-min) (point-max)))
      (when (overlay-get o 'gix-diff)
        (delete-overlay o)))))

(defun gix-diff--put-line (line type)
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (forward-line (1- line))
      (let ((ovl (make-overlay (point) (point))))
        (overlay-put ovl 'gix-diff t)
        (overlay-put ovl 'gix-diff-type type)
        (if (display-graphic-p)
            (overlay-put ovl 'before-string (gix-diff--fringe-spec type))
          (gix-diff--ensure-margin-visible)
          (overlay-put ovl 'before-string (gix-diff--margin-spec type)))))))

(defvar-local gix-diff--request-id nil)
(defvar-local gix-diff--diff-id nil)
(defvar-local gix-diff--visible-key nil)

(defun gix-diff--release-id (id)
  (when id
    (ignore-errors (gix-diff-release-diff id))))

(defun gix-diff--release-diff ()
  (when gix-diff--diff-id
    (gix-diff--release-id gix-diff--diff-id))
  (setq gix-diff--diff-id nil
        gix-diff--visible-key nil))

(defun gix-diff--window-range (win)
  (cons (line-number-at-pos (window-start win))
        (line-number-at-pos (window-end win t))))

(defun gix-diff--visible-ranges ()
  (let ((ranges nil))
    (dolist (win (get-buffer-window-list (current-buffer) nil t))
      (when (window-live-p win)
        (push (gix-diff--window-range win) ranges)))
    (sort ranges (lambda (a b) (< (car a) (car b))))))

(defun gix-diff--update-visible ()
  "Render hunk markers only for lines visible in windows showing this buffer."
  (when gix-diff--diff-id
    (let ((ranges (gix-diff--visible-ranges)))
      (when (and ranges (not (equal ranges gix-diff--visible-key)))
        (setq gix-diff--visible-key ranges)
        (gix-diff--remove-overlays)
        (when (display-graphic-p)
          (gix-diff--ensure-bitmaps))
        (let ((types (make-hash-table :test 'eql))
              (max-line (line-number-at-pos (point-max))))
          (dolist (range ranges)
            (let* ((start (car range))
                   (end (min (cdr range) max-line))
                   (codes (if (<= start end)
                              (gix-diff-hunks-range gix-diff--diff-id start end)
                            "")))
              (dotimes (i (length codes))
                (let ((code (aref codes i)))
                  (unless (eq code ?\s)
                    (puthash (+ start i)
                             (pcase code
                               (?i 'insert)
                               (?d 'delete)
                               (?c 'change))
                             types))))))
          (maphash (lambda (line type)
                     (when (and (>= line 1) (<= line max-line))
                       (gix-diff--put-line line type)))
                   types))))))

(defun gix-diff--window-scroll (win _new-start)
  (with-current-buffer (window-buffer win)
    (when (and (bound-and-true-p gix-diff-mode)
               gix-diff--diff-id)
      (gix-diff--update-visible))))

(defun gix-diff--window-size-change (frame)
  (dolist (win (window-list frame 'nomini))
    (with-current-buffer (window-buffer win)
      (when (and (bound-and-true-p gix-diff-mode)
                 gix-diff--diff-id)
        (gix-diff--update-visible)))))

(defun gix-diff--post-command ()
  (when (and gix-diff-mode gix-diff--diff-id)
    (gix-diff--update-visible)))

(add-hook 'window-scroll-functions #'gix-diff--window-scroll)
(add-hook 'window-size-change-functions #'gix-diff--window-size-change)

(defun gix-diff--refresh ()
  "Recompute the diff for the current buffer and redraw overlays."
  (interactive)
  (gix-diff--remove-overlays)
  (gix-diff--release-diff)
  (setq gix-diff--last-error nil)
  (iys/gix-diff--cancel gix-diff--request-id)
  (setq gix-diff--request-id nil)
  (when buffer-file-name
    (let* ((buf (current-buffer))
           (file buffer-file-name)
           (text (buffer-substring-no-properties (point-min) (point-max)))
           (rev gix-diff-revision)
           (tick (buffer-chars-modified-tick)))
      (setq gix-diff--request-id
            (iys/gix-diff--call-async
             #'gix-diff-hunks-async
             (list file text rev)
             (lambda (result)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gix-diff--request-id nil)
                   (let ((id (string-to-number result)))
                     (if (and (> id 0)
                              (= tick (buffer-chars-modified-tick)))
                         (progn
                           (gix-diff--release-diff)
                           (setq gix-diff--diff-id id)
                           (gix-diff--update-visible))
                       (gix-diff--release-id id))))))
             (lambda (msg)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gix-diff--request-id nil
                         gix-diff--last-error msg)))))))))

(defvar-local gix-diff--timer nil)
(put 'gix-diff--timer 'permanent-local t)

(defun gix-diff--schedule (&rest _)
  (when gix-diff-mode
    (when (and gix-diff--timer (timerp gix-diff--timer))
      (cancel-timer gix-diff--timer))
    (setq gix-diff--timer
          (run-with-idle-timer gix-diff-delay nil
                               #'gix-diff--refresh-buffer (current-buffer)))))

(defun gix-diff--refresh-buffer (&optional buf)
  (let ((buf (or buf (current-buffer))))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (setq gix-diff--timer nil)
        (when gix-diff-mode
          (gix-diff--refresh))))))

(defun gix-diff--cancel-timer ()
  (when (and gix-diff--timer (timerp gix-diff--timer))
    (cancel-timer gix-diff--timer))
  (setq gix-diff--timer nil)
  (iys/gix-diff--cancel gix-diff--request-id)
  (setq gix-diff--request-id nil)
  (gix-diff--release-diff))

;;;###autoload
(define-minor-mode gix-diff-mode
  "Show git diff indicators in the fringe (GUI) or margin (TTY)."
  :lighter nil
  (if gix-diff-mode
      (progn
        (add-hook 'after-change-functions #'gix-diff--schedule nil t)
        (add-hook 'after-save-hook #'gix-diff--refresh-buffer nil t)
        (add-hook 'after-revert-hook #'gix-diff--schedule nil t)
        (add-hook 'kill-buffer-hook #'gix-diff--cancel-timer nil t)
        (add-hook 'post-command-hook #'gix-diff--post-command nil t)
        (setq gix-diff--timer
              (run-with-idle-timer 0 nil #'gix-diff--refresh-buffer (current-buffer))))
    (remove-hook 'after-change-functions #'gix-diff--schedule t)
    (remove-hook 'after-save-hook #'gix-diff--refresh-buffer t)
    (remove-hook 'after-revert-hook #'gix-diff--schedule t)
    (remove-hook 'kill-buffer-hook #'gix-diff--cancel-timer t)
    (remove-hook 'post-command-hook #'gix-diff--post-command t)
    (gix-diff--cancel-timer)
    (gix-diff--remove-overlays)
    (gix-diff--restore-margin)))

(provide 'gix-diff-ui)
;;; gix-diff-ui.el ends here
