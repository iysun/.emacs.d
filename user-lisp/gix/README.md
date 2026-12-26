# gix 集成

本目录是 Gix diff/status/blame 与原生 VC 的胶水层，依赖 `vendor/editor-toolkit` 子模块里的
Rust 动态模块 `gix-diff`。模块不存在时 `iys/gix-diff--available-p` 返回 nil，所有功能自动关闭。

| 文件 | 职责 |
|---|---|
| `init-gix-status.el` | 只读 status 数据层：异步 `gix-diff-status-async` + 缓存，供 dired / marginalia / vc-dir 使用 |
| `init-gix-blame.el` | 双 buffer 整文件 blame：左侧 `*gix-blame: FILE*`，右侧源文件可编辑并同步滚动 |
| `init-vc-dir.el` | 原生 `vc-dir` 增强：overlay 展示标记与 XY 码，`s`/`S` 暂存/取消暂存 |
| `init-gix-vc.el` | gix 视图到原生 VC 的桥：diff/log/annotate/show-commit/find-file-at-rev |

这些文件由 Emacs 31 user-lisp 机制自动加入 load-path 并编译，`init.el` 按模块名 `require`。

## 测试

```sh
emacs --batch --init-directory "$PWD" -l tests/run-tests.el
```

测试覆盖纯解析/格式化逻辑（ERT），不启动 GUI。
