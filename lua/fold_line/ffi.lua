local M = {}

local ffi = require("ffi")

local function safe_cdef(type_name, decl)
	if type_name and pcall(ffi.typeof, type_name) then
		return
	end
	pcall(ffi.cdef, decl)
end

safe_cdef("Error", [[
	typedef struct {
		int type;
		char *msg;
	} Error;
]])
safe_cdef("win_T", [[
	typedef struct {} win_T;
]])
safe_cdef("foldinfo_T", [[
	typedef struct {
		int start;  // line number where deepest fold starts
		int level;  // fold level, when zero other fields are invalid
		int llevel; // lowest level that starts in v:lnum
		int lines;  // number of lines from v:lnum to end of closed fold
	} foldinfo_T;
]])
safe_cdef(nil, [[
	foldinfo_T fold_info(win_T* wp, int lnum);
	win_T *find_window_by_handle(int Window, Error *err);
]])

local indent = vim.fn.indent

---@alias FoldInfo {start:number, level:number, llevel:number, lines:number, start_indent:number}

---@type FoldInfo
M.EMPTY_FOLD_INFO = {
	start = 0,
	level = 0,
	llevel = 0,
	lines = 0,
	start_indent = 0,
}

---@param wp userdata
---@param lnum integer
---@param indent_cache table<integer, integer>
---@return FoldInfo
function M.get_fold_info(wp, lnum, indent_cache)
	local foldinfo = ffi.C.fold_info(wp, lnum)
	if foldinfo.level <= 0 or foldinfo.start <= 0 then
		return M.EMPTY_FOLD_INFO
	end

	local start_indent = indent_cache[foldinfo.start]
	if start_indent == nil then
		-- vim.fn.indent() reads from the current window/buffer; callers must run inside nvim_win_call.
		start_indent = indent(foldinfo.start)
		indent_cache[foldinfo.start] = start_indent
	end
	return {
		start = foldinfo.start,
		level = foldinfo.level,
		llevel = foldinfo.llevel,
		lines = foldinfo.lines,
		start_indent = start_indent, -- indent of start line
	} ---@type FoldInfo
end

---@param winid integer
---@return userdata?
function M.find_window_by_handle(winid)
	local wp = ffi.C.find_window_by_handle(winid, ffi.new("Error"))
	if wp == nil then
		return nil
	end
	return wp
end

return M
