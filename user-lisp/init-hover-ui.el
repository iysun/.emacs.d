;;; init-hover-ui.el --- Rust 悬浮 hover 与补全面板 -*- lexical-binding: t; -*-

;;; Commentary:
;; 用 Rust 软渲染小窗显示 lspmux hover 文档与补全列表。
;; 颜色和字体从当前 Emacs 主题动态读取，避免与 dank-emacs/FiraCode 不一致；
;; 图形界面且 helper 可执行文件存在时启用，否则回退到 message/原 posframe。

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'nadvice)

(declare-function json-serialize "json" (object &rest args))
(declare-function json-parse-string "json" (string &rest args))
(declare-function gui-set-selection "frame" (type data &optional frame))
(declare-function face-attribute "faces" (face attribute &optional frame inherit))
(declare-function lspmux-async--prefix "lspmux-async")
(declare-function lspmux-async--display-label "lspmux-async")
(declare-function lspmux-async--note "lspmux-async")
(declare-function lspmux-async--deprecated-p "lspmux-async")
(declare-function lspmux-async--schedule-resolve "lspmux-async")
(declare-function lspmux-async-menu-mode "lspmux-async")
(declare-function lspmux-async-accept "lspmux-async")
(declare-function lspmux-async-hide "lspmux-async")
(declare-function lspmux-async--show-hover "lspmux-async")
(declare-function lspmux-async--show-doc "lspmux-async")
(declare-function lspmux-async--popup "lspmux-async")
(declare-function lspmux-async--dismiss "lspmux-async")
(declare-function lspmux-async-next "lspmux-async")
(declare-function lspmux-async-prev "lspmux-async")
(declare-function lspmux-async--page "lspmux-async")
(declare-function evil-define-key* "evil" (state keymap &rest args))

(defvar lspmux-async--shown)
(defvar lspmux-async--index)
(defvar lspmux-async--rows)
(defvar iys/ui-default-font-family)

(defgroup iys/hover-ui nil
  "Rust 悬浮 hover 与补全面板。"
  :group 'tools)

(defcustom iys/hover-ui-program
  (expand-file-name
   (if (eq system-type 'windows-nt)
       "tools/iys-hover-ui/target/release/iys-hover-ui.exe"
     "tools/iys-hover-ui/target/release/iys-hover-ui")
   user-emacs-directory)
  "iys-hover-ui 可执行文件路径（按平台自动选择扩展名）。"
  :type 'file)

(defcustom iys/hover-ui-width 640
  "hover 面板宽度（逻辑点）。"
  :type 'number)

(defcustom iys/hover-ui-font-size nil
  "面板字号（逻辑像素）。nil 表示按 default face 的 :height 从 pt 换算；数字则直接覆盖。"
  :type '(choice (const :tag "跟随 Emacs default face" nil) number))

(defcustom iys/hover-ui-font-family nil
  "面板字体族；nil 表示跟随当前 frame 的 default face。"
  :type '(choice (const :tag "跟随 Emacs default face" nil) string))

(defcustom iys/hover-ui-completions t
  "是否用 Rust 悬浮窗显示 lspmux 补全列表。"
  :type 'boolean)

(defcustom iys/hover-ui-completions-width nil
  "补全列表宽度（逻辑像素）；nil 按候选与注释列宽自动计算（Corfu 风格）。"
  :type '(choice (const :tag "按内容自动（Corfu 风格）" nil) number))

(defconst iys/hover-ui--completions-pad 6.0
  "保留的兼容常量；对齐 Corfu 后补全列表无上下内边距。")

(defconst iys/hover-ui--completions-row-factor 1.21
  "补全列表行高相对字号的倍数，对齐 Emacs/Corfu 的 default-line-height。")

(defconst iys/hover-ui--completions-count 10
  "补全列表可见行数回退值，对齐 Corfu 的 `corfu-count'。")

(defconst iys/hover-ui--completions-scroll-margin 2
  "补全滚动时首尾保留的行数，对齐 Corfu 的 `corfu-scroll-margin'。")

(defun iys/hover-ui--completion-count ()
  "返回补全列表可见行数；已加载 Corfu 时跟随 `corfu-count'。"
  (if (and (boundp 'corfu-count) (integerp corfu-count) (> corfu-count 0))
      corfu-count
    iys/hover-ui--completions-count))

(defconst iys/hover-ui--completions-safety-width 560.0
  "Rust 默认补全宽度，仅用于文档说明。")

(defconst iys/hover-ui--fallback-palette
  '(("bg" . "#2b292f")
    ("fg" . "#e6e0e9")
    ("accent" . "#D0BCFF")
    ("border" . "#4f378b")
    ("muted" . "#948f99")
    ("selected_bg" . "#4f378b")
    ("selected_fg" . "#d7c6ff")
    ("ok" . "#7fff9a")
    ("error" . "#434149"))
  "主题 face 取不到时的 dank-emacs 回退色。")

(defvar iys/hover-ui--process nil)
(defvar iys/hover-ui--rx-buffer "")
(defvar iys/hover-ui--last-text nil)
(defvar iys/hover-ui--visible nil)
(defvar iys/hover-ui--completions-visible nil)
(defvar iys/hover-ui--completions-buffer nil)
(defvar iys/hover-ui--completion-user-moved nil
  "用户主动移动过补全选择时非 nil；未移动时刷新候选保持预选首项。")

(defun iys/hover-ui-available-p ()
  "图形界面且 Rust helper 可执行时返回非 nil。"
  (and (display-graphic-p)
       (file-executable-p iys/hover-ui-program)))

(defun iys/hover-ui--send (obj)
  "向 helper 发送一条 JSON 行；进程不可用时返回 nil。"
  (let ((proc iys/hover-ui--process))
    (when (process-live-p proc)
      (process-send-string proc (concat (json-serialize obj) "\n"))
      t)))

(defun iys/hover-ui--ensure-process ()
  "确保 helper 进程存活并返回它。"
  (unless (process-live-p iys/hover-ui--process)
    (setq iys/hover-ui--rx-buffer ""
          iys/hover-ui--process
          (make-process
           :name "iys-hover-ui"
           :command (list iys/hover-ui-program)
           :connection-type 'pipe
           ;; json-serialize 已是 UTF-8 字节，binary 避免 Emacs 二次转码。
           :coding 'binary
           :noquery t
           :filter #'iys/hover-ui--filter
           :sentinel #'iys/hover-ui--sentinel
           :stderr (get-buffer-create " *iys-hover-ui-stderr*"))))
  iys/hover-ui--process)

(defun iys/hover-ui--handle-copy ()
  "把最近一次 hover 文本放入 kill-ring 与系统剪贴板。"
  (when (and iys/hover-ui--last-text
             (not (string-empty-p iys/hover-ui--last-text)))
    (ignore-errors (kill-new iys/hover-ui--last-text))
    (condition-case err
        (gui-set-selection 'CLIPBOARD iys/hover-ui--last-text)
      (error (message "[iys-hover-ui] 写剪贴板失败：%s" (error-message-string err))))
    (ignore-errors (iys/hover-ui--send '(:cmd "copied")))
    (message "已复制 hover 文档")))

(defun iys/hover-ui--handle-pick (index)
  "处理补全面板点击：选中 INDEX 并接受。"
  (let ((buf iys/hover-ui--completions-buffer))
    (when (and iys/hover-ui--completions-visible
               (integerp index)
               (buffer-live-p buf))
      (with-current-buffer buf
        (condition-case err
            (progn
              (setq lspmux-async--index index)
              (if (fboundp 'lspmux-async-accept)
                  (lspmux-async-accept)
                (when (fboundp 'lspmux-async-hide)
                  (lspmux-async-hide))))
          (error
           (message "[iys-hover-ui] 选择补全失败：%s" (error-message-string err))))))))

(defun iys/hover-ui--handle-completions-close ()
  "处理补全面板窗口发出的关闭事件。"
  (let ((buf iys/hover-ui--completions-buffer))
    (setq iys/hover-ui--completions-visible nil
          iys/hover-ui--completions-buffer nil)
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (fboundp 'lspmux-async-hide)
          (ignore-errors (lspmux-async-hide)))))))

(defun iys/hover-ui--handle-line (line)
  "处理 Rust helper 输出的一行 JSON。"
  (unless (string-empty-p line)
    (condition-case err
        (let* ((obj (json-parse-string line :object-type 'hash-table))
               (event (gethash "event" obj)))
          (cond
           ((equal event "copy")
            (iys/hover-ui--handle-copy))
           ((equal event "pick")
            (iys/hover-ui--handle-pick (gethash "index" obj)))
           ((equal event "close")
            (if (equal (gethash "target" obj) "completions")
                (iys/hover-ui--handle-completions-close)
              (setq iys/hover-ui--visible nil)))))
      (error
       (message "[iys-hover-ui] 无法解析事件：%s" (error-message-string err))))))

(defun iys/hover-ui--filter (_proc output)
  "把 helper 输出按行交给 `iys/hover-ui--handle-line'。"
  (setq iys/hover-ui--rx-buffer (concat iys/hover-ui--rx-buffer output))
  (while (string-match "\n" iys/hover-ui--rx-buffer)
    (let ((line (substring iys/hover-ui--rx-buffer 0 (match-beginning 0))))
      (setq iys/hover-ui--rx-buffer
            (substring iys/hover-ui--rx-buffer (match-end 0)))
      (iys/hover-ui--handle-line (string-trim line)))))

(defun iys/hover-ui--sentinel (proc _event)
  "helper 退出时清掉本地状态，避免继续向死进程发送。"
  (when (eq proc iys/hover-ui--process)
    (setq iys/hover-ui--process nil
          iys/hover-ui--rx-buffer ""
          iys/hover-ui--visible nil
          iys/hover-ui--completions-visible nil
          iys/hover-ui--completions-buffer nil)))

(defun iys/hover-ui--face-color (face attr fallback)
  "读取当前主题下 FACE 的 ATTR 颜色；无效时返回 FALLBACK。"
  (let ((value (ignore-errors (face-attribute face attr nil t))))
    (if (and (stringp value)
             (not (member value '("unspecified" "unspecified-fg" "unspecified-bg"))))
        value
      fallback)))

(defun iys/hover-ui--ensure-corfu ()
  "按需加载 Corfu，以便读取它的 faces 与配置默认值。"
  (when (and (not (featurep 'corfu)) (locate-library "corfu"))
    (require 'corfu nil t)))

(defun iys/hover-ui--palette ()
  "从当前 Corfu/Company faces 构造 Rust 面板调色板。"
  (iys/hover-ui--ensure-corfu)
  (let* ((fallback (lambda (key)
                     (cdr (assoc key iys/hover-ui--fallback-palette))))
         (tooltip-bg (iys/hover-ui--face-color 'tooltip :background
                                               (funcall fallback "bg")))
         (tooltip-fg (iys/hover-ui--face-color 'tooltip :foreground
                                               (funcall fallback "fg")))
         (bg (iys/hover-ui--face-color 'corfu-default :background tooltip-bg))
         (fg (iys/hover-ui--face-color 'corfu-default :foreground tooltip-fg))
         (accent (iys/hover-ui--face-color
                  'completions-common-part :foreground
                  (iys/hover-ui--face-color
                   'font-lock-function-name-face :foreground
                   (funcall fallback "accent"))))
         (border (iys/hover-ui--face-color
                  'corfu-border :background
                  (funcall fallback "border")))
         (muted (iys/hover-ui--face-color
                 'corfu-annotations :foreground
                 (iys/hover-ui--face-color
                  'completions-annotations :foreground
                  (iys/hover-ui--face-color 'shadow :foreground
                                            (funcall fallback "muted")))))
         (selected-bg (iys/hover-ui--face-color
                       'corfu-current :background
                       (iys/hover-ui--face-color
                        'highlight :background
                        (funcall fallback "selected_bg"))))
         (selected-fg (iys/hover-ui--face-color
                       'corfu-current :foreground
                       (iys/hover-ui--face-color
                        'region :foreground
                        (funcall fallback "selected_fg"))))
         (ok (iys/hover-ui--face-color
              'success :foreground
              (iys/hover-ui--face-color 'lspmux-async-ok :foreground
                                        (funcall fallback "ok"))))
         (err (iys/hover-ui--face-color
               'corfu-deprecated :foreground
               (iys/hover-ui--face-color 'shadow :foreground
                                         (funcall fallback "error")))))
    (list :bg bg
          :fg fg
          :accent accent
          :border border
          :muted muted
          :selected_bg selected-bg
          :selected_fg selected-fg
          :ok ok
          :error err)))

(defun iys/hover-ui--font-family ()
  "面板字体族：优先用户选项，否则跟随当前 frame 的 default face。"
  (or iys/hover-ui-font-family
      (let ((family (ignore-errors (face-attribute 'default :family nil t))))
        (if (and (stringp family)
                 (not (string= family "default"))
                 (not (string-empty-p family)))
            family
          (if (and (boundp 'iys/ui-default-font-family)
                   (stringp iys/ui-default-font-family)
                   (not (string-empty-p iys/ui-default-font-family)))
              iys/ui-default-font-family
            "FiraCode Nerd Font")))))

(defun iys/hover-ui--font-size ()
  "面板字号（逻辑像素）：优先自定义，其次跟随 default face 的 :height（pt 换算成 px）。"
  (or (and (numberp iys/hover-ui-font-size)
           (> iys/hover-ui-font-size 0)
           iys/hover-ui-font-size)
      (let ((height (ignore-errors (face-attribute 'default :height nil t))))
        (if (and (integerp height) (> height 10))
            (* height (/ 4.0 30.0))
          14.0))))

(defun iys/hover-ui--clean-hover-text (text)
  "把 lspmux hover 的原始 Markdown 清洗成紧凑的纯文本。"
  (let (lines blank)
    (dolist (raw (split-string (or text "") "\n"))
      (let ((line (string-trim-right raw)))
        (cond
         ((string-match-p "\\`[ \t]*```" line)
          nil)
         ((string-match-p "\\`[ \t]*\\(?:---\\|\\*\\*\\*\\|___\\)[ \t]*\\'" line)
          (unless blank
            (push "" lines)
            (setq blank t)))
         (t
          (let ((s (replace-regexp-in-string
                    "\\[\\([^]]+\\)\\](\\([^)]+\\))" "\\1" line)))
            (setq s (replace-regexp-in-string "`" "" s))
            (setq s (replace-regexp-in-string "\\*\\*\\([^*]+\\)\\*\\*" "\\1" s))
            (setq s (replace-regexp-in-string "\\`[ \t]*#\\{1,6\\}[ \t]+" "" s))
            (if (string-match-p "\\`[ \t]*\\'" s)
                (unless blank
                  (push "" lines)
                  (setq blank t))
              (push s lines)
              (setq blank nil)))))))
    (let ((out (nreverse lines)))
      (while (and out (string= (car out) ""))
        (setq out (cdr out)))
      (setq out (reverse out))
      (while (and out (string= (car out) ""))
        (setq out (cdr out)))
      (mapconcat #'identity (reverse out) "\n"))))

(defun iys/hover-ui--wrapped-rows (text cols)
  "估算 TEXT 在 COLS 列宽下按单词折行后的行数。"
  (let ((rows 0))
    (dolist (line (split-string (or text "") "\n"))
      (if (string-match-p "\\`[ \t]*\\'" line)
          (setq rows (1+ rows))
        (let ((line-rows 1)
              (used 0))
          (dolist (word (split-string line "[ \t]+" t))
            (let* ((ww (max 1 (string-width word)))
                   (need (if (= used 0) ww (1+ ww))))
              (cond
               ((<= (+ used need) cols)
                (setq used (+ used need)))
               ((> ww cols)
                (when (> used 0)
                  (setq line-rows (1+ line-rows)
                        used 0))
                (let ((chunks (ceiling (/ (float ww) cols))))
                  (setq line-rows (+ line-rows (1- chunks)))
                  (setq used (- ww (* (1- chunks) cols)))))
               (t
                (setq line-rows (1+ line-rows)
                      used ww)))))
          (setq rows (+ rows line-rows)))))
    rows))

(defun iys/hover-ui--text-height (text width font-size)
  "估算 TEXT 在 WIDTH 逻辑点、FONT-SIZE 逻辑点下的面板高度（逻辑点）。"
  (let* ((char-width (* font-size 0.6))
         (cols (max 20 (floor (- width 40) char-width)))
         (rows (iys/hover-ui--wrapped-rows (or text "") cols)))
    (max 72.0
         (min 480.0
              (ceiling (+ 30.0
                          (* font-size 1.55)
                          (* rows font-size 1.40)))))))

(defun iys/hover-ui--anchor ()
  "返回当前字符左上角的屏幕物理像素坐标 (X Y)。"
  (let* ((win (selected-window))
         (edges (window-absolute-pixel-edges win))
         (posn (posn-at-point (point) win))
         (xy (and posn (posn-x-y posn))))
    (list (+ (nth 0 edges) (or (car xy) 0))
          (+ (nth 1 edges) (or (cdr xy) 0)))))

(defun iys/hover-ui--parent-hwnd ()
  "Windows 下返回当前 frame 的 HWND（整数）；其余平台返回 nil。"
  (when (eq system-type 'windows-nt)
    (let ((id (frame-parameter (window-frame (selected-window)) 'window-id)))
      (cond
       ((integerp id) (and (> id 0) id))
       ((stringp id)
        (let ((n (string-to-number id)))
          (and (> n 0) n)))))))

(defun iys/hover-ui-show (text)
  "在字符旁显示 hover 文档 TEXT；不可用时回退 `message'。"
  (if (not (iys/hover-ui-available-p))
      (message "%s" text)
    (condition-case err
        (let* ((text (iys/hover-ui--clean-hover-text text))
               (width (float iys/hover-ui-width))
               (font-size (iys/hover-ui--font-size))
               (height (float (iys/hover-ui--text-height text width font-size)))
               (anchor (iys/hover-ui--anchor))
               (x (float (nth 0 anchor)))
               (y (float (nth 1 anchor))))
          (iys/hover-ui--ensure-process)
          (setq iys/hover-ui--last-text text)
          (add-hook 'pre-command-hook #'iys/hover-ui--pre-command)
          (iys/hover-ui--send
           (list :cmd "show"
                 :text text
                 :x x :y y
                 :width width :height height
                 :font_size (float font-size)
                 :font_family (iys/hover-ui--font-family)
                 :parent_hwnd (iys/hover-ui--parent-hwnd)
                 :palette (iys/hover-ui--palette)))
          (setq iys/hover-ui--visible t))
      (error
       (setq iys/hover-ui--visible nil)
       (message "[iys-hover-ui] %s" (error-message-string err))
       (message "%s" text)))))

(defun iys/hover-ui-hide ()
  "隐藏 hover 悬浮窗（不影响补全列表）。"
  (interactive)
  (when (process-live-p iys/hover-ui--process)
    (ignore-errors (iys/hover-ui--send '(:cmd "hide"))))
  (setq iys/hover-ui--visible nil))

(defun iys/hover-ui--pre-command ()
  "离开 hover 相关命令时自动关掉悬浮窗。"
  (when (and iys/hover-ui--visible
             (not (memq this-command '(iys/lsp-hover lspmux-async-hover))))
    (iys/hover-ui-hide)))

(defun iys/hover-ui--completion-item-plist (item)
  "把 lspmux 补全 ITEM 转成 Rust 需要的精简 plist。"
  (let* ((raw-label (or (plist-get item :label) ""))
         (label (if (fboundp 'lspmux-async--display-label)
                    (lspmux-async--display-label raw-label)
                  raw-label))
         (note (if (fboundp 'lspmux-async--note)
                   (or (lspmux-async--note item) "")
                 ""))
         (source (cond
                  ((plist-get item :lspmux-async-local) "local")
                  ((equal (plist-get item :lspmuxSource) "ctags") "ctags")
                  (t "lsp")))
         (deprecated (and (fboundp 'lspmux-async--deprecated-p)
                          (lspmux-async--deprecated-p item)
                          t)))
    (list :label (if (stringp label) label (format "%s" label))
          :note (if (stringp note) note (format "%s" note))
          :source source
          :deprecated (and deprecated t))))

(defun iys/hover-ui-completions-show (items prefix start total index)
  "显示 lspmux 补全 window slice。
ITEMS 为当前可见项列表，PREFIX 为输入前缀，START 为 slice 起始下标，
TOTAL 为总候选数，INDEX 为当前选中项的绝对下标（-1 表示无选中）。
宽度按 Corfu 的列宽逻辑计算，行高对齐 `default-line-height`。"
  (if (or (not iys/hover-ui-completions)
          (not (iys/hover-ui-available-p))
          (null items))
      (iys/hover-ui-completions-hide)
    (condition-case err
        (let* ((font-size (iys/hover-ui--font-size))
               (payload-items (mapcar #'iys/hover-ui--completion-item-plist items))
               (rows (length payload-items))
               (char-width (* font-size 0.6))
               (max-label (apply #'max 1
                                 (mapcar (lambda (it)
                                           (string-width (plist-get it :label)))
                                         payload-items)))
               (max-note (apply #'max 0
                                (mapcar (lambda (it)
                                          (string-width (plist-get it :note)))
                                        payload-items)))
               (cols (max 15 (min 100 (+ 3 max-label max-note))))
               (frame-cols (max 15 (- (or (and (fboundp 'frame-width)
                                               (frame-width))
                                          80)
                                      4)))
               (cols (min cols frame-cols))
               (auto-width (* cols char-width))
               (width (float (if (numberp iys/hover-ui-completions-width)
                                 (max 120.0 iys/hover-ui-completions-width)
                               auto-width)))
               (height (float (+ (* rows font-size
                                     iys/hover-ui--completions-row-factor)
                                 2.0)))
               (anchor (iys/hover-ui--anchor))
               (x (float (nth 0 anchor)))
               (y (float (nth 1 anchor)))
               (payload (vconcat payload-items)))
          (iys/hover-ui--ensure-process)
          (setq iys/hover-ui--completions-buffer (current-buffer)
                iys/hover-ui--completions-visible t)
          (iys/hover-ui--send
           (list :cmd "show-completions"
                 :prefix (or prefix "")
                 :items payload
                 :start (or start 0)
                 :total (or total rows)
                 :selected (or index -1)
                 :x x :y y
                 :width width :height height
                 :font_size (float font-size)
                 :font_family (iys/hover-ui--font-family)
                 :parent_hwnd (iys/hover-ui--parent-hwnd)
                 :palette (iys/hover-ui--palette))))
      (error
       (setq iys/hover-ui--completions-visible nil
             iys/hover-ui--completions-buffer nil)
       (message "[iys-hover-ui] 显示补全失败：%s" (error-message-string err))))))

(defun iys/hover-ui-completions-hide ()
  "隐藏 Rust 补全列表（不影响 hover 面板）。"
  (when (process-live-p iys/hover-ui--process)
    (ignore-errors (iys/hover-ui--send '(:cmd "hide-completions"))))
  (setq iys/hover-ui--completions-visible nil
        iys/hover-ui--completions-buffer nil
        iys/hover-ui--completion-user-moved nil))

(defun iys/hover-ui--around-show-hover (orig text tick)
  "接管 `lspmux-async--show-hover'：图形界面走 Rust 面板，否则回退 ORIG。"
  (if (iys/hover-ui-available-p)
      (iys/hover-ui-show text)
    (funcall orig text tick)))

(defun iys/hover-ui--completion-visible-shown-p ()
  "Rust 补全列表可见且有候选时返回非 nil。"
  (and iys/hover-ui--completions-visible
       (boundp 'lspmux-async--shown)
       lspmux-async--shown))

(defun iys/hover-ui--completion-set-index (index)
  "设置 lspmux 当前补全 INDEX 并刷新外部 Rust 列表。"
  (setq lspmux-async--index index
        iys/hover-ui--completion-user-moved t)
  (when (fboundp 'lspmux-async--popup)
    (lspmux-async--popup))
  (when (fboundp 'lspmux-async--schedule-resolve)
    (lspmux-async--schedule-resolve)))

(defun iys/hover-ui--around-completion-next (orig &rest args)
  "外部列表时像 Corfu 默认（cycle=nil）一样向后移动，不循环回绕。"
  (if (not (iys/hover-ui--completion-visible-shown-p))
      (apply orig args)
    (let* ((n (length lspmux-async--shown))
           (i (if (boundp 'lspmux-async--index) lspmux-async--index -1))
           (next (if (< i 0) 0 (min (1- n) (1+ i)))))
      (iys/hover-ui--completion-set-index next))))

(defun iys/hover-ui--around-completion-prev (orig &rest args)
  "外部列表时预览/选择向前移动，并像 Corfu preselect=valid 一样夹在首项。"
  (if (not (iys/hover-ui--completion-visible-shown-p))
      (apply orig args)
    (let* ((i (if (boundp 'lspmux-async--index) lspmux-async--index -1))
           (prev (if (<= i 0) 0 (1- i))))
      (iys/hover-ui--completion-set-index prev))))

(defun iys/hover-ui--around-completion-page (orig delta &rest args)
  "外部列表时翻页按 Corfu 的 count 行步进并夹在有效范围。"
  (if (not (and (iys/hover-ui--completion-visible-shown-p)
                (numberp delta)))
      (apply orig delta args)
    (let* ((n (length lspmux-async--shown))
           (i (if (boundp 'lspmux-async--index) lspmux-async--index -1))
           (count (iys/hover-ui--completion-count))
           (step (if (> delta 0) count (- count)))
           (next (if (< i 0)
                     (if (> delta 0) 0 (1- n))
                   (max 0 (min (1- n) (+ i step))))))
      (iys/hover-ui--completion-set-index next))))

(defun iys/hover-ui--around-completion-popup (orig &rest args)
  "接管 `lspmux-async--popup'：用 Rust 悬浮列表替代 posframe。
默认预选首个候选、只显示 Corfu 的 count 行，未手动移动选择时异步刷新仍保持首项。"
  (if (not (and iys/hover-ui-completions (iys/hover-ui-available-p)))
      (apply orig args)
    (iys/hover-ui--ensure-corfu)
    (lspmux-async-menu-mode 1)
    (let* ((was-visible iys/hover-ui--completions-visible)
           (_ (unless was-visible
                (setq iys/hover-ui--completion-user-moved nil)))
           (shown (and (boundp 'lspmux-async--shown) lspmux-async--shown))
           (n (length shown))
           (index (if (boundp 'lspmux-async--index) lspmux-async--index -1))
           (index (cond ((= n 0) index)
                        ((not iys/hover-ui--completion-user-moved) 0)
                        ((< index 0)
                         (setq iys/hover-ui--completion-user-moved nil)
                         0)
                        ((>= index n) (1- n))
                        (t index)))
           (count (min n (iys/hover-ui--completion-count)))
           (start (if (<= n count)
                      0
                    (max 0
                         (min (- index iys/hover-ui--completions-scroll-margin)
                              (- n count)))))
           (items (and (> n 0)
                       (seq-subseq shown start (min n (+ start count)))))
           (prefix (if (fboundp 'lspmux-async--prefix)
                       (lspmux-async--prefix)
                     "")))
      (when (and (boundp 'lspmux-async--index)
                 (> n 0)
                 (not (eql index lspmux-async--index)))
        (setq lspmux-async--index index))
      (if (null items)
          (iys/hover-ui-completions-hide)
        (iys/hover-ui-completions-show items prefix start n index))
      (when (fboundp 'lspmux-async--schedule-resolve)
        (lspmux-async--schedule-resolve)))))

(defun iys/hover-ui--around-completion-dismiss (orig &rest args)
  "`lspmux-async--dismiss' 后同步隐藏 Rust 补全列表。"
  (prog1 (apply orig args)
    (when iys/hover-ui--completions-visible
      (iys/hover-ui-completions-hide))))

(defun iys/hover-ui--around-completion-show-doc (orig &rest args)
  "Rust 补全列表显示期间抑制 lspmux 的 posframe 文档面板。"
  (unless iys/hover-ui--completions-visible
    (apply orig args)))

(defun iys/hover-ui--hide-panels ()
  "收起 hover 与补全浮窗。"
  (when iys/hover-ui--visible
    (iys/hover-ui-hide))
  (when iys/hover-ui--completions-visible
    (iys/hover-ui-completions-hide)))

(defun iys/hover-ui--focus-changed ()
  "Emacs 失焦时收起浮窗，避免面板悬在其他应用之上。"
  (unless (and (fboundp 'frame-focus-state)
               (seq-some (lambda (frame) (eq t (frame-focus-state frame)))
                         (frame-list)))
    (iys/hover-ui--hide-panels)))

(defun iys/hover-ui--shutdown ()
  "退出 Emacs 时结束 helper 进程并清理状态。"
  (when (process-live-p iys/hover-ui--process)
    (ignore-errors (iys/hover-ui--send '(:cmd "quit")))
    (ignore-errors (delete-process iys/hover-ui--process)))
  (setq iys/hover-ui--process nil
        iys/hover-ui--rx-buffer ""
        iys/hover-ui--visible nil
        iys/hover-ui--completions-visible nil
        iys/hover-ui--completions-buffer nil))

(with-eval-after-load 'lspmux-async
  (advice-add 'lspmux-async--show-hover :around #'iys/hover-ui--around-show-hover)
  (advice-add 'lspmux-async--popup :around #'iys/hover-ui--around-completion-popup)
  (advice-add 'lspmux-async--dismiss :around #'iys/hover-ui--around-completion-dismiss)
  (advice-add 'lspmux-async--show-doc :around #'iys/hover-ui--around-completion-show-doc)
  (advice-add 'lspmux-async-next :around #'iys/hover-ui--around-completion-next)
  (advice-add 'lspmux-async-prev :around #'iys/hover-ui--around-completion-prev)
  (advice-add 'lspmux-async--page :around #'iys/hover-ui--around-completion-page)
  (when (boundp 'lspmux-async-menu-mode-map)
    (define-key lspmux-async-menu-mode-map (kbd "M-n") #'lspmux-async-next)
    (define-key lspmux-async-menu-mode-map (kbd "M-p") #'lspmux-async-prev)))

(with-eval-after-load 'evil
  (when (boundp 'lspmux-async-menu-mode-map)
    (evil-define-key* 'insert lspmux-async-menu-mode-map
      (kbd "M-n") #'lspmux-async-next
      (kbd "M-p") #'lspmux-async-prev)))

(add-hook 'kill-emacs-hook #'iys/hover-ui--shutdown)

;; Emacs 失焦时隐藏面板，跟随当前 Emacs frame 的焦点状态。
(when (boundp 'after-focus-change-function)
  (add-function :after after-focus-change-function #'iys/hover-ui--focus-changed))

(provide 'init-hover-ui)
;;; init-hover-ui.el ends here
