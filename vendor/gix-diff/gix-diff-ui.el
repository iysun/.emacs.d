;;; gix-diff-ui.el --- Git gutter powered by the gix-diff module -*- lexical-binding: t; -*-

;;; Commentary:

;; The module calls run on worker threads; results are polled from an Emacs timer.
;; Recomputations are debounced with an idle timer.  Untracked / non-repo files
;; make the module signal an error; swallow it and just clear the overlays.

;;; Code:

(require 'diff-mode)
(require 'gix-diff)
(require 'seq)
(require 'subr-x)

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

(defvar gix-diff--spec-cache (make-hash-table :test 'equal))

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
         (middle (make-vector h (expt 2 (1- w))))
         (ones (1- (expt 2 w)))
         (top (copy-sequence middle))
         (bottom (copy-sequence middle))
         (single (copy-sequence middle)))
    (aset top 0 ones)
    (aset bottom (1- h) ones)
    (aset single 0 ones)
    (aset single (1- h) ones)
    (define-fringe-bitmap 'gix-diff-bmp-top top h w 'top)
    (define-fringe-bitmap 'gix-diff-bmp-middle middle h w 'center)
    (define-fringe-bitmap 'gix-diff-bmp-bottom bottom h w 'bottom)
    (define-fringe-bitmap 'gix-diff-bmp-single single h w 'top)
    (define-fringe-bitmap 'gix-diff-bmp-empty [0] 1 1 'center)
    (let* ((w2 (* (/ w 2) 2))
           (w2 (if (zerop w2) 2 w2))
           (delete-row (- (expt 2 (1- w2)) 2))
           (middle-pos (1- (/ w2 2)))
           (middle-bit (expt 2 middle-pos))
           (insert-bmp (make-vector w2 (* 3 middle-bit))))
      (define-fringe-bitmap 'gix-diff-bmp-delete (make-vector 2 delete-row) w2 w2)
      (aset insert-bmp 0 0)
      (aset insert-bmp middle-pos delete-row)
      (aset insert-bmp (1+ middle-pos) delete-row)
      (aset insert-bmp (1- w2) 0)
      (define-fringe-bitmap 'gix-diff-bmp-insert insert-bmp w2 w2))))

(defun gix-diff--ensure-bitmaps ()
  (when (window-system)
    (unless (fringe-bitmap-p 'gix-diff-bmp-empty)
      (gix-diff--define-bitmaps))))

(defun gix-diff--fringe-spec (type shape)
  (let ((key (list 'fringe type shape gix-diff-side)))
    (or (gethash key gix-diff--spec-cache)
        (puthash key
                 (propertize " " 'display
                             `((,(intern (format "%s-fringe" gix-diff-side))
                                ,(intern (format "gix-diff-bmp-%s" shape))
                                ,(intern (format "gix-diff-%s" type)))))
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

(defun gix-diff--put-line (line type shape)
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (forward-line (1- line))
      (let ((ovl (make-overlay (point) (point))))
        (overlay-put ovl 'gix-diff t)
        (overlay-put ovl 'gix-diff-type type)
        (if (display-graphic-p)
            (overlay-put ovl 'before-string (gix-diff--fringe-spec type shape))
          (gix-diff--ensure-margin-visible)
          (overlay-put ovl 'before-string (gix-diff--margin-spec type)))))))

(defun gix-diff--render (hunks)
  "Draw HUNKS as fringe or margin overlays."
  (when (display-graphic-p) (gix-diff--ensure-bitmaps))
  (dolist (h hunks)
    (let* ((old-lines (alist-get 'old_lines h))
           (new-lines (alist-get 'new_lines h))
           (new-start (alist-get 'new_start h))
           (type (cond ((zerop old-lines) 'insert)
                       ((zerop new-lines) 'delete)
                       (t 'change)))
           ;; A deletion at eob has no following line, so pin it to the last one.
           (first (max 1 new-start))
           (len (if (eq type 'delete) 1 new-lines)))
      (dotimes (i len)
        (let ((shape (cond ((= len 1) 'single)
                           ((= i 0) 'top)
                           ((= i (1- len)) 'bottom)
                           (t 'middle))))
          (gix-diff--put-line (+ first i) type shape))))))

(defvar-local gix-diff--hunks nil
  "Last computed hunk alists for this buffer.")
(defvar-local gix-diff--hunks-ready nil)
(defvar-local gix-diff--request-id nil)
(defvar-local gix-diff--after-refresh nil)

(defun gix-diff--hunk-first-line (hunk)
  (max 1 (or (alist-get 'new_start hunk) 1)))

(defun gix-diff--hunk-last-line (hunk)
  (let* ((start (gix-diff--hunk-first-line hunk))
         (new-lines (or (alist-get 'new_lines hunk) 0)))
    (+ start (max 0 (1- (if (zerop new-lines) 1 new-lines))))))

(defun gix-diff--goto-line (line)
  (goto-char (point-min))
  (forward-line (1- line)))

(defun gix-diff--with-hunks (fn)
  (if gix-diff--hunks-ready
      (funcall fn)
    (let ((buf (current-buffer)))
      (gix-diff--refresh
       (lambda ()
         (when (buffer-live-p buf)
           (with-current-buffer buf
             (when gix-diff--hunks-ready
               (funcall fn)))))))))

;;;###autoload
(defun gix-diff-next-hunk ()
  "Go to the next changed hunk in the current buffer."
  (interactive)
  (unless gix-diff-mode
    (user-error "gix-diff-mode is not enabled"))
  (gix-diff--with-hunks
   (lambda ()
     (let* ((cur (line-number-at-pos))
            (next (seq-find (lambda (h) (> (gix-diff--hunk-first-line h) cur))
                            gix-diff--hunks)))
       (if next
           (gix-diff--goto-line (gix-diff--hunk-first-line next))
         (message "No next hunk"))))))

;;;###autoload
(defun gix-diff-previous-hunk ()
  "Go to the previous changed hunk in the current buffer."
  (interactive)
  (unless gix-diff-mode
    (user-error "gix-diff-mode is not enabled"))
  (gix-diff--with-hunks
   (lambda ()
     (let* ((cur (line-number-at-pos))
            (prev (car (last (seq-filter
                              (lambda (h) (< (gix-diff--hunk-first-line h) cur))
                              gix-diff--hunks)))))
       (if prev
           (gix-diff--goto-line (gix-diff--hunk-first-line prev))
         (message "No previous hunk"))))))

(defun gix-diff--current-hunk ()
  (let ((cur (line-number-at-pos)))
    (or (seq-find (lambda (h)
                    (and (<= (gix-diff--hunk-first-line h) cur)
                         (<= cur (gix-diff--hunk-last-line h))))
                  gix-diff--hunks)
        (seq-find (lambda (h) (>= (gix-diff--hunk-first-line h) cur))
                  gix-diff--hunks)
        (car (last gix-diff--hunks)))))

(defun gix-diff--hunk-header-covers-p (header line)
  (when (string-match
         "\\`@@ -[0-9,]+ \\+\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)? @@" header)
    (let* ((start (string-to-number (match-string 1 header)))
           (count (if (match-string 2 header)
                      (string-to-number (match-string 2 header))
                    1)))
      (and (<= start line)
           (<= line (+ start (max 0 (1- count))))))))

(defun gix-diff--extract-hunk (patch line)
  "Extract headers and the hunk of PATCH closest to LINE."
  (let* ((lines (split-string patch "\n"))
         (headers nil)
         (hunks nil)
         (cur nil))
    (dolist (l lines)
      (cond
       ((string-prefix-p "@@ " l)
        (when cur (push (nreverse cur) hunks))
        (setq cur (list l)))
       (cur (push l cur))
       (t (push l headers))))
    (when cur (push (nreverse cur) hunks))
    (let* ((hunks (nreverse hunks))
           (headers (nreverse headers))
           (chosen (car hunks)))
      (seq-doseq (h hunks)
        (when (gix-diff--hunk-header-covers-p (car h) line)
          (setq chosen h)))
      (when chosen
        (concat (string-join headers "\n") "\n"
                (string-join chosen "\n") "\n")))))

;;;###autoload
(defun gix-diff-preview-hunk ()
  "Preview the unified diff for the hunk at point."
  (interactive)
  (unless gix-diff-mode
    (user-error "gix-diff-mode is not enabled"))
  (gix-diff--with-hunks
   (lambda ()
     (let ((hunk (gix-diff--current-hunk)))
       (if (not hunk)
           (message "No hunk at point")
         (let* ((file buffer-file-name)
                (text (buffer-substring-no-properties (point-min) (point-max)))
                (rev gix-diff-revision)
                (first-line (gix-diff--hunk-first-line hunk)))
           (iys/gix-diff--call-async
            #'gix-diff-patch-async
            (list file text rev)
            (lambda (patch)
              (let* ((diff (or (gix-diff--extract-hunk patch first-line)
                               patch))
                     (buf (get-buffer-create "*gix-diff-hunk*")))
                (with-current-buffer buf
                  (let ((inhibit-read-only t))
                    (erase-buffer)
                    (insert diff)
                    (goto-char (point-min))
                    (diff-mode)
                    (setq buffer-read-only t))
                  (display-line-numbers-mode -1))
                (display-buffer buf '(display-buffer-below-selected))))
            (lambda (msg)
              (message "gix-diff-patch failed: %s" msg)))))))))

(defun gix-diff--refresh (&optional callback)
  "Recompute the diff for the current buffer and redraw overlays."
  (interactive)
  (gix-diff--remove-overlays)
  (setq gix-diff--hunks nil
        gix-diff--hunks-ready nil
        gix-diff--last-error nil)
  (when callback
    (push callback gix-diff--after-refresh))
  (iys/gix-diff--cancel gix-diff--request-id)
  (setq gix-diff--request-id nil)
  (when buffer-file-name
    (let* ((buf (current-buffer))
           (file buffer-file-name)
           (text (buffer-substring-no-properties (point-min) (point-max)))
           (rev gix-diff-revision))
      (setq gix-diff--request-id
            (iys/gix-diff--call-async
             #'gix-diff-hunks-async
             (list file text rev)
             (lambda (json)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gix-diff--request-id nil)
                   (condition-case err
                       (let ((hunks (json-parse-string
                                     json
                                     :array-type 'list
                                     :object-type 'alist)))
                         (gix-diff--remove-overlays)
                         (setq gix-diff--hunks hunks
                               gix-diff--hunks-ready t)
                         (when hunks (gix-diff--render hunks)))
                     (error
                      (setq gix-diff--last-error (error-message-string err))))
                   (let ((callbacks (nreverse gix-diff--after-refresh)))
                     (setq gix-diff--after-refresh nil)
                     (dolist (cb callbacks) (funcall cb))))))
             (lambda (msg)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gix-diff--request-id nil
                         gix-diff--last-error msg)
                   (let ((callbacks (nreverse gix-diff--after-refresh)))
                     (setq gix-diff--after-refresh nil)
                     (dolist (cb callbacks) (funcall cb)))))))))))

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
  (setq gix-diff--request-id nil))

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
        (setq gix-diff--timer
              (run-with-idle-timer 0 nil #'gix-diff--refresh-buffer (current-buffer))))
    (remove-hook 'after-change-functions #'gix-diff--schedule t)
    (remove-hook 'after-save-hook #'gix-diff--refresh-buffer t)
    (remove-hook 'after-revert-hook #'gix-diff--schedule t)
    (remove-hook 'kill-buffer-hook #'gix-diff--cancel-timer t)
    (gix-diff--cancel-timer)
    (gix-diff--remove-overlays)
    (gix-diff--restore-margin)))

(provide 'gix-diff-ui)
;;; gix-diff-ui.el ends here
