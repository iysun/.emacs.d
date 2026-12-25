# LSP servers

`lspmux` 拉起的上游语言服务器汇总。配置入口：`user-lisp/init-lsp.el`。

Emacs 侧是 lspmux 自带的 `lspmux-client`（`vendor/editor-toolkit/emacs/`，不依赖 eglot）：
每个项目根只连一个 `lspmux`，下面各上游由 mux 按 languageId 懒拉起，仍要在 PATH 上
（mux 按 argv 拉子进程，不负责安装）。

## lspmux（唯一入口）

- **源码**：本仓 submodule `vendor/editor-toolkit`（`iysun/editor-toolkit`）
- **安装**：`make -C vendor/editor-toolkit`
- **验证**：`lspmux --help`
- **更新**：lspmux `main` 推送后 `git submodule update --remote vendor/editor-toolkit`，再 `--force` 重装
- **触发**：`init-lsp.el` 的 `iys/lsp-modes`，每条 hook 上挂 `lspmux-client-ensure`
- **生命周期**：项目里打开第一个托管 buffer 时连；最后一个关掉后空闲 60 秒（`lspmux-client-autoshutdown-delay`）自动退出
- **行为**：`vendor/editor-toolkit/docs/design.md`。配置片段见 `vendor/editor-toolkit/README.md`。
- **本仓怎么接**：`iys/lspmux-config` 保持 `nil`。Emacs 只决定哪些 mode 连上 lspmux。`shfmt` 在内置表里。Java 仍连 lspmux；用不用 `jdtls` 由该机器的用户配置决定。没写 `[[language]] id = "java"` 时走 ctags。

## Go — gopls

- **安装**：`go install golang.org/x/tools/gopls@latest`
- **验证**：`gopls version`
- **触发 mode**：`go-ts-mode`

gopls 安装到 `$GOPATH/bin`（默认 `~/go/bin`），确保该目录在 `PATH` 中。

## Python — pyright

- **安装**：`pip install pyright`
- **升级**：`pip install -U pyright`
- **验证**：`pyright-langserver --version`
- **触发 mode**：`python-ts-mode`, `python-mode`

## JS / TS — typescript-language-server

- **安装**：`npm install -g typescript-language-server typescript`
- **升级**：`npm update -g typescript-language-server typescript`
- **验证**：`typescript-language-server --version`
- **触发 mode**：`js-ts-mode`, `typescript-ts-mode`, `tsx-ts-mode`

## Java

- **触发 mode**：`java-ts-mode`、`java-mode`。两条都连 lspmux，Emacs 不声明上游。
- **没有用户配置时**：不拉语言服务器，跳转、悬停、补全走 ctags。
- **要用 jdtls 的机器**：在用户配置里同时写 `[[language]] id = "java" servers = ["jdtls"]` 和 `[[server]]`。Linux 是 `~/.config/lspmux/config.toml`，Windows 是 `%AppData%\lspmux\config\config.toml`。argv 里的 `--java-executable` 指向跑语言服务器的 JDK。入口是无扩展名的 `jdtls`，不要用同目录带 `pause` 的 `jdtls.bat`。改完 `M-x lspmux-client-reconnect`。

## C / C++ — clangd

- **安装**：随 LLVM 安装
  - Windows：`winget install LLVM.LLVM` 或 `scoop install llvm`
  - macOS：`brew install llvm`
  - Linux：`apt install clangd` / `dnf install clang-tools-extra`
- **验证**：`clangd --version`
- **触发 mode**：`c-ts-mode`, `c++-ts-mode`

## 常用命令

| 命令 | 说明 |
|---|---|
| `C-M-i` | 补全（`iys/lsp-complete` → `lspmux-async-complete`；没有 lspmux 时 `completion-at-point`） |
| `gd` | 跳定义（`iys/lsp-definition`：有连接走 `lspmux-async-definition`，否则 xref） |
| `gD` | 类型定义 |
| `gR` / `M-?` | 查引用 |
| `gh` | 悬停文档（`iys/lsp-hover`，出在通知面板；再按一次落到普通窗口） |
| `M-s s` | 工作区符号（`iys/lsp-symbols` → 内置 `xref-find-apropos`，走 lspmux-client 的 xref 后端，结果进 `*xref*`） |
| `C-c l a` / `C-c l R` | code action / rename |
| `C-c l f` / `C-c l F` | 格式化 buffer / region（`SPC f` 同 `C-c l f`） |
| `C-c l n` / `C-c l p` / `C-c l l` | 诊断：下一个 / 上一个 / 列表（flymake） |
| `C-c l h` / `C-c l I` | 开关 document highlight / inlay hints |
| `SPC c` | 重建当前项目 tags 索引（`iys/lspmux-index`，默认不自动建） |
| `M-x lspmux-client-reconnect` | 重连（改了 `initializationOptions` 或用户配置后要重连） |
| `M-x lspmux-client-shutdown` | 断开所有项目连接（`autoshutdown` 之外的手动总开关） |
| `M-x lspmux-client-mode` | 给没托管在 `iys/lsp-modes` 里的 mode 手动开 |
| `M-x lspmux-client-events-buffer` | 看 jsonrpc 事件（默认 `:size 0`，是空的，见 [lsp-tuning.md](notes/lsp-tuning.md)） |
