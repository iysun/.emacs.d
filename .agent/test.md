# ERT 单元测试

纯 Elisp 逻辑的批处理测试（不启动 GUI）。在仓库根执行：

```powershell
emacs --batch --init-directory "$PWD" -l tests/run-tests.el
```

- 运行器：`tests/run-tests.el`（加载 `early-init.el` 激活包与 `vendor/editor-toolkit/emacs`，
  通过 `.agent/load-path.el` 加入 `user-lisp/` 及各子目录到 load-path，自动加载所有 `tests/test-*.el`）。
- 覆盖：gix-status 解析/face、gix-blame 相对时间/annotation、evil 词运动与搜索正则、
  主题调色板完整性。
- 新增 `tests/test-xxx.el` 即可被运行器自动发现；测试纯函数优先，避免启动完整 Emacs。
