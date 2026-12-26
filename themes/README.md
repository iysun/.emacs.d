# themes

本目录是自维护主题。公共 face 表与 24 槽调色板集中在 `iys-theme-core.el`，其余
`*-theme.el` 只声明主题名并调用 `iys/define-theme`。

- 新增主题：在 `iys/theme-palettes` 加一条调色板，再建一个 7 行的 `NAME-theme.el` stub。
- `dank-emacs-theme.el` 例外：独立完整主题（Matugen/dank16），不走 core。
- 接入方式见 `user-lisp/init-ui.el` 的 `custom-theme-load-path`。

## 测试

调色板完整性检查在 `tests/test-themes.el`。
