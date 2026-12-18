# gix-diff

给 Emacs 做 git gutter / status / blame 的小型动态模块：Rust 侧用
[gix](https://github.com/GitoxideLabs/gitoxide) 读取 index/HEAD 与对象库，再用
[similar](https://github.com/mitsuhiko/similar) 算行级 diff；`gix-diff-ui.el` 用 overlay +
fringe 位图（GUI）/ margin 字符（`-nw`）画 gutter 标记。

各平台的动态模块产物（`gix-diff.dll` / `gix-diff.so`）本地编译、不入库（见下文）。
升级 Emacs 或换平台后需重编（改 `src/lib.rs` 同样要重编）：模块绑定当前 Emacs 的 module ABI。

## 文件

| 文件 | 说明 |
| --- | --- |
| `src/lib.rs` | 模块入口，导出 `gix-diff-{hunks,blame,status}-async`、`gix-diff-hunks-range`、`gix-diff-release-diff`，另有 `gix-diff-poll` / `gix-diff-cancel` 管理后台请求；hunks 结果缓存在 Rust 侧 |
| `Cargo.toml` / `Cargo.lock` | 依赖 `emacs 0.23`、`gix 0.91`（features `revision/index/sha1/blame/status`）、`similar 3.3` |
| `gix-diff-ui.el` | `gix-diff-mode`（gutter fringe/margin 渲染、idle 去抖）；blame/status 的 Elisp 分别在 `user-lisp/init-gix-{blame,status}.el` |
| `gix-diff.dll` | Windows 本地编译产物（不入库）；**文件名必须与 feature `gix-diff` 同名** |
| `gix-diff.so` | Linux 本地编译产物（不入库）；**文件名必须与 feature `gix-diff` 同名** |
| `target/` | cargo 构建目录（已 gitignore） |

## 编译（Windows / MSYS2 UCRT64）

需要 Rust 的 `x86_64-pc-windows-gnu` target 和 MSYS2 的 `ucrt64\bin`（提供 `x86_64-w64-mingw32-gcc.exe`）：

```powershell
$msys = "$(scoop prefix msys2)\current\ucrt64\bin"   # 本机 2026-12 的 current 缺 gcc，可用同目录下 2026-09-27\ucrt64\bin
$env:PATH = "$msys;$env:PATH"
$env:CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER = 'x86_64-w64-mingw32-gcc.exe'
cargo build --release --target x86_64-pc-windows-gnu
Copy-Item target\x86_64-pc-windows-gnu\release\gix_diff.dll gix-diff.dll -Force
```

crates.io 直连不稳时先设 `HTTP_PROXY`/`HTTPS_PROXY=http://127.0.0.1:7897`。

可选用 `strip.exe` 去符号表减小体积，但之后必须重新用 Emacs `(require 'gix-diff)` 验证能加载。

## 编译（Linux）

在仓库的 `vendor/gix-diff` 目录执行：

```sh
cargo build --release
cp target/release/libgix_diff.so gix-diff.so
```

`gix-diff.so` 已 gitignore，每台 Linux 机器各编一份；升级 Emacs 后需重编并重新用
`(require 'gix-diff)` 验证能加载。crates.io 直连不稳时设 `HTTP_PROXY`/`HTTPS_PROXY`。

## 行为与限制

- `REV=nil` 对比 index（`gix-diff-revision` 可设为 `"HEAD"` 等修订）；blob 与 buffer 文本都先把 CRLF 归一为 LF 再 diff，不受 `core.autocrlf` 影响。
- 只读 index/对象库，不起 git 进程；10000 行约 2.4ms/次（含 Elisp 传参与 JSON 解析），git CLI 对照约 62ms/次。
- 只导出异步接口：`gix-diff-{hunks,blame,status}-async` 把任务放到独立 OS 线程（`std::thread`），立即返回请求 id，由 `gix-diff-poll` 返回 `"0"`（进行中）/`"1"+结果`/`"2"+错误`，`gix-diff-cancel` 丢弃结果。Elisp 侧 `init-gix-diff.el` 的 `iys/gix-diff--call-async` 用定时器轮询并回调。
- `gix-diff-mode` 的刷新在 worker 线程计算，主线程只渲染 overlay；`after-change-functions` + 0.25s idle timer 去抖，新请求会取消旧请求。只保留 gutter（hunks）、blame、status 三个能力，log/graph/hunk 预览已移除。
- hunks 结果留在 Rust 侧缓存，`gix-diff-hunks-async` 只返回 hunk-set id；`gix-diff-hunks-range` 按当前窗口可见行范围返回每行 `i`/`d`/`c`/空格，Elisp 只给可见行建 overlay，并在滚动/窗口大小变化时重查；旧 hunk-set 由 `gix-diff-release-diff` 释放。
- `gix-diff-marker-width` 控制 GUI fringe 标记宽度（默认 3px，纯前景竖条；TTY margin 仍用字符）。
- 未跟踪 / 非仓库文件会让模块抛 `rust-error`，包装捕获后只清空 overlay（`gix-diff--last-error` 留错误文本）。
- 未处理重命名；删除在文件末尾时标记钉在最后一行。
- 与 diff-hl 一样，overlay 数量很大时渲染成本仍在 Emacs redisplay 侧。
- `gix-diff-blame` 走 gix blame；shallow 仓库按 `.git/shallow` 边界截断历史，避免回溯到缺失的父提交。

## 接入

`user-lisp/init-gix-diff.el` 在本目录存在当前平台的模块（`gix-diff.dll` / `gix-diff.so`）时把目录加入 `load-path` 并注册 `gix-diff-mode`，`find-file-hook`
只对位于 git 仓库（`locate-dominating-file … ".git"`）内的本地文件启用；手动开关：`M-x gix-diff-mode` / `(gix-diff-mode -1)`。
