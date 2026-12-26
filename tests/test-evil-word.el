;;; test-evil-word.el --- evil 词运动/搜索正则测试 -*- lexical-binding: t; -*-

(require 'ert)
(require 'evil-config)

(ert-deftest iys-test-evil-search-word-regex ()
  (should (equal (iys--evil-ex-search-word-regex "foo-bar") "\\<foo-bar\\>"))
  (should (equal (iys--evil-ex-search-word-regex "-foo-") "\\<foo\\>"))
  (should (equal (iys--evil-ex-search-word-regex "foo.bar") "\\<foo\\.bar\\>"))
  (should (equal (iys--evil-ex-search-word-regex "---") "---")))

(ert-deftest iys-test-evil-forward-whole-word ()
  (with-temp-buffer
    (insert "foo-bar baz_qux foo.bar")
    (goto-char (point-min))
    (iys--forward-whole-word 1)
    (should (= (point) 8))
    (iys--forward-whole-word 1)
    (should (= (point) 16))
    (iys--forward-whole-word 1)
    (should (= (point) 20))
    (iys--forward-whole-word -1)
    (should (= (point) 17))
    (iys--forward-whole-word -1)
    (should (= (point) 9))
    (iys--forward-whole-word -1)
    (should (= (point) 1))))

(provide 'test-evil-word)
;;; test-evil-word.el ends here
