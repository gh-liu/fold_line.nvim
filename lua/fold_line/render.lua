local M = {}

local api = vim.api
local default_empty_fold_info = {
	start = 0,
	level = 0,
	llevel = 0,
	lines = 0,
	start_indent = 0,
}

---@class FoldLineProfile
---@field enabled boolean
---@field start_ns? integer
---@field foldinfo_calls integer
---@field extmark_calls integer
---@field ancestor_hops integer
---@field out_of_bounds_foldinfo_requests integer
---@field indent_bad_growth_count integer
---@field indent_sample_count integer

---@class FoldLineRenderer
---@field ns integer
---@field fold_signs table<string, string>
---@field priority integer
---@field border_shift integer
---@field sign_width integer
---@field extmark_config table<string, any>
---@field empty_fold_info FoldInfo
---@field get_fold_info fun(wp:any, line:integer, indent_cache:table<integer, integer>):FoldInfo
---@field find_window_by_handle fun(winid:integer):any

---@class FoldLineFrame
---@field renderer FoldLineRenderer
---@field winid integer
---@field bufnr integer
---@field toprow integer
---@field botrow integer
---@field leftcol integer
---@field textoff integer
---@field last_line integer
---@field current_fold_only boolean
---@field disable_cursor_highlight boolean
---@field max_level? integer
---@field foldinfos FoldInfo[]
---@field cursor_enclosing_starts table<integer, integer>
---@field flevel_indents table<integer, integer>
---@field profile FoldLineProfile

---@class FoldLineCursor
---@field level integer
---@field start integer

local function should_render_window(winid, bufnr, toprow, botrow)
	return vim.wo[winid].foldenable
		and bufnr == api.nvim_win_get_buf(winid)
		and not vim.g.fold_line_disable
		and not vim.w[winid].fold_line_disable
		and not vim.b[bufnr].fold_line_disable
		and toprow - botrow ~= 0
end

local function new_fold_info_cache(get_fold_info, wp, last_line, empty_fold_info, profile)
	local indent_cache = {} ---@type table<integer, integer>
	local foldinfos = {} ---@type FoldInfo[]
	return setmetatable(foldinfos, {
		__index = function(infos, line)
			if line < 1 or line > last_line then
				profile.out_of_bounds_foldinfo_requests = profile.out_of_bounds_foldinfo_requests + 1
				return empty_fold_info
			end
			if profile.enabled then
				profile.foldinfo_calls = profile.foldinfo_calls + 1
			end
			local info = get_fold_info(wp, line, indent_cache)
			rawset(infos, line, info)
			return info
		end,
	})
end

local function new_frame(renderer, winid, bufnr, toprow, botrow)
	local wp = renderer.find_window_by_handle(winid)
	if wp == nil then
		return nil
	end
	local max_level = tonumber(vim.g.fold_line_max_level)
	if max_level ~= nil and max_level < 1 then
		max_level = nil
	end
	local leftcol = vim.fn.winsaveview().leftcol
	local wininfo = vim.fn.getwininfo(winid)[1]
	local textoff = wininfo and wininfo.textoff or 0
	local last_line = api.nvim_buf_line_count(bufnr)
	---@type FoldLineProfile
	local profile = {
		enabled = vim.g.fold_line_profile == true,
		foldinfo_calls = 0,
		extmark_calls = 0,
		ancestor_hops = 0,
		out_of_bounds_foldinfo_requests = 0,
		indent_bad_growth_count = 0,
		indent_sample_count = 0,
	}
	if profile.enabled then
		profile.start_ns = (vim.uv or vim.loop).hrtime()
	end
	---@type FoldLineFrame
	local frame = {
		renderer = renderer,
		winid = winid,
		bufnr = bufnr,
		toprow = toprow,
		botrow = botrow,
		leftcol = leftcol,
		textoff = textoff,
		last_line = last_line,
		current_fold_only = vim.g.fold_line_current_fold_only == true,
		disable_cursor_highlight = vim.g.fold_line_disable_cursor_highlight == true,
		max_level = max_level,
		profile = profile,
		flevel_indents = {},
		cursor_enclosing_starts = {},
	}
	frame.foldinfos = new_fold_info_cache(renderer.get_fold_info, wp, last_line, renderer.empty_fold_info, profile)
	return frame
end

local function find_enclosing_fold(frame, info, target_level)
	if info.level <= 0 then
		return info
	end
	info = frame.foldinfos[info.start]
	local seen = { [info.start] = true }
	while target_level < info.llevel and info.start > 1 do
		local previous = frame.foldinfos[info.start - 1]
		if previous.level <= 0 or seen[previous.start] then
			break
		end
		seen[previous.start] = true
		info = frame.foldinfos[previous.start]
	end
	return info
end

local function enclosing_fold_start(frame, info, target_level)
	local cache = frame.cursor_enclosing_starts
	local cached = cache[info.start]
	if cached ~= nil then
		return cached
	end
	local ancestor = find_enclosing_fold(frame, info, target_level)
	local start_line = (ancestor.llevel <= target_level and target_level <= ancestor.level) and ancestor.start or 0
	cache[info.start] = start_line
	return start_line
end

local function save_fold_indent(frame, info)
	local level = info.level
	local llevel = info.llevel
	local indent = info.start_indent
	frame.flevel_indents[level] = indent
	if llevel < level then
		local parent_level = llevel - 1
		local parent_indent = frame.flevel_indents[parent_level]
		if parent_level >= 1 and parent_indent == nil and info.start > 1 then
			local parent = find_enclosing_fold(frame, frame.foldinfos[info.start - 1], parent_level)
			if parent.level > 0 and parent.llevel <= parent_level then
				parent_indent = parent.start_indent
			end
		end
		parent_indent = parent_indent or 0
		local delta = indent - parent_indent
		local denom = level - parent_level
		local unit = delta / denom
		frame.profile.indent_sample_count = frame.profile.indent_sample_count + 1
		if delta < denom then
			frame.profile.indent_bad_growth_count = frame.profile.indent_bad_growth_count + 1
		end
		-- Share available columns when indentation cannot fit every level instead
		-- of pushing additional fold signs into source text.
		for i = llevel, level - 1 do
			frame.flevel_indents[i] = parent_indent + math.ceil((i - parent_level) * unit)
		end
	end
end

local function warm_fold_indents(frame)
	local info = frame.foldinfos[frame.toprow + 1]
	if info.level <= 0 then
		return
	end
	-- foldinfo.llevel is only meaningful on the fold's start line (0 on interior lines).
	info = frame.foldinfos[info.start]
	local ancestry = { info }
	local seen = { [info.start] = true }
	local needed_level = info.llevel - 1
	local cur = info
	while needed_level >= 1 and cur.start > 1 do
		frame.profile.ancestor_hops = frame.profile.ancestor_hops + 1
		cur = frame.foldinfos[cur.start - 1]
		if cur.level <= 0 or seen[cur.start] then
			break
		end
		cur = frame.foldinfos[cur.start]
		seen[cur.start] = true
		if cur.llevel <= needed_level then
			ancestry[#ancestry + 1] = cur
			needed_level = cur.llevel - 1
		end
	end
	for i = #ancestry, 1, -1 do
		save_fold_indent(frame, ancestry[i])
	end
end

local function close_sign(signs, i_level, info)
	if info.level - 1 == i_level then
		return signs.f_close
	end
	if info.level == 1 then
		return signs.f_top_close
	end
end

local function open_start_sign(signs, i_level, line, info)
	if line == 1 then
		return info.lines > 0 and "" or signs.f_open
	end
	local sign
	if line == info.start then
		if info.llevel <= i_level and i_level <= info.level then
			sign = signs.f_open
		end
		sign = (info.lines > 0 and sign) and "" or sign
	end
	return sign
end

local function open_end_sign(frame, i_level, line, info, next_info)
	local signs = frame.renderer.fold_signs
	if info.lines > 0 and i_level < info.level - 1 then
		line = info.start + info.lines - 1
		info = frame.foldinfos[line]
		next_info = line < frame.last_line and frame.foldinfos[line + 1] or frame.renderer.empty_fold_info
	end
	if line == frame.last_line then
		return signs.f_end
	end
	if next_info.level < info.level then
		local start = next_info.level + 1
		if next_info.start == line + 1 then
			start = next_info.llevel
		end
		if start <= i_level and i_level <= info.level then
			return signs.f_end
		end
	elseif next_info.level == info.level and info.start < next_info.start then
		if next_info.llevel <= i_level and i_level <= next_info.level then
			return signs.f_end
		end
	elseif next_info.level > info.level then
		if next_info.llevel <= i_level and i_level <= info.level then
			return signs.f_end
		end
	end
	return nil
end

local function fold_sign(frame, i_level, line, info, next_info)
	local start_sign = open_start_sign(frame.renderer.fold_signs, i_level, line, info)
	local end_sign = open_end_sign(frame, i_level, line, info, next_info)
	if start_sign and end_sign then
		return ""
	end
	return start_sign or end_sign
end

local function capture_cursor_fold(frame)
	if frame.disable_cursor_highlight then
		return nil
	end
	local line = vim.fn.line(".")
	local info = frame.foldinfos[line]
	if info.level <= 0 then
		return nil
	end
	if info.lines > 0 then
		if info.level <= 1 then
			return nil
		end
		local parent = find_enclosing_fold(frame, info, info.level - 1)
		return {
			level = info.level - 1,
			start = parent.start,
		}
	end
	return {
		level = info.level,
		start = info.start,
	}
end

local function is_cursor_fold(frame, cursor, i_level, info)
	if not cursor or i_level ~= cursor.level or info.start < cursor.start then
		return false
	end
	if info.level == cursor.level then
		return info.start == cursor.start
	end
	return enclosing_fold_start(frame, info, cursor.level) == cursor.start
end

local function get_line_indent_limit(bufnr, row, line)
	local text = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
	if not text then
		return math.huge
	end
	local first_non_blank = text:find("%S")
	if not first_non_blank then
		return math.huge
	end
	if not text:sub(1, first_non_blank - 1):find("\t", 1, true) then
		return first_non_blank - 1
	end
	return vim.fn.indent(line)
end

local function render_rows(frame, cursor)
	local renderer = frame.renderer
	local signs = renderer.fold_signs
	local extmark_config = renderer.extmark_config
	local virt_text = extmark_config.virt_text[1]
	local row = frame.toprow
	while row <= frame.botrow do
		local skip_rows = 1
		local line = row + 1
		if line > frame.last_line then
			break
		end
		local info = frame.foldinfos[line]
		if info and info.level > 0 then
			local next_info = line < frame.last_line and frame.foldinfos[line + 1] or renderer.empty_fold_info
			local is_closed = info.lines > 0
			local closed_end_line
			local indent_limit
			if is_closed then
				skip_rows = info.lines
				closed_end_line = line + info.lines - 1
			else
				indent_limit = get_line_indent_limit(frame.bufnr, row, line)
			end
			local to_level = info.level
			if frame.max_level ~= nil and frame.max_level < to_level then
				to_level = frame.max_level
			end
			if line == info.start then
				save_fold_indent(frame, info)
			end
			for i_level = 1, to_level do
				local target_indent = frame.flevel_indents[i_level] or 0
				local raw_col = target_indent - frame.leftcol
				local col = raw_col + renderer.border_shift
				local can_draw = raw_col >= 0
					and (is_closed or (col >= -frame.textoff and target_indent <= indent_limit))
				if can_draw then
					local sign = is_closed and close_sign(signs, i_level, info)
					if sign and sign == signs.f_close then
						if open_start_sign(signs, i_level, line, info) then
							sign = signs.f_open_start_close
						else
							local after = closed_end_line + 1
							local after_info = after <= frame.last_line and frame.foldinfos[after] or renderer.empty_fold_info
							if open_end_sign(frame, i_level, closed_end_line, frame.foldinfos[closed_end_line], after_info) then
								sign = signs.f_open_end_close
							end
						end
					end
					sign = sign or fold_sign(frame, i_level, line, info, next_info) or signs.f_sep
					if sign ~= "" then
						local current = false
						if cursor and is_cursor_fold(frame, cursor, i_level, info) then
							virt_text[2] = "FoldLineCurrent"
							extmark_config.priority = renderer.priority + 1
							current = true
						else
							virt_text[2] = "FoldLine"
							extmark_config.priority = renderer.priority
						end
						if not frame.current_fold_only or current then
							virt_text[1] = sign
							extmark_config.virt_text_win_col = col
							api.nvim_buf_set_extmark(frame.bufnr, renderer.ns, row, 0, extmark_config)
							if frame.profile.enabled then
								frame.profile.extmark_calls = frame.profile.extmark_calls + 1
							end
						end
					end
				end
			end
		end
		row = row + skip_rows
	end
end

local function publish_profile(frame)
	if not frame.profile.enabled then
		return
	end
	local p = frame.profile
	vim.g.fold_line_profile_last = {
		winid = frame.winid,
		bufnr = frame.bufnr,
		toprow = frame.toprow,
		botrow = frame.botrow,
		elapsed_ns = (vim.uv or vim.loop).hrtime() - p.start_ns,
		foldinfo_calls = p.foldinfo_calls,
		extmark_calls = p.extmark_calls,
		leftcol = frame.leftcol,
		last_line = frame.last_line,
		max_level = frame.max_level,
		disable_cursor_highlight = frame.disable_cursor_highlight,
		current_fold_only = frame.current_fold_only,
		indent_sample_count = p.indent_sample_count,
		indent_bad_growth_count = p.indent_bad_growth_count,
		ancestor_hops = p.ancestor_hops,
		out_of_bounds_foldinfo_requests = p.out_of_bounds_foldinfo_requests,
	}
end

---@param opts table
---@return fun(_, winid:integer, bufnr:integer, toprow:integer, botrow:integer)
function M.create_on_win(opts)
	local config = opts.config
	---@type FoldLineRenderer
	local renderer = {
		ns = opts.ns,
		fold_signs = config.fold_signs,
		priority = config.priority,
		border_shift = config.border_shift,
		sign_width = config.sign_width or 1,
		extmark_config = config.extmark_config,
		empty_fold_info = opts.empty_fold_info or default_empty_fold_info,
		get_fold_info = opts.get_fold_info,
		find_window_by_handle = opts.find_window_by_handle,
	}
	return function(_, winid, bufnr, toprow, botrow)
		if not should_render_window(winid, bufnr, toprow, botrow) then
			return
		end
		api.nvim_win_call(winid, function()
			local frame = new_frame(renderer, winid, bufnr, toprow, botrow)
			if not frame then
				return
			end
			warm_fold_indents(frame)
			local cursor = capture_cursor_fold(frame)
			render_rows(frame, cursor)
			publish_profile(frame)
		end)
	end
end

return M
