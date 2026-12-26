;; init-project.el 	-*- lexical-binding: t -*-

(require 'project)

;; 默认菜单里没有 project-dired（它只绑在 project-prefix-map 的 D 上），补进切换菜单
(with-eval-after-load 'project
  (unless (assq 'project-dired project-switch-commands)
    (let ((any (assq 'project-any-command project-switch-commands)))
      (setq project-switch-commands
            (append (delq any (copy-sequence project-switch-commands))
                    (list '(project-dired "Dired"))
                    (and any (list any)))))))

(defun iys--find-project-root (&optional directory)
  "解析当前缓冲区的项目根目录，与 `project.el` 一致；若无项目则使用当前目录。"
  (let* ((dir (or directory default-directory))
         (default-directory dir))
    (or (when-let* ((proj (project-current nil)))
          (project-root proj))
        dir)))

(defun iys/set-custom-root-as-default-directory ()
  "将当前 buffer 的 default-directory 设置为自定义项目根目录。"
  (interactive)
  (setq-local default-directory (iys--find-project-root)))

(add-hook 'find-file-hook #'iys/set-custom-root-as-default-directory)

(provide 'init-project)
