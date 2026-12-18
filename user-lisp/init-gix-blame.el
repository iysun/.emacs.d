;;; init-gix-blame.el --- Side-by-side git blame view -*- lexical-binding: t; -*-

(require 'init-gix-diff)
(require 'init-gix-vc)
(require 'seq)

(defgroup iys/gix-blame nil
  "Side-by-side git blame view."
  :group 'vc
  :prefix "iys/gix-blame-")

(defcustom iys/gix-blame-width 54
  "Width of the blame window in columns."
  :type 'natnum)

(defcustom iys/gix-blame-delay 0.5
  "Idle seconds before recomputing blame after an edit."
  :type 'number)

(defcustom iys/gix-blame-author-width 8
  "Maximum author column width in the blame buffer."
  :type 'natnum)

(defface iys/gix-blame-hash
  '((t :inherit font-lock-constant-face))
  "Face for the commit id in the blame buffer.")

(defface iys/gix-blame-author
  '((t :inherit font-lock-function-name-face))
  "Face for the author in the blame buffer.")

(defface iys/gix-blame-date
  '((t :inherit font-lock-comment-face))
  "Face for the blame date in the blame buffer.")

(defface iys/gix-blame-summary
  '((t :inherit shadow))
  "Face for the commit summary in the blame buffer.")

(defface iys/gix-blame-uncommitted
  '((t :inherit warning))
  "Face for uncommitted blame lines.")

(defvar-local iys/gix-blame--state nil)
(defvar-local iys/gix-blame--source-buffer nil)
(defvar-local iys/gix-blame--timer nil)
(defvar-local iys/gix-blame--request-id nil)
(defvar-local iys/gix-blame--saved-truncate-lines 'unset)
(defvar iys/gix-blame--syncing nil)

(defun iys/gix-blame--available-p ()
  (and (iys/gix-diff--available-p)
       (condition-case nil (require 'gix-diff nil t) (error nil))
       (fboundp 'gix-diff-blame-async)
       (fboundp 'gix-diff-poll)))

(defun iys/gix-blame--format-time (seconds)
  (if (or (not (numberp seconds)) (<= seconds 0))
      ""
    (let ((age (max 0 (- (float-time) seconds))))
      (cond
       ((< age 60) "now")
       ((< age 3600) (format "%dm" (floor age 60)))
       ((< age 86400) (format "%dh" (floor age 3600)))
       ((< age (* 30 86400)) (format "%dd" (floor age 86400)))
       ((< age (* 365 86400)) (format "%dmo" (floor age (* 30 86400))))
       (t (format "%dy" (floor age (* 365 86400))))))))

(defun iys/gix-blame--field (text width face)
  (let* ((s (or text ""))
         (s (truncate-string-to-width s width nil nil "…"))
         (padded (concat s (make-string (max 0 (- width (string-width s))) ?\s))))
    (propertize (concat padded " ") 'face face)))

(defun iys/gix-blame--help (entry)
  (let* ((author (or (alist-get 'author entry) "Unknown"))
         (email (or (alist-get 'email entry) ""))
         (time (or (alist-get 'time entry) 0))
         (uncommitted (alist-get 'uncommitted entry))
         (message (or (alist-get 'message entry)
                      (alist-get 'summary entry)
                      "")))
    (format "%s%s\n%s\n\n%s"
            author
            (if (string-empty-p email) "" (format " <%s>" email))
            (if uncommitted "uncommitted" (iys/gix-blame--format-time time))
            message)))

(defun iys/gix-blame--annotation (entry)
  (let* ((uncommitted (alist-get 'uncommitted entry))
         (short (or (alist-get 'short entry) "???????"))
         (author (or (alist-get 'author entry) "Unknown"))
         (time (or (alist-get 'time entry) 0))
         (summary (or (alist-get 'summary entry) ""))
         (content-width (max 20 (- iys/gix-blame-width 1)))
         (text (concat
                (iys/gix-blame--field short 7 'iys/gix-blame-hash)
                (iys/gix-blame--field author iys/gix-blame-author-width
                                      'iys/gix-blame-author)
                (iys/gix-blame--field (iys/gix-blame--format-time time) 3
                                      'iys/gix-blame-date)
                (propertize summary
                            'face (if uncommitted
                                      'iys/gix-blame-uncommitted
                                    'iys/gix-blame-summary)))))
    (propertize
     (truncate-string-to-width text content-width 0 ?\s "…")
     'help-echo (iys/gix-blame--help entry))))

(defun iys/gix-blame--line-position (buffer line)
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (forward-line (1- (max 1 line)))
      (point))))

(defun iys/gix-blame--entry-at-line (state line)
  (let ((buf (plist-get state :blame-buffer)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (save-excursion
          (goto-char (point-min))
          (forward-line (1- line))
          (get-text-property (point) 'iys/gix-blame-entry))))))

(defun iys/gix-blame--render (state entries)
  (let* ((src (plist-get state :source-buffer))
         (buf (plist-get state :blame-buffer))
         (max-line (with-current-buffer src
                     (count-lines (point-min) (point-max))))
         (sorted (sort (copy-sequence entries)
                       (lambda (a b)
                         (< (or (alist-get 'start a) 1)
                            (or (alist-get 'start b) 1))))))
    (with-current-buffer buf
      (let ((inhibit-read-only t)
            (remaining sorted))
        (erase-buffer)
        (dotimes (i max-line)
          (let* ((line (1+ i))
                 (entry (car remaining)))
            (while (and entry
                        (let* ((start (or (alist-get 'start entry) 1))
                               (len (max 1 (or (alist-get 'lines entry) 1))))
                          (< (+ start len -1) line)))
              (setq remaining (cdr remaining)
                    entry (car remaining)))
            (if (and entry
                     (let* ((start (or (alist-get 'start entry) 1))
                            (len (max 1 (or (alist-get 'lines entry) 1))))
                       (<= start line (+ start len -1))))
                (insert (propertize (iys/gix-blame--annotation entry)
                                    'iys/gix-blame-entry entry)
                        "\n")
              (insert "\n"))))))))

(defun iys/gix-blame--state-for-window (win)
  (when (window-live-p win)
    (with-current-buffer (window-buffer win)
      (cond
       ((and (bound-and-true-p iys/gix-blame--source-buffer)
             (buffer-live-p iys/gix-blame--source-buffer))
        (buffer-local-value 'iys/gix-blame--state iys/gix-blame--source-buffer))
       ((and (bound-and-true-p iys/gix-blame-mode) iys/gix-blame--state)
        iys/gix-blame--state)))))

(defun iys/gix-blame--set-window-line (win line)
  (when (window-live-p win)
    (let* ((buf (window-buffer win))
           (pos (iys/gix-blame--line-position buf line)))
      (unless (= (window-point win) pos)
        (set-window-point win pos))
      (unless (and (<= (window-start win) pos)
                   (< pos (window-end win t)))
        (set-window-start win pos)))))

(defun iys/gix-blame--window-scrolled (win new-start)
  (when (and (not iys/gix-blame--syncing)
             (window-live-p win)
             (not (minibufferp (window-buffer win))))
    (when-let* ((state (iys/gix-blame--state-for-window win))
                (other (if (eq win (plist-get state :source-window))
                           (plist-get state :blame-window)
                         (plist-get state :source-window))))
      (when (window-live-p other)
        (let* ((line (with-current-buffer (window-buffer win)
                       (save-excursion
                         (goto-char new-start)
                         (line-number-at-pos))))
               (other-buf (window-buffer other))
               (other-line (with-current-buffer other-buf
                             (save-excursion
                               (goto-char (window-start other))
                               (line-number-at-pos)))))
          (unless (= line other-line)
            (let ((iys/gix-blame--syncing t))
              (let ((pos (iys/gix-blame--line-position other-buf line)))
                (set-window-start other pos)
                (set-window-point other pos)))))))))

(defun iys/gix-blame--post-command ()
  (when (and (not iys/gix-blame--syncing)
             (not (minibufferp)))
    (let* ((win (selected-window))
           (state (iys/gix-blame--state-for-window win)))
      (when state
        (unless (and (window-live-p (plist-get state :blame-window))
                     (window-live-p (plist-get state :source-window)))
          (with-current-buffer (plist-get state :source-buffer)
            (when iys/gix-blame-mode
              (iys/gix-blame-mode -1))))
        (when (and (window-live-p (plist-get state :blame-window))
                   (window-live-p (plist-get state :source-window)))
          (let* ((line (with-current-buffer (window-buffer win)
                         (save-excursion
                           (goto-char (window-point win))
                           (line-number-at-pos))))
                 (other (if (eq win (plist-get state :source-window))
                            (plist-get state :blame-window)
                          (plist-get state :source-window))))
            (let ((iys/gix-blame--syncing t))
              (iys/gix-blame--set-window-line other line))))))))

(defun iys/gix-blame--context ()
  (cond
   ((and (bound-and-true-p iys/gix-blame--source-buffer)
         (buffer-live-p iys/gix-blame--source-buffer))
    (let* ((src iys/gix-blame--source-buffer)
           (state (buffer-local-value 'iys/gix-blame--state src))
           (line (line-number-at-pos)))
      (unless state
        (user-error "Blame view is not active"))
      (list :state state
            :file (buffer-local-value 'buffer-file-name src)
            :line line
            :entry (iys/gix-blame--entry-at-line state line))))
   ((and (bound-and-true-p iys/gix-blame-mode) iys/gix-blame--state)
    (let ((state iys/gix-blame--state)
          (line (line-number-at-pos)))
      (list :state state
            :file buffer-file-name
            :line line
            :entry (iys/gix-blame--entry-at-line state line))))
   (t
    (user-error "Not in a gix-blame buffer"))))

(defun iys/gix-blame--current-commit ()
  (let* ((ctx (iys/gix-blame--context))
         (entry (plist-get ctx :entry)))
    (unless entry
      (user-error "No blame entry on this line"))
    (if (alist-get 'uncommitted entry)
        nil
      (or (alist-get 'commit entry) (alist-get 'id entry)))))

(defun iys/gix-blame--refresh ()
  "Recompute blame for the current source buffer."
  (interactive)
  (let ((state iys/gix-blame--state)
        (src (current-buffer)))
    (when (and state
               (buffer-live-p (plist-get state :blame-buffer))
               (window-live-p (plist-get state :blame-window))
               buffer-file-name)
      (iys/gix-blame--cancel-request)
      (let* ((file buffer-file-name)
             (text (buffer-substring-no-properties (point-min) (point-max)))
             (tick (buffer-chars-modified-tick))
             (src-win (plist-get state :source-window))
             (blame-win (plist-get state :blame-window))
             (src-start-line (and (window-live-p src-win)
                                  (with-current-buffer src
                                    (line-number-at-pos (window-start src-win)))))
             (src-point-line (and (window-live-p src-win)
                                  (with-current-buffer src
                                    (line-number-at-pos (window-point src-win))))))
        (setq iys/gix-blame--request-id
              (iys/gix-diff--call-async
               #'gix-diff-blame-async
               (list file text nil)
               (lambda (json)
                 (when (buffer-live-p src)
                   (with-current-buffer src
                     (setq iys/gix-blame--request-id nil)
                     (when (and (eq iys/gix-blame--state state)
                                (= tick (buffer-chars-modified-tick)))
                       (condition-case err
                           (let ((entries
                                  (json-parse-string
                                   json
                                   :array-type 'list
                                   :object-type 'alist
                                   :null-object nil
                                   :false-object nil)))
                             (when entries
                               (iys/gix-blame--render state entries)
                               (when (window-live-p blame-win)
                                 (let ((buf (plist-get state :blame-buffer)))
                                   (when src-start-line
                                     (set-window-start
                                      blame-win
                                      (iys/gix-blame--line-position buf src-start-line)))
                                   (when src-point-line
                                     (set-window-point
                                      blame-win
                                      (iys/gix-blame--line-position buf src-point-line)))))))
                         (error
                          (message "gix-blame failed: %s"
                                   (error-message-string err))))))))
               (lambda (msg)
                 (when (buffer-live-p src)
                   (with-current-buffer src
                     (setq iys/gix-blame--request-id nil)
                     (message "gix-blame failed: %s" msg))))))))))

(defun iys/gix-blame-refresh ()
  "Refresh the active gix blame view."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (src (plist-get (plist-get ctx :state) :source-buffer)))
    (with-current-buffer src
      (iys/gix-blame--refresh))))

(defun iys/gix-blame--refresh-buffer (buf)
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (setq iys/gix-blame--timer nil)
      (when iys/gix-blame-mode
        (iys/gix-blame--refresh)))))

(defun iys/gix-blame--schedule (&rest _)
  (when iys/gix-blame-mode
    (when (and iys/gix-blame--timer (timerp iys/gix-blame--timer))
      (cancel-timer iys/gix-blame--timer))
    (setq iys/gix-blame--timer
          (run-with-idle-timer iys/gix-blame-delay nil
                               #'iys/gix-blame--refresh-buffer
                               (current-buffer)))))

(defun iys/gix-blame--cancel-timer ()
  (when (and iys/gix-blame--timer (timerp iys/gix-blame--timer))
    (cancel-timer iys/gix-blame--timer))
  (setq iys/gix-blame--timer nil))

(defun iys/gix-blame--cancel-request ()
  (when iys/gix-blame--request-id
    (iys/gix-diff--cancel iys/gix-blame--request-id)
    (setq iys/gix-blame--request-id nil)))

(defun iys/gix-blame--buffer-name (file)
  (format "*gix-blame: %s*" (file-name-nondirectory file)))

(defvar-keymap iys/gix-blame-buffer-mode-map
  :parent special-mode-map
  "RET" #'iys/gix-blame-show-commit
  "i" #'iys/gix-blame-show-commit
  "d" #'iys/gix-blame-vc-diff
  "=" #'iys/gix-blame-vc-diff
  "l" #'iys/gix-blame-vc-log
  "a" #'iys/gix-blame-vc-annotate
  "b" #'iys/gix-blame-vc-annotate
  "f" #'iys/gix-blame-vc-file-at-rev
  "g" #'iys/gix-blame-refresh
  "q" #'iys/gix-blame-quit)

(define-derived-mode iys/gix-blame-buffer-mode special-mode "Gix-Blame"
  "Major mode for the side-by-side gix blame buffer."
  (display-line-numbers-mode -1)
  (setq-local truncate-lines t))

(defun iys/gix-blame--enable ()
  (unless buffer-file-name
    (user-error "This buffer is not visiting a file"))
  (unless (iys/gix-blame--available-p)
    (user-error "gix-diff module is not available"))
  (let* ((src (current-buffer))
         (src-win (selected-window))
         (total (window-total-width src-win)))
    (when (< total 40)
      (user-error "Window too narrow for side-by-side blame"))
    (let* ((width (max 20 (min iys/gix-blame-width (max 20 (- total 30)))))
           (blame-buf (get-buffer-create (iys/gix-blame--buffer-name buffer-file-name)))
           (blame-win (split-window src-win (- total width) 'left)))
      (with-current-buffer blame-buf
        (iys/gix-blame-buffer-mode)
        (setq-local iys/gix-blame--source-buffer src)
        (setq-local line-spacing (buffer-local-value 'line-spacing src))
        (let ((inhibit-read-only t))
          (erase-buffer)))
      (set-window-buffer blame-win blame-buf)
      (setq-local iys/gix-blame--state
                  (list :source-buffer src
                        :blame-buffer blame-buf
                        :source-window src-win
                        :blame-window blame-win))
      (setq iys/gix-blame--saved-truncate-lines
            (if (local-variable-p 'truncate-lines)
                truncate-lines
              'unset))
      (setq-local truncate-lines t)
      (add-hook 'after-save-hook #'iys/gix-blame--refresh-buffer nil t)
      (add-hook 'after-revert-hook #'iys/gix-blame--refresh-buffer nil t)
      (add-hook 'after-change-functions #'iys/gix-blame--schedule nil t)
      (add-hook 'kill-buffer-hook #'iys/gix-blame--cleanup nil t)
      (add-hook 'post-command-hook #'iys/gix-blame--post-command nil t)
      (add-hook 'window-scroll-functions #'iys/gix-blame--window-scrolled)
      (with-current-buffer blame-buf
        (add-hook 'post-command-hook #'iys/gix-blame--post-command nil t)
        (add-hook 'kill-buffer-hook #'iys/gix-blame--blame-buffer-killed nil t))
      (iys/gix-blame--refresh)
      (when (window-live-p blame-win)
        (set-window-start blame-win
                          (iys/gix-blame--line-position blame-buf (line-number-at-pos)))
        (set-window-point blame-win
                          (iys/gix-blame--line-position blame-buf (line-number-at-pos))))
      (select-window src-win)
      (iys/gix-blame--update-mode-line))))

(defun iys/gix-blame--update-mode-line ()
  (force-mode-line-update t))

(defun iys/gix-blame--cleanup ()
  "Clean up when the source buffer is killed."
  (iys/gix-blame--cancel-timer)
  (iys/gix-blame--cancel-request)
  (when iys/gix-blame--state
    (let ((state iys/gix-blame--state)
          (iys/gix-blame--syncing t))
      (setq iys/gix-blame--state nil)
      (let ((bb (plist-get state :blame-buffer))
            (bw (plist-get state :blame-window)))
        (when (and (window-live-p bw)
                   (not (eq (window-buffer bw) (current-buffer))))
          (when (eq (selected-window) bw)
            (select-window (plist-get state :source-window)))
          (delete-window bw))
        (when (buffer-live-p bb)
          (with-current-buffer bb
            (setq-local iys/gix-blame--source-buffer nil)
            (remove-hook 'post-command-hook #'iys/gix-blame--post-command t)
            (remove-hook 'kill-buffer-hook #'iys/gix-blame--blame-buffer-killed t)
            (let ((kill-buffer-query-functions nil))
              (kill-buffer bb))))))))

(defun iys/gix-blame--blame-buffer-killed ()
  "Clean up when the blame buffer is killed."
  (let ((src iys/gix-blame--source-buffer))
    (when (and (buffer-live-p src)
               (buffer-local-value 'iys/gix-blame-mode src))
      (with-current-buffer src
        (iys/gix-blame-mode -1)))))

(defun iys/gix-blame--disable ()
  (iys/gix-blame--cancel-timer)
  (iys/gix-blame--cancel-request)
  (let ((state iys/gix-blame--state)
        (src (current-buffer)))
    (remove-hook 'after-save-hook #'iys/gix-blame--refresh-buffer t)
    (remove-hook 'after-revert-hook #'iys/gix-blame--refresh-buffer t)
    (remove-hook 'after-change-functions #'iys/gix-blame--schedule t)
    (remove-hook 'kill-buffer-hook #'iys/gix-blame--cleanup t)
    (remove-hook 'post-command-hook #'iys/gix-blame--post-command t)
    (if (eq iys/gix-blame--saved-truncate-lines 'unset)
        (kill-local-variable 'truncate-lines)
      (setq-local truncate-lines iys/gix-blame--saved-truncate-lines))
    (setq iys/gix-blame--saved-truncate-lines 'unset)
    (when state
      (setq iys/gix-blame--state nil)
      (let ((bb (plist-get state :blame-buffer))
            (bw (plist-get state :blame-window))
            (sw (plist-get state :source-window)))
        (let ((iys/gix-blame--syncing t))
          (when (and (window-live-p bw)
                     (not (eq (window-buffer bw) src)))
            (when (eq (selected-window) bw)
              (when (window-live-p sw)
                (select-window sw)))
            (delete-window bw))
          (when (buffer-live-p bb)
            (with-current-buffer bb
              (setq-local iys/gix-blame--source-buffer nil)
              (remove-hook 'post-command-hook #'iys/gix-blame--post-command t)
              (remove-hook 'kill-buffer-hook #'iys/gix-blame--blame-buffer-killed t)
              (let ((kill-buffer-query-functions nil))
                (kill-buffer bb))))))
      (iys/gix-blame--update-mode-line))))

;;;###autoload
(define-minor-mode iys/gix-blame-mode
  "Show a side-by-side git blame buffer for the current file."
  :lighter nil
  (if iys/gix-blame-mode
      (condition-case err
          (iys/gix-blame--enable)
        (error
         (setq iys/gix-blame-mode nil)
         (signal (car err) (cdr err))))
    (iys/gix-blame--disable)))

;;;###autoload
(defun iys/gix-blame ()
  "Toggle side-by-side git blame view for the current file."
  (interactive)
  (iys/gix-blame-mode 'toggle))

;;;###autoload
(defun iys/gix-blame-quit ()
  "Close the active side-by-side blame view."
  (interactive)
  (let* ((ctx (ignore-errors (iys/gix-blame--context)))
         (state (and ctx (plist-get ctx :state)))
         (src (or (and state (plist-get state :source-buffer))
                  iys/gix-blame--source-buffer))
         (sw (and state (plist-get state :source-window))))
    (when (and (buffer-live-p src)
               (buffer-local-value 'iys/gix-blame-mode src))
      (when (and (window-live-p sw) (not (eq (selected-window) sw)))
        (select-window sw))
      (with-current-buffer src
        (iys/gix-blame-mode -1)))))

;;;###autoload
(defun iys/gix-blame-show-commit ()
  "Show detailed blame information for the current line."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (entry (plist-get ctx :entry)))
    (cond
     ((not entry)
      (message "No blame annotation on this line"))
     ((alist-get 'uncommitted entry)
      (user-error "Current line has uncommitted changes"))
     (t
      (let ((rev (or (alist-get 'commit entry) (alist-get 'id entry))))
        (iys/gix-vc-show-commit rev (plist-get ctx :file)))))))

;;;###autoload
(defun iys/gix-blame-vc-diff ()
  "Show the current blame line's commit diff using native VC."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (rev (iys/gix-blame--current-commit)))
    (unless rev
      (user-error "Current line is not committed"))
    (iys/gix-vc-diff-commit rev (plist-get ctx :file))))

;;;###autoload
(defun iys/gix-blame-vc-log ()
  "Show the current file's native VC log at the blame line's commit."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (file (plist-get ctx :file))
         (rev (iys/gix-blame--current-commit)))
    (iys/gix-vc-log file rev)))

;;;###autoload
(defun iys/gix-blame-vc-annotate ()
  "Open native `vc-annotate' for the current file at the blame line's commit."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (file (plist-get ctx :file))
         (rev (iys/gix-blame--current-commit)))
    (iys/gix-vc-annotate file rev)))

;;;###autoload
(defun iys/gix-blame-vc-file-at-rev ()
  "Visit the current file at the blame line's commit using native VC."
  (interactive)
  (let* ((ctx (iys/gix-blame--context))
         (file (plist-get ctx :file))
         (rev (iys/gix-blame--current-commit)))
    (unless rev
      (user-error "Current line is not committed"))
    (iys/gix-vc-find-file-at-rev file rev)))

(provide 'init-gix-blame)
