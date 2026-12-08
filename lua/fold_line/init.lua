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

local function is_window_enabled(winid, bufnr)
	return vim.wo[winid].foldenable
		and not vim.g.fold_line_disable
		and not vim.w[winid].fold_line_disable
		and not vim.b[bufnr].fold_line_disable
end

local function invalidate_window(winid)
	if api.nvim__redraw then
		api.nvim__redraw({ win = winid, valid = false })
		return true
	end
	vim.cmd("redraw")
	return false
end

api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
	group = redraw_group,
	callback = function()
		local winid = api.nvim_get_current_win()
		local bufnr = api.nvim_get_current_buf()
		if not is_window_enabled(winid, bufnr) then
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
		invalidate_window(winid)
	end,
})

api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
	group = redraw_group,
	callback = function(ev)
		local bufnr = ev.buf
		if not bufnr or not api.nvim_buf_is_valid(bufnr) then
			return
		end
		if vim.g.fold_line_disable or vim.b[bufnr].fold_line_disable then
			return
		end
		for _, winid in ipairs(api.nvim_tabpage_list_wins(0)) do
			if
				api.nvim_win_get_buf(winid) == bufnr
				and vim.wo[winid].foldenable
				and not vim.w[winid].fold_line_disable
			then
				if not invalidate_window(winid) then
					return
				end
			end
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
