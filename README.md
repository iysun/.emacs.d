# .emacs.d

个人 Emacs 配置（Emacs Lisp），模块化；Windows 与 Linux 都在用，macOS 分支未经验证。
以 evil 为核心，补全用内置 `icomplete-vertical-mode`（配 orderless/marginalia/cape），再配 lspmux（Emacs 侧 `lspmux-client` + 异步补全菜单）、内置 VC、自维护主题等。

## 结构

- 顶层 **`init.el`**：声明包列表（`use-package … :ensure t :defer t`）+ `require` 各模块。
- **`user-lisp/`**：功能模块（含 `gix`/`evil-plugins`/`gcmh`/`mode-line`/`tab-line`/`eshell-prompt`/
  `eshell-syntax-highlighting` 子目录），由 Emacs 31 的 **user-lisp 机制**在启动时自动加入
  load-path、按需字节编译、生成 autoload；`init.el` 直接 `require` 即可。
- **`user-lisp/gix/`**：gix status/blame/vc-dir 与原生 VC 胶水层（依赖 `vendor/editor-toolkit` 的
  Rust 动态模块）；**`themes/`** 自维护主题（core 调色板 + stub）；**`tests/`** ERT 单元测试。
- **`user-lisp/evil-plugins/`**：evil 插件合集——`evil-surround`/`evil-commentary`/`evil-visualstar`
  已**内联**（不再从 elpa 安装），连同 `evil-config`/`evil-keymaps`/`mc-evil`/`ime` 等自维护模块；
  `user-lisp/gcmh/` 同理内联了 `gcmh`。
- **`user-lisp/eshell-syntax-highlighting/`**：vendored 的 eshell 语法高亮，带 `executable-find`
  缓存补丁；不再从 ELPA 安装。
- **`vendor/editor-toolkit`**：Rust 增强 monorepo（git submodule：lspmux、gix-diff、iys-hover-ui），
  同时维护全部 Emacs 胶水 Lisp（`emacs/lspmux-client.el`、`lspmux-async.el`、`iys-gix-diff.el`、
  `iys-hover-ui.el`）。克隆要带 `--recurse-submodules`，再 `make -C vendor/editor-toolkit`。

```sh
git clone --recurse-submodules https://github.com/iysun/.emacs.d.git ~/.emacs.d
make -C ~/.emacs.d/vendor/editor-toolkit
emacs                 # 启动
```

已有克隆补 submodule：`git submodule update --init --recursive`。钉新版本：lspmux 推送到 `main` 后，
`git submodule update --remote vendor/editor-toolkit`，再 `make -C vendor/editor-toolkit`。

## 常用命令

| 命令 | 作用 |
|------|------|
| `python scripts/bench-startup.py` | 测本机 init 阶段耗时（详见基准文档） |
| `emacs --batch --init-directory "$PWD" -l tests/run-tests.el` | 跑 ERT 单元测试 |
| `M-x iys/check-external-programs` | 检查 PATH 上的第三方程序（不自动跑；见 [docs/notes/external-programs.md](docs/notes/external-programs.md)） |

## 文档

- **[AGENTS.md](AGENTS.md)** — AI 协作规范、构建/运行/开发流程的**单一事实源**，先读这个。
- **[.agent/](.agent/)** — 与 agent 无关的通用流程文档（`run.md` 批处理验证、`test.md` ERT、`bench.md` 测速）。
- **[docs/startup-benchmark.md](docs/startup-benchmark.md)** — 多机启动速度基准记录与测法。
- **[docs/notes.md](docs/notes.md)** — 配置笔记索引（启动调优、字节编译、安装等）。
