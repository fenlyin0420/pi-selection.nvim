# pi-selection.nvim

把 Neovim 里的活动文件、光标和可视选区写到 [pi-selection](https://github.com/fenlyin0420/pi-selection)
读取的状态文件，`/selection` 在 Neovim 里即可用。

```text
<tmpdir>/active-context-mcp/active-context.json
```

schema 为 `active-context-mcp/v1`，与 VS Code 扩展 `ysd.active-context-mcp` 一致：全部 1-based，
字符位置也是 1-based。pi-selection 或同款 MCP 直接读它。

## 安装

lazy.nvim，指向本地目录：

```lua
{
  dir = vim.fn.expand("~/projects/pi-selection.nvim"),
  name = "pi-selection.nvim",
  lazy = false,
  opts = {},
}
```

## 配置

```lua
require("pi-selection").setup({
  debounce_ms = 100,     -- 光标/文本变化的合并窗口
  state_file = nil,      -- 覆盖状态文件路径（测试用）
  debug = false,         -- 把每次写入的判定追加到 <状态目录>/pi-selection.log
})
```

`:PiSelection` 打印此刻的判定（当前 buffer、光标、mark、记录的选区、按此会写出的行号范围），
排查「行号不对」时先看它；`debug = true` 时还要看日志：

```bash
cat /tmp/active-context-mcp/pi-selection.log | tail -20
```

## 行为

- `CursorMoved`、`BufEnter`、`BufWritePost`、`ModeChanged` 和三个 `TextChanged*` 事件触发写入，
  按 `debounce_ms` 去抖。
- 离开 Visual 模式后选区**保持**，直到光标移出选区、文本改变、开始新的选区或进入别的 buffer。
  这样在 Neovim 里选完 `Esc`、再去 pi 敲 `/selection` 拿到的是刚才那几行，而不是光标行。
- 行选（`V`）的结束位置记为最后一行的下一行第 1 列，pi-selection 会自行减一行。
- terminal、scratch 等非文件 buffer 不写：pi 自己所在的终端 pane 就是这种 buffer，写空状态会让
  `/selection` 每次都报「没有状态」。
- 退出 Neovim 时删除状态文件，但只删自己写的最后一份。
- 写入走临时文件 + rename，读方不会看到半截 JSON。
- Neovim 与 VS Code 同时开着同一个路径时**后写者赢**，没有仲裁。

## 与 `active-context-mcp` 的差异

VS Code 扩展在非文件编辑器上会写一份 `file: null` 的状态；这里选择保留上一份真实状态，理由见上。

## 命令

| 命令 | 行为 |
|---|---|
| `:PiSelection` | 立刻写一次状态文件并打印路径 |

手工调：`/selection` 在 pi 里读的就是这份状态，Neovim 侧不需要额外操作。

## 测试

```bash
./test/run.sh      # headless：每种选区场景写出的状态文件 + 端到端喂给 /selection
python3 test/live.py  # pty 里跑真实 nvim，验证 CursorMoved 等事件的写入路径
```

`run.sh` 里 headless Neovim 不投递 `CursorMoved`，所以场景末尾显式调一次 `write()`；`ModeChanged`
和 mark 捕获走真实事件。`live.py` 补上事件路径：真实按键 → 状态文件 → 移出选区后回落 →
退出后删除。`e2e` 场景需要 `PI_SELECTION_ENTRY` 指向 pi-selection 的 `index.ts`，
默认 `~/projects/pi-selection/index.ts`。
