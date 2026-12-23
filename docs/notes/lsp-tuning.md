# LSP 手感调优（lspmux-client，含几个静默失效的坑）

配置在 `user-lisp/init-lsp.el` 与 `user-lisp/init-format.el`。这里只记**为什么这么设**，以及踩过的坑。

## 客户端是谁

不用 eglot，也不用任何 ELPA 的 LSP 客户端：

- `lspmux-client.el`：连接（每项目根一个 `lspmux`）、文档同步、flymake 诊断、eldoc 签名、imenu、
  document highlight、inlay hints、格式化、code action、rename、xref 后端。
- `lspmux-async.el`：补全菜单、hover、定义/引用/类型定义跳转。只发 `lspmux/*` 通知，不等应答。

两份都直接 `load` 自 submodule（`vendor/editor-toolkit/emacs/`），与 Rust 端同一个提交，
所以升级 lspmux 时 Emacs 侧和二进制要一起动。接法见 [../lsp-servers.md](../lsp-servers.md)。

## ⚠ `treesit-enabled-modes` 必须用 `setopt`，`setq` 静默失效

**结论：凡是带 `:set` 处理器的 defcustom，一律用 `setopt`。**

Emacs 31 内置 `treesit-enabled-modes` 取代第三方 treesit-auto。但它的 defcustom 长这样
（`treesit.el:5856`）：

```elisp
(defcustom treesit-enabled-modes nil
  ...
  :set (lambda (sym val)
         (set-default sym val)
         (when (treesit-available-p)
           (dolist (m treesit-major-mode-remap-alist)
             (if (or (eq val t) (memq (cdr m) val))
                 (add-to-list 'major-mode-remap-alist m)
               ...)))))
```

**真正干活的是 `:set`**——它才是把 `treesit-major-mode-remap-alist` 灌进
`major-mode-remap-alist` 的那一步。`setq` 只改变量值、不触发 `:set`，于是一条 remap 都不生成。

实测（Emacs 31.0.91）：

| 写法 | `major-mode-remap-alist` 条数 |
|---|---|
| `(setq treesit-enabled-modes t)` | **0** |
| `(setopt treesit-enabled-modes t)` | 26 |

**连带后果**比表面严重：`init-lsp.el` 的 `lspmux-client-ensure` 全挂在 `*-ts-mode-hook` 上，
remap 没生成 → 打开 .go/.py 进的是原生 mode → **LSP 根本不会连上**。
而且从头到尾没有任何报错。

`setopt` 会自动 `require` treesit（`treesit-enabled-modes` 的 defcustom 带 autoload cookie），
不需要手动 require。

**为什么列白名单而不是写 `t`**：`t` 会 remap 全部 26 个 ts-mode，包括本机没装 grammar 的；
打开对应文件时 `treesit-auto-install-grammar`（默认 `'ask`）会拦下来问要不要现场编译 grammar。
显式列表等价于旧版逐语言 `treesit-ready-p` 把关：缺 grammar 的语言留在原生 mode，安静可预期。
Windows 上 grammar DLL 常因 ABI 不匹配加载失败，这一点尤其重要。
当前被排除的：`c` / `c-or-c++`（缺 c grammar）、`typescript`、`tsx`、`bash`、`csharp`、`cmake`。
装了新 grammar 记得往 `init-lsp.el` 的列表里加。

**教训**：`setq` 对带 `:set` 的 defcustom 永远不报错。判据：`C-h v` 看变量，文档末尾若有
"This variable has a custom `:set` function"，或去源码看 defcustom 有没有 `:set` / `:initialize`
——有就用 `setopt`。

## 不自动建符号索引

`lspmux-client-auto-index` 保持 `nil`：打开文件时不跑 ctags，已有缓存在保存时增量更新。
大仓库（尤其带 `node_modules`、Rust `target`）一开就全量索引会卡住首次打开。
要重建时手动 `SPC c`（`iys/lspmux-index`，发 `lspmux/index`）。

## 事件缓冲默认关

`lspmux-client-events-buffer-size` 设 `0`：jsonrpc 不保留事件内容，高频编辑时省下构造开销。
代价是 `M-x lspmux-client-events-buffer` 永远是空的。**要抓协议时**把它改大（如 `2000000`）、
重启 Emacs（或重连），抓完改回来。

## 超时与生命周期

都是客户端 defcustom 的默认值，本仓没改，改动只需 `setq`（都不是 `:set` 型）：

| 变量 | 默认 | 含义 |
|---|---|---|
| `lspmux-client-connect-timeout` | 15 | `initialize` 等待秒数 |
| `lspmux-client-request-timeout` | 3 | 同步请求超时 |
| `lspmux-client-format-timeout` | 10 | 格式化超时（比同步请求宽，大文件慢） |
| `lspmux-client-autoshutdown` / `-delay` | `t` / 60 | 最后一个 buffer 关掉后空闲多少秒断开项目连接 |

## 工作区配置

`lspmux-client-workspace-configuration` 随 `initialize` 发给上游，用来塞服务器专属的
`workspace/didChangeConfiguration`。本仓只放两条：

```elisp
'(:gopls (:staticcheck :json-false      ; 代价高，关掉；只留 unusedparams / shadow
          :analyses (:unusedparams t :shadow t)
          :usePlaceholders t
          :completeUnimported t)
  :implicitProjectConfiguration (:checkJs t))
```

`:checkJs` 只对**没有 jsconfig 的** JS 文件生效：typescript-language-server 默认 `checkJs` 为假，
未定义名字（如单独一行的标识符）不算诊断；打开后才会报 `Cannot find name`。

## 默认开着的服务端功能

`lspmux-client-enable-eldoc` / `-enable-flymake` / `-enable-imenu` / `-enable-document-highlight` /
`-enable-inlay-hints` 默认都开。document highlight 挂在 `eldoc-documentation-functions` 上，
跟着 eldoc 的 idle 节奏走；inlay hints 在每次改动后由 0.3s 的 idle 定时器刷新。
大文件上觉得卡，用 `C-c l h` / `C-c l I` 关掉对应的一项，或直接改这两个 defcustom。

## 其它

- `read-process-output-max` 设 4MB：减少大响应（如 gopls 的补全列表）的分批 I/O 次数。
- `xref-search-program 'ripgrep`：影响无 LSP 时 `xref-find-references` 的回退搜索。
- `completion-ignore-case t`：补全候选不区分大小写。
- 首次连接是**同步**的：`lspmux-client-ensure` 在打开文件时发 `initialize` 并等应答
  （超时 `lspmux-client-connect-timeout`）；上游服务器由 mux 自己懒启动，不阻塞这一步。
  连不上（比如 PATH 上没有 `lspmux`）时 mode 会被关掉，`gd` / `gh` 落到 xref / 文档兜底。

## 相关

- LSP 服务端的安装方式见 [../lsp-servers.md](../lsp-servers.md)。
- tree-sitter 模式路由在 `init-lsp.el` 顶部（Emacs ≤30 的 `major-mode-remap-alist` 兜底分支
  已随升级到 31 删除）。
- Emacs 31 升级涉及的其它配置改动见 [emacs-install-msys2.md](emacs-install-msys2.md)。
