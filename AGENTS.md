# AGENTS.md
个人 Emacs 配置仓库（Emacs Lisp）。本文件是 **AI 协作的单一事实源**：项目规范、构建/运行/开发流程都写在这里。与具体 agent 无关的通用流程文档放在 `.agent/`。

> 平台：Windows（scoop 工具链，`emacs` / `make` / `git` 均在 PATH）。命令以 PowerShell 给出。
> **emacs 是在 msys2 UCRT64 环境里从上游源码自编的 Emacs 31**（msys2 由 scoop 装，
> 装在 `<scoop>\apps\msys2\current\ucrt64`），PATH 上是 scoop shim 指过去的；带 native-comp。
> 升级 = 回源码树 `git pull` 重编重装，**不是** `pacman -Syu`（那只升 msys2 的库）。
> ⚠ 别改用 pacman 装的 `mingw-w64-ucrt-x86_64-emacs`：MSYS2 自家的 `001-ucrt.patch` 破坏了
> stdout，那份的 `--batch` 没有任何控制台输出，本仓库靠读 batch 输出的流程
> （靠读 batch 输出判成败）会全部变成睁眼瞎。装法、坑、分步 install 见
> [docs/notes/emacs-install-msys2.md](docs/notes/emacs-install-msys2.md)。

## 这个项目是什么

一套模块化的 Emacs 配置（Emacs 31+）。功能模块放在 `user-lisp/` 下，由 Emacs 31 的
**user-lisp 机制**（`prepare-user-lisp`）在启动时自动接管：把 `user-lisp/` 及其子目录加入
`load-path`，对改动过的文件按需字节编译，并生成 autoload。因此 `init.el` 直接 `require`
即可，不再手动改 load-path，也没有 profile 分发。

启动链：`early-init.el` →（Emacs 处理 user-lisp）→ `init.el` → `require` 各 `init-xxx` 模块。

## Agent 命令文档（`.agent/`）

与具体 agent 无关的通用流程文档放 `.agent/`，任何 agent 都可直接读：

- [.agent/run.md](.agent/run.md) — 批处理加载冒烟验证。
- [.agent/bench.md](.agent/bench.md) — 测本机启动速度，追加到 `docs/startup-benchmark.md`。
- [.agent/check-comments-only.el](.agent/check-comments-only.el) — 校验「只改了注释、代码没动」（解析成 sexp 比对）。

## 目录结构

| 路径 | 作用 |
|------|------|
| `early-init.el` | GC 延迟、native-comp、**早期激活包**（`package-enable-at-startup nil` + `package-quickstart` + `(package-activate-all)`，须早于 user-lisp 自动编译；快照缺失时自动 `package-quickstart-refresh`）、init 期抑制重绘/回显、收窄编译告警、首装签名校验兜底；用绝对路径 `load` `user-lisp/init-windows` 与 `user-lisp/evil-plugins/ime` |
| `init.el` | 顶层启动：声明包列表（`use-package … :ensure t :defer t`）+ `require` 各模块 |
| `user-lisp/` | 功能模块目录，由 Emacs 31 user-lisp 机制自动加入 load-path 并字节编译/生成 autoload |
| `user-lisp/init-*.el` | 各功能模块（每个 `(provide 'init-xxx)`） |
| `user-lisp/init-windows.el` | Windows 专项、无其它调用方的设置（文件属性/管道调优、控制台+剪贴板编码、git 环境变量…），非 Windows 平台空操作。由 `early-init.el` 最早期绝对路径 `load`。新增纯 OS-only 代码都加进这一个文件；跨平台功能不放这里 |
| `user-lisp/evil-plugins/ime.el` | 跨平台输入法切换（`iys/switch-to-english-input-method`，Windows 用 im-select.exe / Linux·macOS 用 fcitx5-remote）。由 `early-init.el` 绝对路径 `load` |
| `user-lisp/init-mirrors.el` | **包源镜像的唯一定义处**（`init.el` require 它，换镜像只改这一个文件） |
| `user-lisp/init-bars.el` | **mode-line + tab-line** 的入口：两条 bar 共用的工具函数 + 字号/内边距统一设置（放一起改才不会顾此失彼）。本体 `require` 自 `user-lisp/mode-line`、`user-lisp/tab-line`。须在 `init-ui` 之后加载，复用其字体选择结果 |
| `user-lisp/mode-line/init-mode-line.el` | mode-line 实现本体，`(provide 'init-mode-line)`，由 `init-bars.el` `require`。用 `iys/ui-mode-line-format` 显示 Evil 状态、buffer、行列、project、VC、flymake |
| `user-lisp/tab-line/init-tab-line.el` | tab-line 实现本体，`(provide 'init-tab-line)`。⚠ 特意不叫 `tab-line.el`：user-lisp 会把子目录**前置**到 load-path，叫 `tab-line.el` 会盖住内置库。整条 bar 用正文底色，选中标签底边一条 accent 线；不装 centaur-tabs 本身（启动约 2.2s） |
| `user-lisp/eshell-prompt/init-eshell-prompt.el` | eshell 提示符实现本体，由 `init-term.el` `require` |
| `user-lisp/eshell-syntax-highlighting/` | **vendored** 的 `eshell-syntax-highlighting`（GPLv3，上游 20241222.2030），本地补丁给 `executable-find` 加缓存；由 `init-term.el` 的 `eshell-mode-hook` 加载。见其 `README.md` |
| `user-lisp/lsp-symbols/init-lsp-symbols.el` | LSP `workspace/symbol` 搜索：`iys/lsp-symbols` 绑在 `M-s s`，走内置 `xref-find-apropos`（lspmux-client 的 xref 后端发请求，结果进 `*xref*`）；没有 xref 后端时报错提示 |
| `user-lisp/init-term.el` | 终端：eshell 全套（语法高亮用 vendored 的 `eshell-syntax-highlighting`，缓存 `executable-find`）+ ghostel（libghostty 终端，`C-c t` = `ghostel`、`C-x p t` = `ghostel-project`，shell 在 Windows 下为 `pwsh`，其余平台沿用 `$SHELL`）。⚠ Windows 走 ConPTY，原生模块与 `conpty.dll`/`OpenConsole.exe` 放 `var/ghostel/`（留包目录会被 MELPA 升级整目录替换删掉）；eshell 可视命令与 comint 输出解析也接 ghostel（`eshell-load-hook` / `comint-mode-hook` 上挂 mode，另有 `eshell/v` 内置命令）；evil 状态定为 `emacs`（insert/normal 键位会抢 C-a/C-e/C-k/C-u/C-p/C-n 和 ESC），semi-char 下这些键直通 shell，copy/line 模式各用自己键位，buffer 内关行号；`C-:` = `iys/ghostel-run`（当前目录新开 ghostel 跑命令，命令结束仍留在同一终端） |
| `user-lisp/init-dired.el` | dired 设置与 Git 状态标注：`dired-after-readin-hook` 给文件名加 `iys/gix-status` 前缀与 face，状态缓存见 `init-gix-status.el` |
| `user-lisp/init-gix-blame.el` | 双 buffer 整文件 blame：`iys/gix-blame` / `iys/gix-blame-mode` 打开左侧 `*gix-blame: FILE*`（每行 hash/作者/相对时间/摘要，`iys/gix-blame-width` 控制窗口宽度）并保持右侧源文件可编辑；两窗口按行同步滚动/光标（`window-scroll-functions` + `post-command-hook`）；保存/空闲防抖后 worker 线程重算（旧请求取消/结果按 tick 丢弃）；含未提交行归因（`0000000`）。blame buffer 内 `RET/i` 看原生 VC commit log、`d/=` vc-diff、`l` 文件 log、`a/b` vc-annotate、`f` 该版本文件、`g` 刷新、`q` 关闭；源 buffer 用 `iys/gix-blame-vc-{diff,log,annotate,file-at-rev}` / `iys/gix-blame-show-commit`（未绑文件区快捷键） |
| `user-lisp/init-gix-status.el` | **只读 status 数据层**：worker 线程异步取 `gix-diff-status-async`、`gix-diff-poll` 回调更新解析/缓存（`iys/gix-status-cache-ttl`，stale-while-revalidate）、`iys/gix-status-invalidate`；`iys/gix-status-update-hook` 通知 dired/vc-dir 重绘，marginalia `file` 注解集成。不再提供自定义 status buffer；交互式状态/暂存/提交统一用原生 `vc-dir`（`C-x v d` / `iys/gix-vc-dir`） |
| `user-lisp/init-vc-dir.el` | 原生 `vc-dir` 增强：`vc-dir-auto-hide-up-to-date t`、`vc-dir-allow-mass-mark-changes t`、`vc-dir-mode-hook` 关行号/`truncate-lines`/`hl-line-mode`。展示层全用 overlay，不改 buffer 文本与 ewoc：标记行整行底色、左侧固定列显示 `✓`（显式标记）/`›`（随目录隐式选中）+ gix status 的 `XY` 码（advice `vc-dir-update`、`vc-dir-refresh-hook` 与标记命令后重算）；`header-line` 显示 `Marked: N [状态] 前 4 个文件`。`iys/vc-dir-stage` / `iys/vc-dir-unstage` 对标记项或当前项执行 `git add` / `git reset -q` 后刷新并清 gix 缓存。evil-vc 中 `s` 暂存、`S` 取消暂存、`l` 文件 log，原 `vc-dir-search` 移到 `M-s s` |
| `user-lisp/init-gix-vc.el` | gix 视图到原生 VC 的桥：`iys/gix-vc-diff-commit`、`iys/gix-vc-file-diff`、`iys/gix-vc-log`、`iys/gix-vc-show-commit`（原生 log buffer 显示单 commit）、`iys/gix-vc-find-file-at-rev`（不落盘备份）、`iys/gix-vc-annotate`、`iys/gix-vc-dir` |
| `user-lisp/evil-plugins/` | evil 相关插件合集：**内联**的 `evil-surround` / `evil-commentary`(+integration) / `evil-visualstar`（GPLv3），以及本仓库的 `evil-config.el` / `evil-keymaps.el` / `evil-vc.el` / `evil-dired.el` / `evil-ibuffer.el` / `evil-extra.el` / `mc-evil.el` / `ime.el`。见其 `README.md` |
| `user-lisp/gcmh/gcmh.el` | **内联**的 `gcmh`（GC 调优，GPLv3），由 `init-base.el` `require`。见其 `README.md` |
| `themes/` | 本仓库自维护的主题，由 `custom-theme-load-path` 接入（`user-lisp/init-ui.el`），新增主题放进去即可被 `iys/switch-emacs-theme` 自动发现。core 管的 13 个：`nn-world`（借自 zdn/.emacs.d，GPLv3，**模板**）、`catppuccin`/`crafters`/`gits`/`matrix`，深色 `gruvbox-dark`/`nord`/`dracula`/`monokai-pro`，浅色 `gruvbox-light`/`catppuccin-latte`/`solarized-light`/`one-light`。**face 表与调色板只在 `themes/iys-theme-core.el` 里维护**，每个 `*-theme.el` 只做声明；新增主题 = 在 `iys/theme-palettes` 加一条 + 建 stub，不再复制 500 行。例外：`dank-emacs` 是独立完整主题（Matugen/dank16），不走 core。Emacs 自带的 `modus-vivendi`/`modus-operandi` 等也在候选里 |
| （迁出）字体 | vendor 字体与安装脚本已迁到 dotfiles 仓库（`iysun/dotfiles` 的 `fonts/` 与 `scripts/install-fonts.py`），本仓库不再跟踪字体文件。见 [docs/notes/vendored-fonts.md](docs/notes/vendored-fonts.md) |
| `custom.el` | Customize 自动生成，**已 gitignore，勿手改** |
| `elpa/` | 第三方包，**已 gitignore，勿编辑/勿提交** |
| `var/` `etc/` | no-littering 收编的运行期文件，**已 gitignore，勿手改** |
| `docs/` | 配置笔记，`docs/notes.md` 是索引，正文在 `docs/notes/*.md` |
| `README.md` | 简洁项目介绍 + 文档入口（规范/流程仍以本文件为准） |
| `docs/startup-benchmark.md` | 多机启动速度基准记录 + 测法 |
| `scripts/bench-startup.py` | 跨平台测速脚本：采集机器信息 + 真实 GUI 启动耗时，输出/追加基准块 |
| `scripts/make-shortcuts.py` | Windows：在开始菜单建 Emacs 快捷方式（指向 `runemacs.exe`）。需 `pip install pywin32` |
| `user-lisp/init-externals.el` | 本配置依赖的外部程序清单（`iys/external-programs`）+ 手动检测 `iys/check-external-programs`。**不在启动时自动检查** |
| `vendor/editor-toolkit/gix-diff` | vendored Rust 动态模块（gix + similar，`src/lib.rs`、`gix-diff-ui.el`，产物 `gix-diff.<suffix>` 各平台本地编译且已 gitignore，编译/用法见其 `README.md`）。只导出必要的 `gix-diff-{hunks,blame,status}-async` + `poll`/`cancel`（`std::thread` 后台线程，Elisp 由 `iys/gix-diff--call-async` 定时轮询）：gutter `iys-gix-diff.el` 按需开 `gix-diff-mode`（GUI fringe / TTY margin，fringe 宽度 `gix-diff-marker-width` 默认 3px），基线是 index（可设 `gix-diff-revision`），0.25s idle 去抖；hunks 缓存在 Rust 侧，按窗口可见行范围查询，只给可见行建 overlay，滚动/改窗口大小时重查；blame 对 shallow 仓库截断；status 供 `init-gix-status` / dired / marginalia / vc-dir 使用。升级 Emacs 或换平台需重编动态模块 |
| `vendor/editor-toolkit` | **git submodule**（`iysun/editor-toolkit`，跟 `main`）。Emacs 侧 `lspmux-client.el` / `lspmux-async.el` 与 Rust 端同源，`init-lsp.el` 直接从这份 submodule `load`；内置 `eglot` 只在找不到 `lspmux` 时作回退。不放 `user-lisp/`，避免 Rust 树被字节编译。异步菜单是仓里的 `emacs/lspmux-async.el`，由 `init-lsp.el` 从这份 submodule 加载。新机器 `git clone --recurse-submodules`，再 `make -C vendor/editor-toolkit`。日常开发仍在 `~/work/projects/lspmux`，推送后在本仓 `git submodule update --remote vendor/editor-toolkit` 再装一遍 |
| `vendor/editor-toolkit/iys-hover-ui` | Rust 轻量悬浮面板（winit + softbuffer 软件缓冲 + tiny-skia 矢量绘制 + fontdue/fontdb 文字，跨 Windows/Linux；无边框、不抢焦点；Windows 下用 `SetParent` + `WS_CHILD` 把面板嵌为当前 Emacs frame 的真子窗口，面板按 frame 客户区相对坐标定位与裁剪，`WM_MOUSEACTIVATE` 返回 `MA_NOACTIVATE` 防抢焦；Linux X11 用 `XReparentWindow` 嵌入；Wayland/无父窗口/嵌入失败时回退为 owner 设为 Emacs frame HWND 的顶层浮窗，回退时 Linux 保持 AlwaysOnTop；Emacs 失焦时通过 `after-focus-change-function` 自动收起）：单进程管理 `iys-hover-ui`（hover）和 `iys-hover-ui-completions`（lspmux 补全列表）两个独立窗。Elisp 侧 `iys-hover-ui.el` 通过 advice 接管 `lspmux-async--show-hover` / `--popup` / `--dismiss` / `--show-doc`；配色（palette）和字体/字号从当前 Emacs frame / Corfu faces 读取（`corfu-default`/`corfu-current`/`corfu-border`/`corfu-annotations`/`corfu-deprecated`、`completions-common-part`，缺失回退 dank-emacs），不写死。`gh` 悬浮 hover（不操作则下一条命令自动隐藏；卡片已显示时再按 `gh` 或 Evil normal `gy` = `iys/hover-ui-copy` 复制当前文档到 kill-ring/剪贴板，面板不先关；点“复制”按钮等价）；补全列表对齐 Corfu/Company：方角 1px 边框、整行 `corfu-current` 高亮（#4f378b/#d7c6ff）、同字号 annotation、deprecated 删除线、按列宽动态宽度（无圆点/无滚动条）；默认 10 行、预选首项、不循环，M-n/M-p/翻页 10 行，点击候选行经 `pick` 事件接受。仅图形界面且 `target/release` 下二进制存在时启用，否则回退 `message`/原 posframe。重建：`make -C vendor/editor-toolkit hover-ui`（Linux 产物无 `.exe`）。Windows 下窗口过程拦截 `WM_MOUSEACTIVATE` 返回 `MA_NOACTIVATE`，避免点击按钮/候选行抢走 Emacs 焦点。hover 是极简无标题卡片：发送前清洗 Markdown（去围栏/横线/链接 URL/反引号）为纯文本、按单词换行，底部仅文字式“复制/关闭 (Esc)”；暂不含 signatureHelp/右侧文档面板） |

当前启用的模块（见 `init.el` 末尾）：`init-base` `init-externals` `init-ui` `init-bars` `init-window`
`init-completion` `init-dired` `init-git` `init-gix-vc` `init-gix-blame` `init-gix-status` `init-vc-dir` `init-term` `init-project` `init-keymaps`
`init-lsp`（lspmux 在 PATH 可用时各 mode 挂 `lspmux-client-ensure`，客户端 load 自 `vendor/editor-toolkit`；找不到 `lspmux` 时退回内置 `eglot`，只给能猜到且可执行服务器的 mode 挂 `eglot-ensure`） `init-format` `init-navigation` `init-isearch-pinyin`（isearch 里拼音首字母搜中文，只走 `C-s`/`C-r`，用 `pinyinlib`），以及 `user-lisp/evil-plugins/` 下的
`evil-config` `evil-keymaps` `evil-vc` `evil-dired` `evil-ibuffer` `evil-extra` `mc-evil`（`ime` 由 `early-init.el` 加载）。
`iys-gix-diff`、`iys-hover-ui` 的源码维护在 submodule 的 `emacs/`，`init.el` 把该目录加入 `load-path` 后直接 `require`。
其中 **`evil-config` 由 `init.el` 在 `after-init-hook`（depth -99）才 `require`**，让 evil 的加载
不计入 `emacs-init-time`；故 `evil-keymaps`/`init-completion` 取 `evil-define-key` 宏改用
`eval-when-compile`。
**分词口径**（`evil-config.el`）：`w`/`b`/`e` 与 `iw`/`aw` 按 **Vim 词**
（`_` 算词内，不切 camelCase，标点串自成一段），再把两侧都是词字符的 `-`
并进同一个词。故 `fooBar`/`foo_bar`/`foo-bar`/`foo-bar-baz` 各算一个；
`foo.bar`、`-foo`、`foo-`、`--flag` 仍切开。实现为把 `forward-evil-word` alias 成该运动，
`forward-thing 'evil-word` 与 `iw/aw` 的 thingatpt bounds 都走它。
`i SPC w` / `a SPC w` 按 **subword**（camelCase 边界）；`W`/`iW`/`aW` 仍是空白分隔大词。
Emacs 的 `M-f`/`M-b`/`M-d` 走 `global-subword-mode`；evil 用 `forward-word-strictly`，避开它。
`*`/`#` 也按整词：evil-search 模块会把 `*` 从 `evil-search-word-forward` 改绑到
`evil-ex-search-word-forward`，后者取词用 Emacs `word`（不含 `-`/`_`），故本仓库重绑为自建的
`iys/evil-ex-search-word-{forward,backward}`——取词走 `evil-word`、搜索仍走 evil-ex（`gn`/`cgn` 可用）。
⚠ 首尾的 `-` 会被去掉（如 `-foo` 搜 `foo`、`--flag` 搜 `flag`），因为 `\<`/`\>` 是基于语法表
的词边界、不含 `-`。`g*`/`g#` 已显式解绑（无边界版用不上；visual 态的 `*`/`#` 由 evil-visualstar 提供）。
⚠ 自定义 forward-op 必须返回
「未移动数」（0=成功），否则 `evil-forward-nearest` 的 `(zerop ...)` 会报 wrong-type-argument。

`init-format`（`SPC f` = `iys/format-buffer` → `lspmux-client-format-buffer`，没有 lspmux 连接时若在 Eglot 托管下改走 `eglot-format-buffer`；shell 等无 LSP 的语言由 mux 跑 `format` argv，已卸 apheleia）。定义跳转在 `lspmux-async-mode` 里走 `gd`，发 `lspmux/definition`，不走会在主线程上等待的 xref。多条位置用 `completing-read`，不是 `*xref*`。声明了服务器的语言只走上游，其余语言只走 ctags，citre 已卸。
打开文件不自动跑 ctags（`lspmux-client-auto-index` 为 nil，已有缓存在保存时增量更新）；要重建用 `SPC c` = `iys/lspmux-index`。
`gh` 有 lspmux 连接时是 `iys/lsp-hover` → `lspmux-async-hover`（等 `lspmux/hoverResult`）；图形界面且 Rust helper 存在时经 `iys-hover-ui` 的 advice 在字符旁弹出独立浮窗（无 GUI 时回退 `message`）；补全列表（`lspmux-async-complete` 等触发）同样经该 helper 在独立浮窗渲染，UI/交互对齐 Corfu/Company（整行当前项、10 行、未移动时只高亮预选首项、M-n/M-p、不循环、翻页 10 行，点击候选行即接受；预选首项不写 `lspmux-async--index`，未用 C-n/C-p 选过时 RET 仍换行、TAB 直接接受首项）。没有服务器时是 `iys/doc-at-point`（`init-base.el`）：首次用内置 `eldoc` 弹文档，窗口已开时再按一次跳进去。`gd` 同样：有服务器走 lspmux，否则 xref。`repeat-mode` 已启用，`M-.` 绑定 `repeat` 重复上一条命令。
`lspmux` 的行为在 submodule 的 `docs/design.md`，配置片段在它的 `README.md`。本仓只记 Emacs 怎么接：`init-lsp.el` load submodule 里的 `emacs/lspmux-client.el` 连 PATH 上的 `lspmux`（Rust 端由 `make -C vendor/editor-toolkit` 装）。没有 `lspmux`（如没装 Rust、没跑 make）时 `iys/lspmux-available-p` 为 nil：不再挂 `lspmux-client-ensure`，改挂 `eglot-ensure`（仅当 Eglot 猜到的服务器程序实际可执行）；补全 C-M-i 走 `completion-at-point`，行内预览纳入 `eglot-completion-at-point`，`auto` 补全风格降级为 `manual`；`gd`/`gh` 仍走 `iys/lsp-definition` / `iys/lsp-hover` 的 xref/eldoc 分支。gix-diff 的动态模块不存在时 `iys/gix-diff--available-p` 本来就返回 nil，gutter/blame/status 全部自动关闭。`iys/lspmux-config` 保持 `nil`，不叠语言表。`shfmt` 在 lspmux 内置表里。某台机器要不要 `jdtls`、JDK 路径是什么，写那台机器的用户配置（`[[language]]` 和 `[[server]]` 一起写）。Emacs 不声明 `servers = ["jdtls"]`，否则没装的机器会关掉 Java 的 ctags。
`C-c c` / `C-c C-c` = `iys/compile`（`init-completion.el`）：全选预填的 `compile-command`，直接输入即替换；minibuffer 是本仓唯一的补全界面 `icomplete-vertical-mode`（`after-init-hook` 开，配 `orderless`/`marginalia`/`cape`），`TAB` 改为 `icomplete-force-complete`（插入当前候选，C-n/C-p 换候选后再 TAB），`RET` 保持内置 `minibuffer-completion-exit`，`C-RET`/`C-j` 接受当前候选并退出，输入时另有 `completion-preview` 行内预览。没有 consult/vertico。

## 本机第三方程序

Emacs 会调用 PATH 上的 git / rg / fd / ctags / 一串语言服务器 / 输入法工具等；缺了往往静默降级。
权威清单是 `iys/external-programs`（`user-lisp/init-externals.el`），给人看的表在
[docs/notes/external-programs.md](docs/notes/external-programs.md)。

**不要在启动时自动检查**（会拖慢、也会在缺可选工具时刷警告）。换机器或功能突然没了：

```
M-x iys/check-external-programs
```

`C-u` 只列出缺失项。改清单时 Elisp 与那篇笔记一起改。

## 构建 / 编译 = user-lisp 自动处理

Emacs 31 的 user-lisp 机制在启动时会：

1. 把 `user-lisp/` 及其子目录加入 `load-path`；
2. 对新增/改动过的 `.el` **按需字节编译**（生成 `.elc`，native-comp 可用时异步再编译），
   首次或改文件后有一次编译开销；
3. 生成 `user-lisp/.user-lisp-autoloads.el` 并加载。

这些产物都已 gitignore。**没有独立的构建步骤**——直接启动 `emacs` 即可。
若怀疑某个 `.elc` 陈旧/损坏（交互会话 `load-prefer-newer` 为 nil 会优先用它），删掉对应
`.elc`（或 `M-x prepare-user-lisp` 带前缀强制重建），下次启动会按需重编。

> ⚠ 两个**必须在 `early-init.el` 里设好、别改回去**的开关：
> - **包必须在 `early-init` 里激活完成**（`package-enable-at-startup nil` + `package-quickstart t`
>   + `(package-activate-all)`）：user-lisp 的自动字节编译发生在 init **之前**，若那时包还没激活
>   （evil/gcmh… 不在 load-path），编译会失败并把错误刷进 `*Compile-Log*`。
>   - 用 `package-quickstart`（快照 `var/package-quickstart.el`）把「激活所有包」预计算成一份文件，
>     快照缺失时 early-init 会先 `package-quickstart-refresh` 生成一次（实测启动 ~−0.3s）。
>   - ⚠ 走 quickstart 时 `package--initialized` 仍为 nil，`init.el` 的兜底守卫要用
>     `package--activated`（`package-activate-all` 会置它），**别**再调 `(package-initialize)`
>     （它会做全量 load-all-descriptors/read-archive-contents，抵消 quickstart 收益）。
>   - 快照过期**不报错**，靠 `init.el` 的 `iys/check-quickstart-freshness` 告警（早于 `elpa/` 就提醒重建）。
> - **收窄 `byte-compile-warnings`**（`(not free-vars unresolved obsolete interactive-only lexical)`）：
>   本配置大量"先 `setq` 包变量、用时才加载"，编译必然产生成片此类良性告警；真正的
>   语法 / 宏错误仍会暴露（运行时也会立刻报）。

## 字节编译与 .elc（重要）

因为 user-lisp 机制会自动字节编译，`.elc` 成为实际加载物（交互会话 `load-prefer-newer` 为 nil，
优先 `.elc`）。前提是编译时包已激活——见上「构建 / 编译」的 `package-quickstart` 说明。
下面这条是**硬性要求**：

- **文件顶层（含 `with-eval-after-load` 体内）用到某个包的宏时，必须在文件顶层 `(require '那个包)`。**
  否则字节编译器把宏当函数编译进 `.elc`，运行时报 `Invalid function: <宏名>`。
- 已知需要（取 evil 宏）：
  - `evil-plugins/evil-config.el` → `(require 'evil)`（本身在 evil 加载后才被载入）
  - `evil-plugins/evil-keymaps.el`、`init-completion.el` → `(eval-when-compile (require 'evil))`
    —— evil 已延迟到 after-init 加载，运行时不能 require，只需编译期取宏
  （有 autoload cookie 的宏会被编译器自动加载，不需要显式 require。）
- 详见 [docs/notes/byte-compile-broken-elc.md](docs/notes/byte-compile-broken-elc.md)。

## 验证配置是否能正常加载

`--batch` 下 user-lisp 机制不生效（`init-file-user` 为空），需先手动把 `user-lisp/` 及其
子目录加入 load-path 再加载。完整命令见 [.agent/run.md](.agent/run.md)（在仓库根执行）：

```powershell
emacs --batch `
  --init-directory "$PWD" `
  --eval '(dolist (d (list "user-lisp" "user-lisp/evil-plugins" "user-lisp/gcmh" "user-lisp/mode-line" "user-lisp/tab-line" "user-lisp/eshell-prompt" "user-lisp/eshell-syntax-highlighting" "user-lisp/lsp-symbols")) (add-to-list (quote load-path) (expand-file-name d user-emacs-directory)))' `
  -l "$PWD\early-init.el" -l "$PWD\init.el" `
  --eval '(princ "== CONFIG LOADED OK ==\n")' 2>&1 | Select-Object -Last 12
```

出现 `== CONFIG LOADED OK ==` 且 `EXIT=0` 即通过。⚠ 末行必须用 `princ` 而非 `message`：
`early-init.el` 设了 `inhibit-message t`，只靠 `window-setup-hook` 恢复，而 `--batch` 不触发该 hook，
用 `(message ...)` 会被吞掉、永远看不到 OK 字样。注意批处理无 GUI，只验证「能否无错加载」；
**视觉外观**（字体、主题、modeline、tab-line）仍需启动真实 Emacs 肉眼确认：

```powershell
emacs                          # 真实 GUI，看 *Messages* / *Warnings*
```

## 注释规范（硬性：写/改代码的 agent 必须遵守）

- **只写 WHY**：隐藏约束、微妙不变量、特定 bug 的 workaround、会让读者意外的行为。
  好代码 + 好名字已经说明 WHAT，不要复述。
- 自检问句：**删掉这条注释会让将来读代码的人困惑吗？不会就别写。**
- 不写「本任务是 / 谁调用 / 对应 issue #123」这类会腐烂的引用。
- 望文生义的注释直接删，不要换个说法重写（`;; 用 rg 做兜底搜索`、
  `(setq completion-ignore-case t)  ; capf 匹配不区分大小写`）。
- 注释可以多行，但只服务于一个 WHY；能一句说清就一句，别写成散文。行内注释同理。
  头注释最多两行，没有非写不可的就别写。
- `docstring` 是代码不是注释：首行一句话总结；只有行为不显然时才加正文，
  不要重复函数名/参数名已经说明的内容。
- 例外：内联的第三方文件（`evil-plugins/evil-surround` 等、`gcmh`）保留原版权/来源头，
  不套用「头注释最多两行」的限制。
- **不删别人的注释**——除非同时删掉它描述的代码，或确认它是错的：看似废话的注释可能在记录
  当前 diff 看不出来的教训。
- 改注释**不许动代码**：`.agent/check-comments-only.el` 校验（基线 HEAD 与工作区解析成
  sexp 比对，全部 `代码等价 OK`）+ 字节编译无 warning + `.agent/run.md` 冒烟。

## 命名规范（硬性）

本仓库定义的符号一律以 `iys/` 开头；内部实现用双连字符分层：

| 类别 | 形式 | 例子 |
|------|------|------|
| 交互命令 | `iys/<动词>-…` | `iys/switch-emacs-theme`、`iys/quit-window`、`iys/lsp-symbols` |
| 模块公开 API / 变量 / face / minor mode | `iys/<模块>-…` | `iys/gix-blame-mode`、`iys/tab-line-group-name-max`、`iys/ui-setup-bars` |
| 模块内部实现 | `iys/<模块>--…` | `iys/ui--bg-of`、`iys/tab-line--group-buffers`、`iys/search--select-seed` |
| 全局内部实现（不属某模块） | `iys--…` | `iys--forward-whole-word`、`iys--savehist-strip-string`、`iys--mc-enter`、`iys--find-project-root` |
| 用户选项 | `iys/<名>` | `iys/emacs-theme`、`iys/completion-style`、`iys/isearch-pinyin-min-length` |

- 不用 `custom/` 前缀；不再新增无前缀的 `switch-*` / `use-*`，也不再混写 `iys-foo` 与 `iys/foo`。
- 与外部包 API 同名的符号（`forward-evil-word`、`evil-a-between` 等）保持原名，不强行套 `iys/`。
- 主题是唯一例外：`themes/*-theme.el` 只做声明，公共 face 表与调色板在 `themes/iys-theme-core.el`。
  该文件名/feature 受文件系统限制保留连字符（`iys-theme-core`），不是公开 API 符号。

## 维护约定（判断式，非强制）

- **注释一律按上面的「注释规范」写**：只写 WHY，能短则短；评审代码时先看这条。
- **`q` 退出统一名单**：normal 态 `q = iys/quit-window` 的 buffer 全部来自
  `user-lisp/evil-plugins/evil-extra.el` 的 `iys/quit-window-modes`（宏 `iys/define-quit-keys` 展开）；
  加/删 buffer 只改这一个列表，别再去各 mode 的 keymap 里单独绑 `q`。
- **改了行为/加了模块** → 同步更新本文件相关小节（结构表、启用模块列表、命令）。纯重构 / 小修可不动文档。
- **新增模块**：在 `user-lisp/` 下建 `init-xxx.el`，文件末 `(provide 'init-xxx)`，并在 `init.el` 末尾 `(require 'init-xxx)`。
- **改完怎么验证**：批处理加载见 [.agent/run.md](.agent/run.md)；再启动真实 GUI 看 `*Messages*` / `*Warnings*`。
- **本仓只有本人改**：`main` 可以 `--force-with-lease`（改正刚推上去的笔误、amend）。不要 force-push 别的仓库。
- **别 eager `require` 会连带拉起重库的包**：例如 `fd-dired` 顶层 require `find-dired`/`ibuffer`/
  `ibuf-ext`，`find-dired` 又拉起 `dired`——启动时 eager `(require 'fd-dired)` 实测多花 ~0.4s。
  这类包用 `use-package … :defer t` 即可，命令靠 autoload，首次用时再加载。
- **别碰** `elpa/`、`var/`、`etc/`、`custom.el`、`server/`；不要提交 `.elc` 或 `.user-lisp-autoloads.el`（已 gitignore）。
- **运行期文件一律走 `var/` / `etc/`**（全量 profile 由 no-littering 统一收编）。新加的包若往仓库根写文件，
  先看 no-littering 有没有覆盖，没有就显式把它的路径指进 `var/`，别让根目录再长出运行期文件。
- 包源用 USTC 镜像；**只在 `user-lisp/init-mirrors.el` 里改**。
- 路径别硬编码 `~/.emacs.d/`，一律用 `user-emacs-directory`。Windows 上 Git Bash 等会设 `HOME`，
  届时 `~/.emacs.d` 指向 `C:\Users\<user>\.emacs.d`，而本仓库在 `%APPDATA%\.emacs.d`，两者不是一个地方。
- **多平台代码怎么归位**（Windows 与 Linux 都在用，macOS 分支未经验证）：
  - **某平台专属、没有别的模块会调用** → `user-lisp/init-<os>.el`，整个文件 `(when (eq system-type '<os>) ...)`
    包起来，由 `early-init.el` 绝对路径 `load`。
  - **跨平台功能，只是实现因平台而异** → 留在功能所属模块里，一个函数内部按 `system-type`
    `cond`/`pcase` 分支。
  - 例外：**被 `early-init.el` 阶段就要加载**的跨平台能力（如输入法切换 `user-lisp/evil-plugins/ime.el`）→
    单开一个按能力命名（不是按 OS 命名）的文件，走 `early-init.el` 绝对路径 `load`。
