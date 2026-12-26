;;; test-themes.el --- 主题调色板完整性测试 -*- lexical-binding: t; -*-

(require 'ert)
(require 'iys-theme-core)

(ert-deftest iys-test-theme-palettes-consistent ()
  (let* ((reference (mapcar #'car (cdr (assq 'nn-world iys/theme-palettes))))
         (names (mapcar #'car iys/theme-palettes)))
    (should (member 'nn-world names))
    (should (= (length names) 13))
    (dolist (name names)
      (let ((keys (mapcar #'car (cdr (assq name iys/theme-palettes)))))
        (should (equal keys reference))))))

(provide 'test-themes)
;;; test-themes.el ends here
