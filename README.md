# fold_line.nvim

This Neovim plugin uses lines to indicate code folding areas and highlights the current fold.

## Screenshots

<img width="960" alt="fold_line" src="https://github.com/user-attachments/assets/88ab809b-0de2-43df-b23a-e9dee7c0d30e">

The line of the current fold is yellow. You can change the color by setting the `FoldLineCurrent` highlight group.
<img width="960" alt="hi_current" src="https://github.com/user-attachments/assets/0fd67967-5dac-439d-9230-cc6538064e9e">


## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
-- init.lua:
{
    "gh-liu/fold_line.nvim",
    event = "VeryLazy",
    init = function()
        -- change the char of the line, see the `Appearance` section
        vim.g.fold_line_char_open_start = "╭"
        vim.g.fold_line_char_open_end = "╰"
    end,
}
```

## Appearance

Use the highlight group `FoldLine` to change the color of the line. Per default it links to `Folded`.
And use the highlight group `FoldLineCurrent` to change the color of the line of current fold. Per default it links to `CursorLineFold`.

change the char of the line:
```lua
vim.g.fold_line_char_top_close = "+"        -- default: fillchars.foldclose or "+"
vim.g.fold_line_char_close = "├"            -- default: fillchars.vertright or "├"
vim.g.fold_line_char_open_sep = "│"         -- default: fillchars.foldsep or "│"
vim.g.fold_line_char_open_start = "╭"       -- default: "┌"
vim.g.fold_line_char_open_end = "╰"         -- default: "└"
vim.g.fold_line_char_open_start_close = "╒" -- default: "╒"
vim.g.fold_line_char_open_end_close = "╘"   -- default: "╘"
```

### Virtual text priority

Set the extmark priority before the plugin loads:

```lua
vim.g.fold_line_char_priority = 100 -- default: 100
```

The current fold uses this value plus one so that it takes precedence over other fold lines. Lower the value if fold lines overwrite diagnostics or virtual text from other plugins; raise it if fold lines should take precedence instead.

## Current fold only

To show lines for the current fold only, set `vim.g.fold_line_current_fold_only` to `true`.

## Disabling

Set `vim.g.fold_line_disable` (globally) or `vim.w.fold_line_disable` (for a window) or `vim.b.fold_line_disable` (for a buffer) to `true`.

## How It Works

`fold_line.nvim` renders fold guides on demand during each window redraw rather than maintaining a full-buffer fold tree:

- **Viewport-driven rendering**: Registers an `on_win` callback via `nvim_set_decoration_provider` and places `ephemeral` overlay virtual-text extmarks only for visible rows (`toprow..botrow`), jumping past hidden lines inside closed folds in O(1). On open lines, bars are drawn only in leading whitespace (or blank lines) so they never cover non-blank source text.
- **Safe FFI boundary**: Uses LuaJIT FFI to call Neovim's exported `fold_info(win_T *, lnum)` with an opaque `win_T *` handle (avoiding internal `win_T` struct layout dependencies) and lazily caches queries within each redraw frame.
- **Deterministic ancestry & current-fold highlighting**: Before scanning visible rows, walks strictly enclosing ancestor start lines above `toprow` to warm indentation columns without interference from preceding sibling folds. `FoldLineCurrent` is resolved by matching each fold's enclosing ancestor at the cursor's target level (cached per fold start within the frame), keeping column placement and highlighting consistent across viewport scrolls.
