# 启动性能：口径与现状

> 结论以 `python scripts/bench-startup.py -n 6` 现场复测为准，不在文档里固化历史数字。
>
> ⚠ **口径**：`emacs-init-time` 在 `after-init-hook` 运行**之前**就由 `after-init-time` 算出
> （`startup.el` 先设 `after-init-time` 再 run hook）。因此挂在 `after-init-hook` 的
> evil、主题、字体、bars、marginalia、icomplete、which-key、savehist、recentf、winner 等
> 都不计入这个数字；它只是 init 阶段耗时，不是“到可交互”。要测真实启动请用外部计时到
> `emacs-startup-hook` 之后，别把两者混为一谈。

## 当前做法

- `early-init.el` 用 `package-quickstart`（`var/package-quickstart.el`）+ `package-activate-all`，
  不再在启动时全量 `package-initialize`；包必须在 user-lisp 自动字节编译前激活。
- 重包一律延迟加载：`use-package … :defer t`、`with-eval-after-load`、mode hook。
  不 eager `require` `fd-dired`、`ghostel` 原生模块、LSP 客户端等。
- 快照过期不报错，由 `init.el` 的 `iys/check-quickstart-freshness` 检查
  `elpa/` 下包目录与 `*-autoloads.el` 的 mtime，早于快照就告警；手工改 `elpa/` 后用
  `M-x package-quickstart-refresh` 重建。
- 大件 UI（tab-line / mode-line / 主题）走内置或自维护实现，不依赖 centaur-tabs、doom-modeline 等重包。

## 怎么排查

- 先看 `*Warnings*` / `*Messages*` 有没有包被意外 eager require。
- 再用 `emacs --batch -l early-init.el --eval '(profiler-start ...)'` 或 `benchmark-run` 定位。
- 代价：首次打开 dired / 首个代码文件会各多付一次对应包加载，属预期。

## daemon

冷启动已足够快，daemon 只在需要保留 buffer / 撤销历史 / 多 frame、`emacsclient` 快速连同一进程时使用。

## 验证

- 批处理加载：按 [.agent/run.md](../../.agent/run.md) 确认 `EXIT=0`。
- ERT：`emacs --batch --init-directory "$PWD" -l tests/run-tests.el`。
- 启动后 `M-x emacs-init-time` 仅作 init 阶段参考；另启动真实 GUI 看 `*Messages*` / `*Warnings*`。
