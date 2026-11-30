# LSP Servers

Eglot 使用的 LSP server 汇总。配置入口：`user-lisp/init-lsp.el`。
eglot **只连** `lspmux`；下面各语言服务器是 mux 按 languageId 拉起的上游，仍要在 PATH 上。

## lspmux（唯一入口）

- **源码**：本仓 submodule `vendor/lspmux`（`iysun/lspmux`）
- **安装**：`cargo install --path vendor/lspmux --bin lspmux`
- **验证**：`lspmux --help`
- **更新**：lspmux `main` 推送后 `git submodule update --remote vendor/lspmux`，再 `--force` 重装
- **触发**：`init-lsp.el` 里所有托管 mode
- **行为**：`vendor/lspmux/docs/design.md`。配置片段见 `vendor/lspmux/README.md`。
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
- **要用 jdtls 的机器**：在用户配置里同时写 `[[language]] id = "java" servers = ["jdtls"]` 和 `[[server]]`。Linux 是 `~/.config/lspmux/config.toml`，Windows 是 `%AppData%\lspmux\config\config.toml`。argv 里的 `--java-executable` 指向跑语言服务器的 JDK。入口是无扩展名的 `jdtls`，不要用同目录带 `pause` 的 `jdtls.bat`。改完 `M-x eglot-reconnect`。

## C / C++ — clangd

- **安装**：随 LLVM 安装
  - Windows：`winget install LLVM.LLVM` 或 `scoop install llvm`
  - macOS：`brew install llvm`
  - Linux：`apt install clangd` / `dnf install clang-tools-extra`
- **验证**：`clangd --version`
- **触发 mode**：`c-ts-mode`, `c++-ts-mode`

## 常用 Eglot 命令

| 命令 | 说明 |
|---|---|
| `M-x eglot` | 手动启动 LSP |
| `M-x eglot-shutdown` | 关闭当前 LSP |
| `M-x eglot-reconnect` | 重连 LSP |
| `M-x consult-eglot-symbols` | 搜索工程符号 |
| `M-.` | 跳转定义（`lspmux/definition`，不是 eglot 的 xref） |
| `M-,` | 跳回 |
| `M-?` | 查找引用 |
