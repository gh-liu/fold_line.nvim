local api = vim.api
local ns = api.nvim_create_namespace("FoldLine")

local function set_default_highlights()
	api.nvim_set_hl(0, "FoldLine", { default = true, link = "Folded" })
	api.nvim_set_hl(0, "FoldLineCurrent", { default = true, link = "CursorLineFold" })
end

set_default_highlights()
api.nvim_create_autocmd("ColorScheme", {
	group = api.nvim_create_augroup("FoldLineHighlights", { clear = true }),
	callback = set_default_highlights,
})

local config = require("fold_line.config").build()
local ffi = require("fold_line.ffi")
local render = require("fold_line.render")

local on_win = render.create_on_win({
	ns = ns,
	config = config,
	get_fold_info = ffi.get_fold_info,
	find_window_by_handle = ffi.find_window_by_handle,
	empty_fold_info = ffi.EMPTY_FOLD_INFO,
})

api.nvim_set_decoration_provider(ns, { on_win = on_win })

local last_cursor_line = {}
local redraw_group = api.nvim_create_augroup("FoldLineRedraw", { clear = true })

api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
	group = redraw_group,
	callback = function()
		local winid = api.nvim_get_current_win()
		local bufnr = api.nvim_get_current_buf()
		if
			not vim.wo[winid].foldenable
			or vim.g.fold_line_disable
			or vim.w[winid].fold_line_disable
			or vim.b[bufnr].fold_line_disable
		then
			return
		end
		local line = api.nvim_win_get_cursor(winid)[1]
		if last_cursor_line[winid] == line then
			return
		end
		last_cursor_line[winid] = line
		if not vim.wo[winid].relativenumber and vim.g.fold_line_disable_cursor_highlight == true then
			return
		end
		if api.nvim__redraw then
			api.nvim__redraw({ win = winid, valid = false })
		else
			vim.cmd("redraw")
		end
	end,
})

api.nvim_create_autocmd("WinClosed", {
	group = redraw_group,
	callback = function(ev)
		local winid = tonumber(ev.match)
		if winid then
			last_cursor_line[winid] = nil
		end
	end,
})
