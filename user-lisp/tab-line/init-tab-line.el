;; user-lisp/tab-line/init-tab-line.el 	-*- lexical-binding: t -*-

;; ⚠ 不能省：否则 let 覆写会被当词法变量
(require 'tab-line)

(defconst iys/tab-line-group-name-max 20
  "tab-line 分组名（项目名）最多显示的字符数，超出截断并加省略号。")

(defun iys/tab-line--shorten-name (name)
  "把项目名 NAME 截到 `iys/tab-line-group-name-max' 个字符，超出加省略号。"
  (if (and (> iys/tab-line-group-name-max 1)
           (> (length name) iys/tab-line-group-name-max))
      (concat (substring name 0 (1- iys/tab-line-group-name-max)) "…")
    name))

(defun iys/tab-line-buffer-group-by-project (&optional buffer)
  "Group file buffers by project root via project.el.
项目内文件归 \"[项目]\"，项目外文件归 \"[Other]\"，非文件 buffer 统一归 \" Other \"。
项目名超过 `iys/tab-line-group-name-max' 个字符会截断并加省略号。
⚠ 返回值同时是分组的\"身份\"标识（`iys/tab-line--group-buffers' 用 `equal' 比较），
截断后若两个项目名前部相同，会被当成同一个组。"
  (with-current-buffer (or buffer (current-buffer))
    (let* ((file (buffer-file-name))
           (proj (and file (project-current nil file)))
           (root (when proj (project-root proj)))
           (name (iys/tab-line--shorten-name
                  (if root
                      (file-name-nondirectory (directory-file-name root))
                    "Other"))))
      (if file
          (concat "[" name "]")
        " Other "))))

(defun iys/tab-line--popup-buffer-p (buf)
  "BUF 是否应该被排除在 tab-line 之外：popper 弹窗或 dashboard 首页。
两者过去在 centaur-tabs 下都是靠 `centaur-tabs-local-mode' 局部开启 tab 栏，
等价于「默认不出现在全局 tab 栏」——这里在过滤层面还原同样效果。
popper 未加载/`popper-mode' 未开启时 `popper-popup-p' 不存在，做特性探测短路；
`derived-mode-p' 对未定义的 mode symbol（如 dashboard 未安装）天然返回 nil，
不需要额外 `featurep' 守卫。"
  (with-current-buffer buf
    (or (derived-mode-p 'dashboard-mode)
        (and (featurep 'popper) (fboundp 'popper-popup-p)
             (popper-popup-p buf)))))

(defun iys/tab-line-filter (buffers)
  "只保留文件 buffer，排除 LSP 服务端 buffer（`lspmux' 的进程 / events / stderr）与弹窗。"
  (let (result)
    (dolist (buf buffers (nreverse result))
      (let ((name (buffer-name buf)))
        (when (and (buffer-file-name buf)
                   (not (and name
                             (let ((case-fold-search t))
                               (string-match-p "\\`\\s-*\\*?lspmux\\[" name))))
                   (not (iys/tab-line--popup-buffer-p buf)))
          (push buf result))))))

(defun iys/tab-line--hide-tab-line (buf)
  "关掉 BUF 局部的 `tab-line-mode'。"
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (when tab-line-mode (tab-line-mode -1)))))

(defun iys/tab-line--show-tab-line (buf)
  "把 tab-line 还给 BUF（仅文件 buffer）。
走 `tab-line-mode--turn-on' 而不是直接 `(tab-line-mode 1)'：前者是 `global-tab-line-mode'
自己用的开启入口，会复查 minibuffer / `tab-line-exclude-modes' / `tab-line-exclude-buffers'
/ `tab-line-exclude' 这几条排除规则，不会在本来就不该有 tab-line 的 buffer（如
`completion-list-mode'）里凭空开出一条来。"
  (when (and (buffer-live-p buf) (buffer-file-name buf))
    (with-current-buffer buf
      (when (and global-tab-line-mode
                 (not tab-line-mode)
                 (fboundp 'tab-line-mode--turn-on))
        (tab-line-mode--turn-on)))))

(defun iys/tab-line--hide-in-popups (&rest _)
  "把当前所有打开着的 popper 弹窗的 tab-line 关掉。
`popper-open-popup-alist' 的元素形如 (window . buffer)，按定义全是弹窗，不必再判状态。"
  (dolist (win-buf popper-open-popup-alist)
    (iys/tab-line--hide-tab-line (cdr win-buf))))

(defun iys/tab-line--restore-on-raise (&optional buffer &rest _)
  "`popper-raise-popup' 之后把 tab-line 还给被提升的 BUFFER（参数语义与它一致）。"
  (iys/tab-line--show-tab-line (get-buffer (or buffer (current-buffer)))))

(defun iys/tab-line--restore-in-alist (win-buf-alist &rest _)
  "popper-mode 关闭时，把 tab-line 还给 WIN-BUF-ALIST 里的所有 buffer。
⚠ 这里不能靠 `popper-popup-status' 判断该不该还——popper 关闭时只还原 mode-line、清空
两张 alist，buffer 里的 `popper-popup-status' 仍留着 \\='popup 这个旧值。"
  (dolist (win-buf win-buf-alist)
    (iys/tab-line--show-tab-line (cdr win-buf))))

(with-eval-after-load 'popper
  (advice-add 'popper--update-popups      :after #'iys/tab-line--hide-in-popups)
  (advice-add 'popper-raise-popup         :after #'iys/tab-line--restore-on-raise)
  (advice-add 'popper--restore-mode-lines :after #'iys/tab-line--restore-in-alist))

(defconst iys/tab-line-tab-padding " "
  "每个标签左右各留的字面空格。
`:box' 的水平 line-width 在 tab-line 里填不出标签自己的底色，左右内边距只能写进文本；
这些空格会和标签名套上同一个 face。选中与否在更下游才知道，这里不分两套宽度。")

(defun iys/tab-line--pad ()
  "标签文字上下各留的像素，和 `iys/ui-bar-padding' 同一个数。
上沿加在字体 ascent 之上，下沿加在 descent 之下，两边才一样宽。
选中线贴着下沿留白的底边，所以这段空在字和线之间。"
  (if (boundp 'iys/ui-bar-padding) iys/ui-bar-padding 2))

(defun iys/tab-line--font-metric (index fallback)
  "当前 default 字体 `font-info' 的第 INDEX 项，取不到用 FALLBACK。"
  (let* ((font (ignore-errors (face-attribute 'default :font)))
         (info (and (fontp font) (ignore-errors (font-info font)))))
    (or (and (vectorp info) (> (length info) index) (aref info index))
        fallback)))

(defun iys/tab-line--rise ()
  "左 padding，同时把行向上撑高 `iys/tab-line--pad'。"
  (let ((ascent (iys/tab-line--font-metric 8 (default-font-height))))
    (propertize iys/tab-line-tab-padding
                'display `(space :height (,(+ ascent (iys/tab-line--pad))) :ascent 100))))

(defun iys/tab-line--drop ()
  "右 padding，同时把行向下撑高 `iys/tab-line--pad'。
空格高度要含字体 descent，多出来的那段才落到字形底边之外，线才贴得到 tab 底。"
  (let ((descent (iys/tab-line--font-metric 9 0)))
    (propertize iys/tab-line-tab-padding
                'display `(space :height (,(+ descent (iys/tab-line--pad))) :ascent 0))))

(defun iys/tab-line-tab-name (buffer &optional _buffers)
  "tab 标签文本：上沿留白 + buffer 名 +（文件改动未存时）● 标记 + 下沿留白。
覆写 `tab-line-tab-name-function'。截断仍由 `tab-line-tab-name-truncated-max' 处理。"
  (concat (iys/tab-line--rise)
          (buffer-name buffer)
          (and (buffer-local-value 'buffer-file-name buffer)
               (buffer-modified-p buffer)
               " ●")
          (iys/tab-line--drop)))

(defun iys/tab-line-refresh (&rest _)
  "改动/保存后刷新 tab-line，让 ● 修改标记及时更新
（tab-line 的默认缓存键不含 `buffer-modified-p'，不主动刷会滞后）。"
  (force-mode-line-update t))

(defun iys/tab-line--group-buffers (&optional group)
  "返回当前 tab-line 分组 GROUP（默认取当前 buffer 所在组）里、
实际会显示为 tab 的 buffer 列表，顺序与 tab-line 实际展示顺序一致。
直接复用 `tab-line-tabs-buffer-list-function'（已叠加本文件 eglot/popper/dashboard
过滤 advice）而不是另起一份枚举逻辑——否则很容易跟 tab-line 真实显示的内容跑偏。
排序复用 `tab-line-tabs-buffer-group-sort-function'，与 tab-line 内部
`tab-line-tabs-buffer-groups' 构建标签顺序时用的排序一致。"
  (let* ((group (or group (iys/tab-line-buffer-group-by-project (current-buffer))))
         (bufs (seq-filter
                (lambda (b) (equal (iys/tab-line-buffer-group-by-project b) group))
                (funcall tab-line-tabs-buffer-list-function))))
    (if (functionp tab-line-tabs-buffer-group-sort-function)
        (seq-sort tab-line-tabs-buffer-group-sort-function bufs)
      bufs)))

(defun iys/tab-line-kill-group-buffers ()
  "关闭当前 tab 分组（当前 project）内的所有 buffer。
对应 centaur-tabs 的 `centaur-tabs-kill-all-buffers-in-current-group'。"
  (interactive)
  (let ((bufs (iys/tab-line--group-buffers)))
    (if (null bufs)
        (message "当前分组没有可关闭的 buffer")
      (mapc #'kill-buffer bufs))))

(defun iys/tab-line-kill-other-group-buffers ()
  "关闭当前 tab 分组内除当前 buffer 外的所有 buffer。
对应 centaur-tabs 的 `centaur-tabs-kill-other-buffers-in-current-group'。"
  (interactive)
  (let ((bufs (remq (current-buffer) (iys/tab-line--group-buffers))))
    (if (null bufs)
        (message "当前分组没有其它 buffer 可关闭")
      (mapc #'kill-buffer bufs))))

(defconst iys/tab-line-ace-jump-keys (append "asdfghjklqwertyuiopzxcvbnm" nil)
  "ace-jump 可选字母池，主键位优先。当前分组 tab 数超过 26 个时，
超出部分本轮不参与标注/跳转——这是刻意的简化：同一 project 分组同时开 26+ 个
buffer tab 的场景已经超出人工数字母找 tab 的实用范围，不值得为此加多字符标签。")

(defun iys/tab-line-ace-jump (&optional arg)
  "为当前分组内每个 tab 标一个字母，按字母跳过去。
原生 tab-line 版对应 `centaur-tabs-ace-jump'。ARG 为 \\=`C-u C-u'（即 `(16)'）时，
改为关闭选中的 tab 而不是跳转过去；centaur-tabs 原版 `C-u' 单前缀的「交换 tab 顺序」
在原生 tab-line 下没有对应的可持久化 tab 顺序状态可交换，未移植，是与原版的唯一行为差异。

实现关键：`tab-line-format' 按 `(tabs buffer-name hscroll selected modified)' 缓存渲染结果，
这个缓存键不含 `tab-line-tab-name-function' 本身，所以单纯 let 绑定它、不主动清缓存的话
新标签不会显示。这里用 `tab-line-force-update' 在覆写前后各清一次缓存：
覆写前清一次让本轮字母标签能画出来；恢复原函数后再清一次，避免字母标签残留到下次显示。"
  (interactive "P")
  (let* ((bufs (iys/tab-line--group-buffers))
         (label-alist (seq-mapn #'cons iys/tab-line-ace-jump-keys bufs)))
    (if (null label-alist)
        (message "当前分组没有 tab 可跳转")
      (let ((orig tab-line-tab-name-function)
            key target)
        (unwind-protect
            (let ((tab-line-tab-name-function
                   (lambda (buf &optional buffers)
                     (let ((cell (rassq buf label-alist)))
                       (if cell
                           (concat "[" (char-to-string (car cell)) "] "
                                   (funcall orig buf buffers))
                         (funcall orig buf buffers))))))
              (tab-line-force-update nil)
              (setq key (read-char
                         (format "跳转到 tab [%s]: "
                                 (mapconcat (lambda (c) (char-to-string (car c)))
                                            label-alist " ")))))
          (tab-line-force-update nil))
        (setq target (cdr (assq key label-alist)))
        (cond
         ((null target) (message "无对应 tab: %c" key))
         ((equal arg '(16)) (kill-buffer target))
         (t (tab-line-select-tab-buffer target (selected-window))))))))

(progn
  (setq tab-line-tabs-function 'tab-line-tabs-buffer-groups)
  (setq tab-line-tabs-buffer-group-function #'iys/tab-line-buffer-group-by-project)
  (setq tab-line-tab-name-function #'iys/tab-line-tab-name)
  (setq tab-line-close-button-show nil)
  ;; 标签之间不再插分隔符。左右空格已经在名字里，再加一截会把间距叠成三格。
  (setq tab-line-separator "")
  ;; ⚠ 内置默认是 modified + special（整枚标签斜体），没有分组 face。
  ;; 改动标记已经写在标签文本的 ● 里，再让整枚标签变斜体会盖住选中态的正文色。
  (setq tab-line-tab-face-functions '(tab-line-tab-face-group))
  (advice-add 'tab-line-tabs-buffer-list :filter-return #'iys/tab-line-filter))

(add-hook 'first-change-hook #'iys/tab-line-refresh)
(add-hook 'after-save-hook   #'iys/tab-line-refresh)

(defun iys/tab-line--sync-mode ()
  "文件 buffer 显示 tab-line，其余 buffer 隐藏。"
  (let ((buf (current-buffer)))
    (if (buffer-file-name buf)
        (iys/tab-line--show-tab-line buf)
      (iys/tab-line--hide-tab-line buf))))

(defun iys/tab-line--enable-global ()
  (global-tab-line-mode 1)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (iys/tab-line--sync-mode))))

(add-hook 'after-init-hook #'iys/tab-line--enable-global)
(add-hook 'after-change-major-mode-hook #'iys/tab-line--sync-mode 100)
(add-hook 'find-file-hook #'iys/tab-line--sync-mode)
(add-hook 'after-save-hook #'iys/tab-line--sync-mode)

(defun iys/tab-line--group-names ()
  "当前所有 tab-line 分组名（按字母序去重），供 consult `?g' 源枚举。"
  (seq-sort #'string<
            (seq-uniq
             (mapcar #'iys/tab-line-buffer-group-by-project
                     (funcall tab-line-tabs-buffer-list-function)))))

(defun iys/tab-line-switch-group (group)
  "把当前窗口的 tab-line 切到 GROUP 分组视图，不改变当前 buffer。"
  (set-window-parameter nil 'tab-line-group group)
  (tab-line-force-update nil))

(defvar iys/consult--source-tab-line-group
  `( :name     "Tab Group"
     :narrow   ?g
     :items    ,#'iys/tab-line--group-names
     :action   ,#'iys/tab-line-switch-group)
  "consult-buffer 的 tab-line 分组切换源。")

(with-eval-after-load 'consult
  (add-to-list 'consult-buffer-sources 'iys/consult--source-tab-line-group 'append))

;; ⚠ provide 名撞内置库 tab-line.el
(provide 'init-tab-line)
