;;; test-gix-blame.el --- gix-blame 纯函数测试 -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'init-gix-blame)

(ert-deftest iys-test-gix-blame-format-time ()
  (cl-letf (((symbol-function 'float-time) (lambda (&optional _time) 1000000.0)))
    (should (equal (iys/gix-blame--format-time 999980) "now"))
    (should (equal (iys/gix-blame--format-time 999880) "2m"))
    (should (equal (iys/gix-blame--format-time 992800) "2h"))
    (should (equal (iys/gix-blame--format-time 827200) "2d"))
    (should (equal (iys/gix-blame--format-time 0) ""))))

(ert-deftest iys-test-gix-blame-annotation ()
  (cl-letf (((symbol-function 'float-time) (lambda (&optional _time) 1000000.0)))
    (let ((text (iys/gix-blame--annotation
                 '((short . "abc1234")
                   (author . "Alice")
                   (time . 999880)
                   (summary . "fix something")))))
      (should (stringp text))
      (should (string-match-p "abc1234" text))
      (should (string-match-p "Alice" text))
      (should (string-match-p "fix something" text))
      (should (eq (get-text-property 0 'face text) 'iys/gix-blame-hash))
      (should (get-text-property 0 'help-echo text)))))

(provide 'test-gix-blame)
;;; test-gix-blame.el ends here
