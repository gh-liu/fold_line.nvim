local MiniTest = require("mini.test")

-- Define helper aliases
local new_set = MiniTest.new_set
local expect, eq = MiniTest.expect, MiniTest.expect.equality

-- Create (but not start) child Neovim object
local child = MiniTest.new_child_neovim()

local function restart_plugin(before_require)
	child.restart({ "--noplugin", "-u", "scripts/minimal_init.lua" })
	if before_require then
		child.lua(before_require)
	end
	child.lua([[M = require('fold_line')]])
end

-- Define main test set of this file
local T = new_set({
	-- Register hooks
	hooks = {
		-- This will be executed before every (even nested) case
		pre_case = function()
			restart_plugin()
		end,
		-- This will be executed one after all tests from this set are finished
		post_once = child.stop,
	},
})

---@type string[]
local testfiles = vim.fs.find(function(name, _)
	return name:match(".*txt$")
end, {
	path = "tests/testcases",
	limit = math.huge,
	type = "file",
})

for _, testfile in ipairs(testfiles) do
	local name = vim.fn.fnamemodify(testfile, ":t:r")
	local fold_cmd_file = testfile:match("(.*).txt") .. ".vim"

	T["__" .. name] = function()
		child.cmd("e " .. testfile)
		child.cmd("source " .. fold_cmd_file)
		expect.reference_screenshot(child.get_screenshot())
	end
end

T["__profile_visible_fold_sampling"] = function()
	child.cmd("let g:fold_line_profile=v:true")
	child.cmd("e tests/testcases/split_nested_groups.txt")
	child.cmd("source tests/testcases/split_nested_groups.vim")
	child.cmd("redraw!")

	local profile = child.lua_get("vim.g.fold_line_profile_last")

	eq(profile.indent_bad_growth_count, 0)
	eq(profile.out_of_bounds_foldinfo_requests, 0)
end

T["__profile_eof_folds_stay_in_bounds"] = function()
	child.cmd("e tests/testcases/profile_enabled.txt")
	child.cmd("source tests/testcases/profile_enabled.vim")
	child.cmd("redraw!")

	local profile = child.lua_get("vim.g.fold_line_profile_last")
	eq(profile.out_of_bounds_foldinfo_requests, 0)
end

T["__profile_closed_child_at_eof_stays_in_bounds"] = function()
	child.cmd("e tests/testcases/closed_child_at_eof.txt")
	child.cmd("source tests/testcases/closed_child_at_eof.vim")
	child.cmd("redraw!")

	local profile = child.lua_get("vim.g.fold_line_profile_last")
	eq(profile.out_of_bounds_foldinfo_requests, 0)
end

T["__config_rejects_invalid_values"] = function()
	child.lua([[
		vim.g.fold_line_char_priority = "invalid"
		vim.g.fold_line_char_open_start = { "not", "a", "string" }
	]])

	local built = child.lua_get([[require("fold_line.config").build()]])
	eq(built.priority, 100)
	eq(built.fold_signs.f_open, "┌")
	eq(built.sign_width >= 1, true)
end

T["__config_normalizes_mixed_sign_widths"] = function()
	child.lua([[
		vim.g.fold_line_char_open_start = "=="
		vim.g.fold_line_char_open_end = "|"
	]])

	local built = child.lua_get([[require("fold_line.config").build()]])
	eq(built.sign_width, 2)
	eq(built.border_shift, -2)
	eq(child.lua_get([[vim.fn.strdisplaywidth(require("fold_line.config").build().fold_signs.f_end)]]), 2)
end

T["__config_accepts_every_custom_sign_and_priority"] = function()
	child.lua([[
		vim.g.fold_line_char_top_close = "A"
		vim.g.fold_line_char_close = "B"
		vim.g.fold_line_char_open_sep = "C"
		vim.g.fold_line_char_open_start = "D"
		vim.g.fold_line_char_open_end = "E"
		vim.g.fold_line_char_open_start_close = "F"
		vim.g.fold_line_char_open_end_close = "G"
		vim.g.fold_line_char_priority = "250.9"
	]])

	local built = child.lua_get([[require("fold_line.config").build()]])
	eq(built.fold_signs, {
		f_top_close = "A",
		f_close = "B",
		f_sep = "C",
		f_open = "D",
		f_end = "E",
		f_open_start_close = "F",
		f_open_end_close = "G",
	})
	eq(built.priority, 250)
end

T["__highlight_groups_use_documented_default_links"] = function()
	local links = child.lua_get([[
		{
			vim.api.nvim_get_hl(0, { name = "FoldLine", link = true }).link,
			vim.api.nvim_get_hl(0, { name = "FoldLineCurrent", link = true }).link,
		}
	]])

	eq(links, { "Folded", "CursorLineFold" })
end

T["__highlight_groups_preserve_user_configuration"] = function()
	restart_plugin([[
		vim.api.nvim_set_hl(0, "FoldLine", { fg = 0x123456, bold = true })
		vim.api.nvim_set_hl(0, "FoldLineCurrent", { bg = 0x654321, italic = true })
		_G.fold_line_user_highlights = {
			vim.api.nvim_get_hl(0, { name = "FoldLine", link = true }),
			vim.api.nvim_get_hl(0, { name = "FoldLineCurrent", link = true }),
		}
	]])

	local highlights = child.lua_get([[
		{
			before = _G.fold_line_user_highlights,
			after = {
				vim.api.nvim_get_hl(0, { name = "FoldLine", link = true }),
				vim.api.nvim_get_hl(0, { name = "FoldLineCurrent", link = true }),
			},
		}
	]])
	eq(highlights.after, highlights.before)
end

T["__current_fold_uses_higher_configured_priority"] = function()
	restart_plugin([[vim.g.fold_line_char_priority = 250]])

	local priorities = child.lua_get([=[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local seen = { FoldLine = {}, FoldLineCurrent = {} }
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				seen[opts.virt_text[1][2]][opts.priority] = true
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function contains_only(values, expected)
			if not values[expected] then
				return false
			end
			for value in pairs(values) do
				if value ~= expected then
					return false
				end
			end
			return true
		end

		local ok, err = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 8), '"    line " .. v:val'))
			vim.wo.foldmethod = "manual"
			vim.cmd("3,6fold")
			vim.cmd("1,8fold")
			vim.cmd("normal! zR")
			api.nvim_win_set_cursor(0, { 4, 0 })
			vim.cmd("redraw!")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(err)
		end
		return {
			normal = contains_only(seen.FoldLine, 250),
			current = contains_only(seen.FoldLineCurrent, 251),
		}
	end)()]=])

	eq(priorities, { normal = true, current = true })
end

T["__same_start_folds_share_available_indent_without_covering_text"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local marks = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				marks[#marks + 1] = {
					win_col = opts.virt_text_win_col,
					hl = opts.virt_text[1][2],
				}
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function capture(indent)
			vim.cmd("normal! zE")
			local lines = vim.fn.map(vim.fn.range(1, 6), ('"%sline " .. v:val'):format(indent))
			api.nvim_buf_set_lines(0, 0, -1, false, lines)
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("1,5fold")
			vim.cmd("1,6fold")
			vim.cmd("normal! zR")
			api.nvim_win_set_cursor(0, { 2, 0 })
			marks = {}
			vim.cmd("redraw!")
			return vim.deepcopy(marks)
		end

		local ok, one_cell, zero_cells = xpcall(function()
			return capture(" "), capture("")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(one_cell)
		end

		local one_cell_is_safe = #one_cell > 0
		local has_current = false
		for _, mark in ipairs(one_cell) do
			one_cell_is_safe = one_cell_is_safe and mark.win_col == 0
			has_current = has_current or mark.hl == "FoldLineCurrent"
		end
		local zero_indent_skips_covering_text = #zero_cells == 0
		return {
			one_cell_is_safe = one_cell_is_safe,
			has_current = has_current,
			zero_indent_skips_covering_text = zero_indent_skips_covering_text,
		}
	end)()]])

	eq(result, {
		one_cell_is_safe = true,
		has_current = true,
		zero_indent_skips_covering_text = true,
	})
end

T["__current_highlight_follows_cursor_between_sibling_folds"] = function()
	local result = child.lua_get([=[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local marks = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				marks[row] = marks[row] or {}
				marks[row][opts.virt_text[1][2]] = true
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function contains_only(values, expected)
			if not values or not values[expected] then
				return false
			end
			for value in pairs(values) do
				if value ~= expected then
					return false
				end
			end
			return true
		end

		local function capture(cursor_line)
			marks = {}
			api.nvim_win_set_cursor(0, { cursor_line, 0 })
			vim.cmd("redraw!")
			return vim.deepcopy(marks)
		end

		local ok, first, second = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 7), '"  line " .. v:val'))
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("5,7fold")
			vim.cmd("normal! zR")
			return capture(2), capture(6)
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(first)
		end
		return {
			first_first = contains_only(first[0], "FoldLineCurrent"),
			first_second = contains_only(first[4], "FoldLine"),
			second_first = contains_only(second[0], "FoldLine"),
			second_second = contains_only(second[4], "FoldLineCurrent"),
		}
	end)()]=])

	eq(result, {
		first_first = true,
		first_second = true,
		second_first = true,
		second_second = true,
	})
end

T["__current_highlight_is_isolated_per_window"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local marks = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns and opts.virt_text[1][2] == "FoldLineCurrent" then
				local winid = api.nvim_get_current_win()
				marks[winid] = marks[winid] or {}
				marks[winid][row] = true
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, windows = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 7), '"  line " .. v:val'))
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("5,7fold")
			vim.cmd("normal! zR")
			local left = api.nvim_get_current_win()
			vim.cmd("vsplit")
			local right = api.nvim_get_current_win()
			api.nvim_win_set_cursor(left, { 2, 0 })
			api.nvim_win_set_cursor(right, { 6, 0 })
			marks = {}
			vim.cmd("redraw!")
			return { left = left, right = right }
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(windows)
		end
		return {
			left_first = marks[windows.left] and marks[windows.left][0] or false,
			left_second = marks[windows.left] and marks[windows.left][4] or false,
			right_first = marks[windows.right] and marks[windows.right][0] or false,
			right_second = marks[windows.right] and marks[windows.right][4] or false,
		}
	end)()]])

	eq(result, {
		left_first = true,
		left_second = false,
		right_first = false,
		right_second = true,
	})
end

T["__ffi_normalizes_lines_outside_folds"] = function()
	local foldinfo = child.lua_get([[(function()
		local ffi = require("fold_line.ffi")
		local wp = ffi.find_window_by_handle(vim.api.nvim_get_current_win())
		return ffi.get_fold_info(wp, 1, {})
	end)()]])

	eq(foldinfo, {
		start = 0,
		level = 0,
		llevel = 0,
		lines = 0,
		start_indent = 0,
	})
end

T["__profile_skips_large_closed_fold"] = function()
	child.lua([[
		vim.g.fold_line_profile = true
		vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 2000), '"line " .. v:val'))
	]])
	child.cmd("setlocal foldmethod=manual")
	child.cmd("1,2000fold")
	child.cmd("normal! zM")
	child.cmd("redraw!")

	local profile = child.lua_get("vim.g.fold_line_profile_last")
	eq(profile.foldinfo_calls < 50, true)
	eq(profile.out_of_bounds_foldinfo_requests, 0)
end

T["__generated_fold_forests_preserve_render_invariants"] = function()
	local failures = child.lua_get([[(function()
		local api = vim.api
		local original_set_extmark = api.nvim_buf_set_extmark
		local fold_ns = api.nvim_get_namespaces().FoldLine
		local failures = {}
		local marks = {}

		api.nvim_buf_set_extmark = function(bufnr, ns, row, col, opts)
			if ns == fold_ns then
				marks[#marks + 1] = {
					row = row,
					col = col,
					win_col = opts.virt_text_win_col,
					text = opts.virt_text[1][1],
					hl = opts.virt_text[1][2],
					priority = opts.priority,
					ephemeral = opts.ephemeral,
				}
			end
			return original_set_extmark(bufnr, ns, row, col, opts)
		end

		local function check(ok, seed, message)
			if not ok then
				failures[#failures + 1] = ("seed %d: %s"):format(seed, message)
			end
		end

		local function new_random(seed)
			local state = seed
			return function(limit)
				state = (state * 48271) % 2147483647
				return state % limit
			end
		end

		local function generate_case(seed, line_count)
			local random = new_random(seed)
			local nodes = {}
			local max_depth = 0

			local function add_nodes(first, last, depth)
				local line = first
				while line < last do
					if random(4) ~= 0 then
						local max_length = math.min(14, last - line + 1)
						local finish = line + 1 + random(max_length - 1)
						nodes[#nodes + 1] = { first = line, last = finish, depth = depth }
						max_depth = math.max(max_depth, depth)
						if depth < 8 and finish - line >= 3 and random(3) ~= 0 then
							add_nodes(line + 1, finish, depth + 1)
						end
						line = finish + 1
					else
						line = line + 1
					end
				end
			end

			add_nodes(1, line_count, 1)
			if #nodes == 0 then
				nodes[1] = { first = 1, last = line_count, depth = 1 }
				max_depth = 1
			end
			return random, nodes, max_depth
		end

		local function mark_signature()
			local unique = {}
			for _, mark in ipairs(marks) do
				local part = table.concat({
					mark.row,
					mark.col,
					mark.win_col,
					mark.text,
					mark.hl,
					mark.priority,
				}, ":")
				unique[part] = true
			end
			local parts = {}
			for part in pairs(unique) do
				parts[#parts + 1] = part
			end
			table.sort(parts)
			return table.concat(parts, "|")
		end

		local ok, err = xpcall(function()
			vim.g.fold_line_profile = true
			vim.wo.foldmethod = "manual"
			vim.wo.wrap = false

			for seed = 1, 40 do
				local line_count = 40 + seed
				local random, nodes, max_depth = generate_case(seed, line_count)
				local lines = {}
				for line = 1, line_count do
					local indent = random(13)
					lines[line] = string.rep(" ", indent) .. "line " .. line
				end

				vim.cmd("normal! zE")
				api.nvim_buf_set_lines(0, 0, -1, false, lines)
				-- Manual folds close when created, so install descendants before their
				-- parents to keep every generated range addressable.
				for i = #nodes, 1, -1 do
					local node = nodes[i]
					vim.cmd(("%d,%dfold"):format(node.first, node.last))
				end
				local expected_levels = {}
				for line = 1, line_count do
					expected_levels[line] = 0
				end
				for _, node in ipairs(nodes) do
					for line = node.first, node.last do
						expected_levels[line] = expected_levels[line] + 1
					end
				end
				for line = 1, line_count do
					check(vim.fn.foldlevel(line) == expected_levels[line], seed,
						("unexpected fold level at line %d"):format(line))
				end

				vim.cmd("normal! zR")
				local anchor = nodes[1 + random(#nodes)]
				for _, node in ipairs(nodes) do
					node.closed = random(5) == 0
				end
				for i = #nodes, 1, -1 do
					local node = nodes[i]
					local contains_anchor = node.first <= anchor.first and anchor.first <= node.last
					if node.closed and not contains_anchor then
						api.nvim_win_set_cursor(0, { node.first, 0 })
						vim.cmd("normal! zc")
						check(vim.fn.foldclosed(node.first) == node.first, seed,
							("failed to close fold %d:%d"):format(node.first, node.last))
					end
				end

				api.nvim_win_set_cursor(0, { anchor.first, 0 })
				vim.cmd("normal! zt")

				marks = {}
				vim.cmd("redraw!")
				local first_signature = mark_signature()
				local profile = vim.deepcopy(vim.g.fold_line_profile_last)

				check(profile.out_of_bounds_foldinfo_requests == 0, seed, "out-of-bounds fold query")
				check(profile.foldinfo_calls <= line_count, seed, "fold query count exceeds line count")
				check(profile.ancestor_hops <= line_count, seed, "ancestry walk is not bounded")
				check(profile.extmark_calls > 0, seed, "visible fold produced no extmarks")
				check(profile.extmark_calls <= line_count * max_depth, seed, "extmark count exceeds topology bound")
				check(#marks > 0, seed, "FoldLine namespace produced no extmarks")

				for _, mark in ipairs(marks) do
					check(mark.row >= 0 and mark.row < line_count, seed, "extmark row is outside the buffer")
					check(mark.col == 0, seed, "extmark anchor column changed")
					check(type(mark.win_col) == "number" and mark.win_col == math.floor(mark.win_col), seed,
						"virtual column is not an integer")
					check(mark.text ~= "", seed, "empty fold sign was rendered")
					check(mark.hl == "FoldLine" or mark.hl == "FoldLineCurrent", seed, "unexpected highlight")
					check(type(mark.priority) == "number" and mark.priority >= 0, seed, "invalid priority")
					check(mark.ephemeral == true, seed, "fold sign is not ephemeral")
				end

				marks = {}
				vim.cmd("redraw!")
				check(mark_signature() == first_signature, seed, "identical redraws produced different extmarks")
			end
		end, debug.traceback)

		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			failures[#failures + 1] = err
		end
		return failures
	end)()]])

	eq(failures, {})
end

T["__ffi_returns_nil_for_invalid_window_handle"] = function()
	local is_nil = child.lua_get([[(function()
		local ffi = require("fold_line.ffi")
		return ffi.find_window_by_handle(-1) == nil
	end)()]])

	eq(is_nil, true)
end

T["__preserves_window_highlight_namespace"] = function()
	local preserved = child.lua_get([[(function()
		local api = vim.api
		local custom_ns = api.nvim_create_namespace("FoldLineCustomWinHl")
		local winid = api.nvim_get_current_win()
		api.nvim_win_set_hl_ns(winid, custom_ns)
		api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 6), '"  line " .. v:val'))
		vim.wo.foldmethod = "manual"
		vim.cmd("1,6fold")
		vim.cmd("normal! zR")
		vim.cmd("redraw!")
		return api.nvim_get_hl_ns({ winid = winid }) == custom_ns
	end)()]])

	eq(preserved, true)
end

T["__colorscheme_restores_default_highlights"] = function()
	local links = child.lua_get([[(function()
		vim.cmd("highlight clear")
		vim.cmd("doautocmd ColorScheme")
		return {
			vim.api.nvim_get_hl(0, { name = "FoldLine", link = true }).link,
			vim.api.nvim_get_hl(0, { name = "FoldLineCurrent", link = true }).link,
		}
	end)()]])

	eq(links, { "Folded", "CursorLineFold" })
end

T["__closed_fold_skips_hidden_rows_when_scrolled_or_capped"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		vim.g.fold_line_profile = true
		vim.wo.wrap = false
		local lines = {}
		for i = 1, 2000 do
			lines[i] = string.format("    line %d %s", i, string.rep("x", 40))
		end
		api.nvim_buf_set_lines(0, 0, -1, false, lines)
		vim.wo.foldmethod = "manual"
		vim.cmd("1,2000fold")
		vim.cmd("1,2000fold")
		vim.cmd("1,2000fold")
		vim.cmd("normal! zM")

		vim.fn.winrestview({ leftcol = 10 })
		vim.cmd("redraw!")
		local scrolled_calls = vim.g.fold_line_profile_last.foldinfo_calls

		vim.fn.winrestview({ leftcol = 0 })
		vim.g.fold_line_max_level = 1
		vim.cmd("redraw!")
		local capped_calls = vim.g.fold_line_profile_last.foldinfo_calls

		return {
			scrolled_calls = scrolled_calls,
			capped_calls = capped_calls,
		}
	end)()]])

	eq(result.scrolled_calls < 50, true)
	eq(result.capped_calls < 50, true)
end

T["__line_one_closed_nested_fold_does_not_draw_inner_open_sign"] = function()
	local signs = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local row0_signs = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns and row == 0 then
				row0_signs[#row0_signs + 1] = opts.virt_text[1][1]
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, err = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, {
				"    line 1",
				"    line 2",
				"    line 3",
				"    line 4",
				"  line 5",
				"  line 6",
			})
			vim.wo.foldmethod = "manual"
			vim.cmd("1,4fold")
			vim.cmd("1,6fold")
			vim.cmd("normal! zR")
			api.nvim_win_set_cursor(0, { 1, 0 })
			vim.cmd("normal! zc")
			row0_signs = {}
			vim.cmd("redraw!")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(err)
		end
		return row0_signs
	end)()]])

	eq(signs, { "╒" })
end

T["__viewport_scroll_does_not_leak_cursor_highlight_to_sibling_subfold"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local current_rows = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns and opts.virt_text[1][2] == "FoldLineCurrent" then
				current_rows[row + 1] = true
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, leaked = xpcall(function()
			local lines = {}
			for i = 1, 40 do
				lines[i] = "    line " .. i
			end
			api.nvim_buf_set_lines(0, 0, -1, false, lines)
			vim.wo.foldmethod = "manual"
			vim.cmd("1,10fold")
			vim.cmd("24,35fold")
			vim.cmd("20,38fold")
			vim.cmd("normal! zR")
			api.nvim_win_set_cursor(0, { 3, 0 })
			-- Scroll viewport past fold A's end line (10) while keeping cursor in fold A via split window.
			vim.cmd("vsplit")
			local win_bottom = api.nvim_get_current_win()
			api.nvim_win_set_cursor(win_bottom, { 3, 0 })
			vim.fn.winrestview({ topline = 22 })
			current_rows = {}
			vim.cmd("redraw!")
			return current_rows[25] == true
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(leaked)
		end
		return leaked
	end)()]])

	eq(result, false)
end

T["__viewport_scroll_preserves_multi_level_indent_after_sibling"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local row_cols = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				row_cols[row + 1] = row_cols[row + 1] or {}
				row_cols[row + 1][#row_cols[row + 1] + 1] = opts.virt_text_win_col
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function capture(topline)
			row_cols = {}
			vim.fn.winrestview({ topline = topline })
			vim.cmd("redraw!")
			local cols = row_cols[15] or {}
			table.sort(cols)
			return cols
		end

		local ok, top_cols, mid_cols = xpcall(function()
			local lines = { "  outer" }
			for i = 2, 10 do
				lines[i] = "          sibling_deep " .. i
			end
			for i = 11, 25 do
				lines[i] = "      multi_start " .. i
			end
			lines[26] = "  outer_end"
			api.nvim_buf_set_lines(0, 0, -1, false, lines)
			vim.wo.foldmethod = "manual"
			vim.cmd("2,10fold")
			vim.cmd("11,20fold")
			vim.cmd("11,25fold")
			vim.cmd("1,26fold")
			vim.cmd("normal! zR")
			api.nvim_win_set_cursor(0, { 15, 0 })
			return capture(1), capture(14)
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(top_cols)
		end
		return {
			non_empty = #top_cols > 0,
			same = vim.deep_equal(top_cols, mid_cols),
		}
	end)()]])

	eq(result, { non_empty = true, same = true })
end

T["__expr_and_syntax_foldmethods_align_to_indentation"] = function()
	local result = child.lua_get([=[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local cols = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				cols[row + 1] = opts.virt_text_win_col
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, res = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, {
				"root = {",
				"    {",
				"        inner = 1,",
				"    },",
				"}",
			})
			vim.cmd([[
				function! FoldLineIndentExpr(lnum) abort
					if a:lnum == 1 || a:lnum == 5 | return 1 | endif
					return 2
				endfunction
			]])
			vim.wo.foldmethod = "expr"
			vim.wo.foldexpr = "FoldLineIndentExpr(v:lnum)"
			vim.wo.foldlevel = 99
			vim.wo.foldenable = true
			cols = {}
			vim.cmd("redraw!")
			local expr_col = cols[2]

			vim.cmd([[syntax region FoldLineTestBlock start="{" end="}" transparent fold]])
			vim.wo.foldmethod = "syntax"
			cols = {}
			vim.cmd("redraw!")
			local syntax_col = cols[2]

			return { expr_col = expr_col, syntax_col = syntax_col }
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(res)
		end
		return res
	end)()]=])

	eq(result, { expr_col = 3, syntax_col = 3 })
end

T["__config_falls_back_to_fillchars"] = function()
	child.lua([[
		vim.opt.fillchars = { foldclose = ">", vertright = "T", foldsep = "!" }
	]])

	local built = child.lua_get([[require("fold_line.config").build()]])
	eq(built.fold_signs.f_top_close, ">")
	eq(built.fold_signs.f_close, "T")
	eq(built.fold_signs.f_sep, "!")
end

T["__config_rejects_empty_signs_and_non_finite_priorities"] = function()
	local result = child.lua_get([[(function()
		local config = require("fold_line.config")
		vim.g.fold_line_char_open_start = ""
		vim.g.fold_line_char_priority = -5
		local neg = config.build()

		vim.g.fold_line_char_priority = math.huge
		local inf = config.build()

		vim.g.fold_line_char_priority = 0 / 0
		local nan = config.build()

		vim.g.fold_line_char_priority = 0
		local zero = config.build()

		return {
			empty_fallback = neg.fold_signs.f_open,
			neg_priority = neg.priority,
			inf_priority = inf.priority,
			nan_priority = nan.priority,
			zero_priority = zero.priority,
		}
	end)()]])

	eq(result, {
		empty_fallback = "┌",
		neg_priority = 100,
		inf_priority = 100,
		nan_priority = 100,
		zero_priority = 0,
	})
end

T["__custom_signs_are_rendered_in_extmarks"] = function()
	restart_plugin([[
		vim.g.fold_line_char_open_start = "╭"
		vim.g.fold_line_char_open_sep = "┃"
		vim.g.fold_line_char_open_end = "╰"
	]])

	local signs = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local rendered = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				rendered[row + 1] = opts.virt_text[1][1]
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, err = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, { "  a", "  b", "  c" })
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("normal! zR")
			rendered = {}
			vim.cmd("redraw!")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(err)
		end
		return rendered
	end)()]])

	eq(signs, { "╭", "┃", "╰" })
end

T["__disable_toggle_clears_and_restores_extmarks"] = function()
	local counts = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local count = 0
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				count = count + 1
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function redraw_count()
			count = 0
			vim.cmd("redraw!")
			return count
		end

		local ok, res = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, { "  a", "  b", "  c" })
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("normal! zR")
			local enabled_before = redraw_count()
			vim.b.fold_line_disable = true
			local disabled = redraw_count()
			vim.b.fold_line_disable = false
			local enabled_after = redraw_count()
			return {
				enabled_before = enabled_before,
				disabled = disabled,
				enabled_after = enabled_after,
			}
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(res)
		end
		return res
	end)()]])

	eq(counts.enabled_before > 0, true)
	eq(counts.disabled, 0)
	eq(counts.enabled_after, counts.enabled_before)
end

T["__empty_buffer_renders_no_extmarks_without_error"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local extmark_count = 0
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				extmark_count = extmark_count + 1
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, err = xpcall(function()
			vim.g.fold_line_profile = true
			vim.cmd("enew!")
			vim.cmd("redraw!")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(err)
		end
		return {
			extmark_count = extmark_count,
			line_count = api.nvim_buf_line_count(0),
		}
	end)()]])

	eq(result, { extmark_count = 0, line_count = 1 })
end

T["__invalid_and_negative_max_level_treated_as_unlimited"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		vim.g.fold_line_profile = true
		api.nvim_buf_set_lines(0, 0, -1, false, { "  a", "    b", "      c", "      d", "    e", "  f" })
		vim.wo.foldmethod = "manual"
		vim.cmd("3,4fold")
		vim.cmd("2,5fold")
		vim.cmd("1,6fold")
		vim.cmd("normal! zR")

		vim.g.fold_line_max_level = -2
		vim.cmd("redraw!")
		local neg_calls = vim.g.fold_line_profile_last.extmark_calls
		local neg_max = vim.g.fold_line_profile_last.max_level

		vim.g.fold_line_max_level = "invalid"
		vim.cmd("redraw!")
		local invalid_calls = vim.g.fold_line_profile_last.extmark_calls
		local invalid_max = vim.g.fold_line_profile_last.max_level

		vim.g.fold_line_max_level = nil
		vim.cmd("redraw!")
		local unlimited_calls = vim.g.fold_line_profile_last.extmark_calls

		return {
			neg_matches = neg_calls == unlimited_calls and neg_max == nil,
			invalid_matches = invalid_calls == unlimited_calls and invalid_max == nil,
		}
	end)()]])

	eq(result, { neg_matches = true, invalid_matches = true })
end

T["__open_lines_never_cover_non_blank_text"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local rows = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				rows[row + 1] = rows[row + 1] or {}
				rows[row + 1][#rows[row + 1] + 1] = opts.virt_text_win_col
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local ok, err = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, {
				"    start",       -- line 1: indent 4, bar at col 3 (safe)
				"flush left note", -- line 2: indent 0, bar at col 3 would cover text (skip)
				"",                -- line 3: empty line, bar at col 3 (safe)
				"  short",         -- line 4: indent 2 < 4, bar at col 3 would cover text (skip)
				"    finish",      -- line 5: indent 4, bar at col 3 (safe)
			})
			vim.wo.foldmethod = "manual"
			vim.cmd("1,5fold")
			vim.cmd("normal! zR")
			rows = {}
			vim.cmd("redraw!")
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(err)
		end
		return {
			line1 = rows[1],
			line2 = rows[2],
			line3 = rows[3],
			line4 = rows[4],
			line5 = rows[5],
		}
	end)()]])

	eq(result, {
		line1 = { 3 },
		line3 = { 3 },
		line5 = { 3 },
	})
end

T["__zero_indent_open_folds_render_only_when_gutter_fits"] = function()
	local result = child.lua_get([[(function()
		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local original_set_extmark = api.nvim_buf_set_extmark
		local rendered = {}
		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				rendered[row + 1] = { col = opts.virt_text_win_col, text = opts.virt_text[1][1] }
			end
			return original_set_extmark(bufnr, mark_ns, row, col, opts)
		end

		local function capture(number_on)
			vim.wo.number = number_on
			vim.wo.relativenumber = false
			vim.wo.foldcolumn = "0"
			vim.wo.signcolumn = "no"
			rendered = {}
			vim.cmd("redraw!")
			return rendered
		end

		local ok, res = xpcall(function()
			api.nvim_buf_set_lines(0, 0, -1, false, {
				"function foo()",
				"    return 1",
				"end",
			})
			vim.wo.foldmethod = "manual"
			vim.cmd("1,3fold")
			vim.cmd("normal! zR")
			return {
				with_gutter = capture(true),
				without_gutter = capture(false),
			}
		end, debug.traceback)
		api.nvim_buf_set_extmark = original_set_extmark
		if not ok then
			error(res)
		end
		return res
	end)()]])

	eq(result, {
		with_gutter = {
			{ col = -1, text = "┌" },
			{ col = -1, text = "│" },
			{ col = -1, text = "└" },
		},
		without_gutter = {},
	})
end

T["__cursor_move_preserves_gutter_lines_and_updates_current_highlight"] = function()
	child.lua([[
		vim.o.termguicolors = true
		vim.api.nvim_set_hl(0, "FoldLine", { fg = "#444444" })
		vim.api.nvim_set_hl(0, "FoldLineCurrent", { fg = "#ffff00" })
		vim.wo.number = true
		vim.wo.relativenumber = true
		vim.wo.cursorline = true
		vim.wo.foldcolumn = "1"
		vim.wo.foldtext = ""
		vim.wo.foldmethod = "manual"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, {
			"local x = 1",
			"function foo()",
			"    if true then",
			"        return 1",
			"    end",
			"    bar({",
			"        a = 1",
			"    })",
			"end",
		})
		vim.cmd("3,5fold")
		vim.cmd("6,8fold")
		vim.cmd("2,9fold")
		vim.cmd("normal! zR")
		vim.api.nvim_win_set_cursor(0, { 6, 0 })
		vim.cmd("normal! zc")
		vim.api.nvim_win_set_cursor(0, { 4, 0 })
		vim.cmd("redraw!")
	]])

	local before = child.lua_get([[{
		l2_attr = vim.fn.screenattr(2, 5),
		l3_attr = vim.fn.screenattr(3, 9),
	}]])

	child.type_keys("2j")

	local after = child.lua_get([[{
		l2_ch = vim.fn.screenstring(2, 5),
		l3_ch = vim.fn.screenstring(3, 5),
		l4_ch = vim.fn.screenstring(4, 5),
		l5_ch = vim.fn.screenstring(5, 5),
		l6_ch = vim.fn.screenstring(6, 5),
		l7_ch = vim.fn.screenstring(7, 5),
		l2_attr = vim.fn.screenattr(2, 5),
		l3_attr = vim.fn.screenattr(3, 9),
	}]])

	eq({
		after.l2_ch,
		after.l3_ch,
		after.l4_ch,
		after.l5_ch,
		after.l6_ch,
		after.l7_ch,
	}, { "┌", "│", "│", "│", "├", "└" })
	eq(before.l2_attr ~= before.l3_attr, true)
	eq(after.l2_attr, before.l3_attr)
	eq(after.l3_attr, before.l2_attr)
end

T["__fuzz_foldexpr_cursor_moves_and_viewport_invariants"] = function()
	child.lua([[
		vim.o.termguicolors = true
		vim.o.lines = 24
		vim.o.columns = 80
		vim.o.foldtext = ""
		vim.o.cursorline = true
		vim.o.wrap = false
		vim.g.fold_line_profile = true
		vim.api.nvim_set_hl(0, "FoldLine", { fg = "#444444" })
		vim.api.nvim_set_hl(0, "FoldLineCurrent", { fg = "#ffff00", bold = true })

		local api = vim.api
		local ns = api.nvim_get_namespaces().FoldLine
		local orig_set = api.nvim_buf_set_extmark

		_G._fuzz_overlaps = {}
		_G._fuzz_marks = {}
		_G._fuzz_record = false

		api.nvim_buf_set_extmark = function(bufnr, mark_ns, row, col, opts)
			if mark_ns == ns then
				local lnum = row + 1
				local winid = api.nvim_get_current_win()
				if _G._fuzz_record and api.nvim_win_get_buf(winid) == bufnr then
					_G._fuzz_marks[lnum] = _G._fuzz_marks[lnum] or {}
					_G._fuzz_marks[lnum][#_G._fuzz_marks[lnum] + 1] = {
						col = opts.virt_text_win_col,
						text = opts.virt_text[1][1],
						hl = opts.virt_text[1][2],
					}
				end
				if api.nvim_win_get_buf(winid) == bufnr and vim.fn.foldclosed(lnum) == -1 then
					local wininfo = vim.fn.getwininfo(winid)[1]
					local textoff = wininfo and wininfo.textoff or 0
					local leftcol = vim.fn.winsaveview().leftcol
					local vcol = opts.virt_text_win_col
					local sw = vim.fn.strdisplaywidth(opts.virt_text[1][1])
					if vcol < -textoff then
						_G._fuzz_overlaps[#_G._fuzz_overlaps + 1] = {
							lnum = lnum,
							reason = "clamped_gutter",
							vcol = vcol,
							textoff = textoff,
						}
					elseif vcol + sw > 0 then
						local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
						local first_nb = line:find("%S")
						if first_nb then
							local indent = line:sub(1, first_nb - 1):find("\t", 1, true) and vim.fn.indent(lnum)
								or (first_nb - 1)
							if vcol + sw - 1 + leftcol >= indent then
								_G._fuzz_overlaps[#_G._fuzz_overlaps + 1] = {
									lnum = lnum,
									reason = "covers_text",
									vcol = vcol,
									sw = sw,
									leftcol = leftcol,
									indent = indent,
								}
							end
						end
					end
				end
			end
			return orig_set(bufnr, mark_ns, row, col, opts)
		end

		_G._fuzz_capture_screen = function()
			local rows = {}
			local h = vim.o.lines - 2
			local w = vim.o.columns
			for r = 1, h do
				local chs, attrs = {}, {}
				for c = 1, w do
					chs[c] = vim.fn.screenstring(r, c)
					attrs[c] = vim.fn.screenattr(r, c)
				end
				rows[r] = table.concat(chs) .. "\0" .. table.concat(attrs, ",")
			end
			return rows
		end

		_G._fuzz_diff_screens = function(a, b)
			for r = 1, math.max(#a, #b) do
				if a[r] ~= b[r] then
					return {
						row = r,
						before = ((a[r] or ""):match("^(.-)%z") or ""):sub(1, 40),
						after = ((b[r] or ""):match("^(.-)%z") or ""):sub(1, 40),
					}
				end
			end
			return nil
		end

		_G._fuzz_capture_marks = function()
			_G._fuzz_marks = {}
			_G._fuzz_record = true
			vim.cmd("redraw!")
			_G._fuzz_record = false
			for _, list in pairs(_G._fuzz_marks) do
				table.sort(list, function(a, b)
					if a.col ~= b.col then
						return a.col < b.col
					end
					return a.text < b.text
				end)
			end
			return _G._fuzz_marks
		end

		_G._get_fuzz_expr = function()
			return _G._fuzz_expr[vim.v.lnum] or "0"
		end
	]])

	local function new_random(seed)
		local state = seed
		return function(limit)
			state = (state * 48271) % 2147483647
			return state % limit
		end
	end

	local failures = {}

	for seed = 1, 15 do
		local rand = new_random(seed * 9973)
		local nlines = 30 + rand(41)
		local exprs = {}
		local lines = {}
		local cur_lvl = 0
		for i = 1, nlines do
			local r = rand(100) + 1
			local e
			if r <= 18 then
				local target = math.min(6, cur_lvl + 1 + rand(3))
				e = ">" .. target
				cur_lvl = target
			elseif r <= 32 and cur_lvl > 0 then
				local target = math.max(1, cur_lvl - rand(3))
				e = "<" .. target
				cur_lvl = target - 1
			elseif r <= 42 then
				local delta = 1 + rand(2)
				e = "a" .. delta
				cur_lvl = math.min(6, cur_lvl + delta)
			elseif r <= 52 and cur_lvl > 0 then
				local delta = 1 + rand(math.min(2, cur_lvl))
				e = "s" .. delta
				cur_lvl = math.max(0, cur_lvl - delta)
			elseif r <= 60 then
				e = "="
			else
				e = tostring(cur_lvl)
			end
			exprs[i] = e

			local ir = rand(100) + 1
			if ir <= 10 then
				lines[i] = ""
			elseif ir <= 20 then
				lines[i] = "col0_" .. i
			elseif ir <= 35 then
				lines[i] = string.rep("\t", math.max(0, cur_lvl - 1)) .. "tab_" .. i
			else
				local sp = math.max(0, (cur_lvl - 1) * 2 + rand(5) - 2)
				lines[i] = string.rep(" ", sp) .. "line_" .. i
			end
		end

		local rnu = (seed % 3 ~= 0)
		local num = (seed % 5 ~= 0)
		local fcol = (seed % 4 == 0) and "0" or "1"
		local max_lvl = (seed % 7 == 0) and (1 + rand(3)) or nil
		local cur_only = (seed % 6 == 0)
		local dis_hl = (seed % 8 == 0) and not cur_only
		local close_lines = { 1 + rand(nlines), 1 + rand(nlines), 1 + rand(nlines) }

		child.lua(string.format([[
			vim.cmd("enew!")
			vim.v.errmsg = ""
			_G._fuzz_overlaps = {}
			_G._fuzz_expr = %s
			vim.api.nvim_buf_set_lines(0, 0, -1, false, %s)
			vim.wo.number = %s
			vim.wo.relativenumber = %s
			vim.wo.foldcolumn = %q
			vim.wo.signcolumn = %q
			vim.wo.foldminlines = %d
			vim.wo.foldmethod = "expr"
			vim.wo.foldexpr = "v:lua._get_fuzz_expr()"
			vim.g.fold_line_max_level = %s
			vim.g.fold_line_current_fold_only = %s
			vim.g.fold_line_disable_cursor_highlight = %s
			vim.cmd("normal! zR")
			for _, l in ipairs(%s) do
				vim.api.nvim_win_set_cursor(0, { l, 0 })
				if vim.fn.foldlevel(".") > 0 and vim.fn.foldclosed(".") == -1 then
					pcall(vim.cmd, "normal! zc")
				end
			end
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.cmd("redraw!")
		]], vim.inspect(exprs), vim.inspect(lines), tostring(num), tostring(rnu), fcol,
			fcol == "0" and "no" or "auto", seed % 2,
			max_lvl and tostring(max_lvl) or "nil", tostring(cur_only), tostring(dis_hl),
			vim.inspect(close_lines)))

		for _, key in ipairs({ "3j", "j", "50%", "j", "k", "G", "3k", "gg" }) do
			child.type_keys(key)
			local res = child.lua_get([[(function()
				local s1 = _G._fuzz_capture_screen()
				local p1 = vim.g.fold_line_profile_last
				vim.cmd("redraw!")
				local s2 = _G._fuzz_capture_screen()
				return {
					errmsg = vim.v.errmsg,
					diff = _G._fuzz_diff_screens(s1, s2),
					overlap = _G._fuzz_overlaps[1],
					oob = p1 and p1.out_of_bounds_foldinfo_requests or 0,
				}
			end)()]])
			if res.errmsg ~= "" then
				failures[#failures + 1] = ("seed %d (%s): errmsg=%s"):format(seed, key, res.errmsg)
			end
			if res.overlap then
				failures[#failures + 1] = ("seed %d (%s): overlap=%s"):format(seed, key, vim.inspect(res.overlap))
			end
			if res.oob > 0 then
				failures[#failures + 1] = ("seed %d (%s): oob=%d"):format(seed, key, res.oob)
			end
			if res.diff then
				failures[#failures + 1] = ("seed %d (%s): screen_diff=%s"):format(seed, key, vim.inspect(res.diff))
			end
		end

		local mismatch = child.lua_get([[(function()
			local total = vim.api.nvim_buf_line_count(0)
			local target = math.max(1, math.floor(total / 2))
			vim.api.nvim_win_set_cursor(0, { target, 0 })
			vim.cmd("normal! zb")
			local m1 = _G._fuzz_capture_marks()
			vim.cmd("normal! zt")
			local m2 = _G._fuzz_capture_marks()
			for lnum, list1 in pairs(m1) do
				local list2 = m2[lnum]
				if list2 and not vim.deep_equal(list1, list2) then
					return { lnum = lnum, zb = list1, zt = list2 }
				end
			end
			return false
		end)()]])
		if mismatch then
			failures[#failures + 1] = ("seed %d: viewport_mismatch=%s"):format(seed, vim.inspect(mismatch))
		end
	end

	eq(failures, {})
end

T["__same_line_buffer_edits_preserve_gutter_lines_and_update_signs"] = function()
	child.lua([[
		vim.o.termguicolors = true
		vim.wo.number = true
		vim.wo.relativenumber = true
		vim.wo.foldcolumn = "1"
		vim.wo.foldenable = true
		vim.wo.foldmethod = "expr"
		_G._toggle_expanded = false
		_G._toggle_foldexpr = function()
			local l = vim.v.lnum
			if l < 3 then
				return "0"
			end
			if l == 3 then
				return ">1"
			end
			if _G._toggle_expanded and l >= 7 then
				return l == 7 and ">2" or "2"
			end
			return "1"
		end
		vim.wo.foldexpr = "v:lua._toggle_foldexpr()"
		vim.wo.foldlevel = 99
		vim.api.nvim_buf_set_lines(0, 0, -1, false, {
			"Head: main",
			"",
			"Staged (3)",
			"M file_1.go",
			"M file_2.go",
			"A file_3.go",
		})
		vim.bo.modifiable = false
		vim.bo.readonly = true
		vim.bo.modified = false
		vim.api.nvim_win_set_cursor(0, { 6, 0 })
		vim.cmd("redraw!")

		vim.keymap.set("n", "=", function()
			_G._toggle_expanded = not _G._toggle_expanded
			vim.cmd("setlocal modifiable noreadonly")
			if _G._toggle_expanded then
				vim.fn.append(6, { "@@ -0,0 +1,3 @@", "+line 1", "+line 2", "+line 3" })
			else
				vim.cmd("silent keepjumps 7,10delete _")
			end
			vim.cmd("setlocal nomodifiable readonly nomodified")
			vim.cmd("6")
		end, { buffer = 0, silent = true })

		_G._read_gutter = function(winid, first_row, last_row)
			winid = winid or vim.api.nvim_get_current_win()
			local wi = vim.fn.getwininfo(winid)[1]
			local col = wi.wincol + wi.textoff - 1
			local chars = {}
			for r = first_row, last_row do
				chars[#chars + 1] = vim.fn.screenstring(wi.winrow + r - 1, col)
			end
			return chars
		end
	]])

	-- Toggle expand then collapse with cursor staying on line 6 (like vim-fugitive `=`).
	child.type_keys("=")
	local expanded = child.lua_get("_G._read_gutter(nil, 3, 10)")
	eq(expanded, { "┌", "│", "│", "│", "│", "│", "│", "└" })

	child.type_keys("=")
	local collapsed = child.lua_get("_G._read_gutter(nil, 3, 6)")
	eq(collapsed, { "┌", "│", "│", "└" })

	-- Without relativenumber, deleting trailing lines must still refresh line 6 from `│` to `└`.
	child.lua([[
		vim.wo.relativenumber = false
		vim.cmd("redraw!")
	]])
	child.type_keys("=")
	child.type_keys("=")
	local collapsed_no_rnu = child.lua_get("_G._read_gutter(nil, 3, 6)")
	eq(collapsed_no_rnu, { "┌", "│", "│", "└" })

	-- Split window displaying the same buffer must also keep its gutter lines intact.
	child.lua([[
		vim.wo.relativenumber = true
		_G._left_win = vim.api.nvim_get_current_win()
		vim.cmd("vsplit")
		_G._right_win = vim.api.nvim_get_current_win()
		vim.cmd("redraw!")
	]])
	child.type_keys("=")
	child.type_keys("=")
	local split_result = child.lua_get([[{
		left = _G._read_gutter(_G._left_win, 3, 6),
		right = _G._read_gutter(_G._right_win, 3, 6),
	}]])
	eq(split_result, {
		left = { "┌", "│", "│", "└" },
		right = { "┌", "│", "│", "└" },
	})
end

return T
