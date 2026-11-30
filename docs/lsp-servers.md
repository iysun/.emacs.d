# LSP Servers

Eglot 使用的 LSP server 汇总。配置入口：`user-lisp/init-lsp.el`。
eglot **只连** `lspmux`；下面各语言服务器是 mux 按 languageId 拉起的上游，仍要在 PATH 上。

## lspmux（唯一入口）

- **源码**：本仓 submodule `vendor/lspmux`（`iysun/lspmux`）
- **安装**：`cargo install --path vendor/lspmux --bin lspmux`
- **验证**：`lspmux --help`
- **更新**：lspmux `main` 推送后 `git submodule update --remote vendor/lspmux`，再 `--force` 重装
- **触发**：`init-lsp.el` 里所有托管 mode
- **编辑器配置**：`initialize` 的 `initializationOptions.config` 按 toml 同一结构叠到默认表上。HTML 和各语言的一对一 argv 在内置表里。`iys/lspmux-config` 声明 java 用 jdtls，以及 shell 的 `shfmt`。jdtls 的 argv（含本机 JDK）在用户配置里（Windows `%APPDATA%\lspmux\config\config.toml`），Emacs 不再传同名 server。工作区 `lspmux.toml` 仍后盖过。常用片段见 `vendor/lspmux/README.md`。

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

## Java — jdtls

- **安装**：服务器跑在 JDK 25 上。把发行包的 `bin` 放进 PATH，入口是无扩展名的 `jdtls`（`#!/usr/bin/env python3`）。Windows 上 lspmux 读这行 shebang 再启动解释器；同目录的 `jdtls.bat` 末尾有 `pause`，不会用它。`--java-executable` 指向 JDK 25 的 argv 写在用户配置 `%APPDATA%\lspmux\config\config.toml`，不改项目用的 `java`。官方脚本按当前目录名把 `-data` 分开。不在 lspmux 内置表里。
- **验证**：`jdtls` 能被启动且对 `initialize` 返回结果
- **触发 mode**：`java-ts-mode`、`java-mode`

tags 仍然开着。没有 jdtls 时这一路会被跳过，补全和跳转退回 ctags。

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
