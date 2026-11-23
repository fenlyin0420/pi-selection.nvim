-- Publish the active Neovim buffer, cursor and visual selection to the state file that
-- pi-selection (`/selection`) and `active-context-mcp` read:
--   <tmpdir>/active-context-mcp/active-context.json
--
-- Schema `active-context-mcp/v1`, everything 1-based (characters too, as the VS Code
-- extension reports them). Whichever editor writes last owns the file.

local M = {}

local uv = vim.uv or vim.loop

local DEFAULTS = {
	-- Coalesce bursts of cursor moves before touching the filesystem.
	debounce_ms = 100,
	-- Append every decision to <state dir>/pi-selection.log, for reporting a wrong range.
	debug = false,
	-- Override the state file path (tests, or a second state file of your own).
	state_file = nil,
}

local config = vim.tbl_extend("force", DEFAULTS, {})
local timer
local last_updated_at
-- A visual selection survives leaving Visual mode until the cursor moves out of it, the
-- buffer changes, another selection starts, or another buffer is entered.
local held

local VISUAL_MODES = { v = true, V = true, ["\22"] = true, s = true, S = true, ["\19"] = true }

local function is_visual(mode)
	return VISUAL_MODES[(mode or ""):sub(1, 1)] == true
end

local function is_file_buffer(buf)
	return vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= ""
end

function M.state_path()
	if config.state_file then
		return config.state_file
	end
	return vim.fs.joinpath(uv.os_tmpdir(), "active-context-mcp", "active-context.json")
end

local function iso_now()
	return os.date("!%Y-%m-%dT%H:%M:%S.000Z")
end

--- Append one JSON line to the diagnostic log when `debug` is on.
local function log(event, fields)
	if not config.debug then
		return
	end
	local path = vim.fs.joinpath(vim.fs.dirname(M.state_path()), "pi-selection.log")
	if (uv.fs_stat(path) or {}).size and uv.fs_stat(path).size > 256 * 1024 then
		uv.fs_unlink(path)
	end
	fields.event = event
	fields.at = iso_now()
	local fd = uv.fs_open(path, "a", 420)
	if not fd then
		return
	end
	uv.fs_write(fd, vim.json.encode(fields) .. "\n", -1)
	uv.fs_close(fd)
end

local function relative_to(root, file)
	root = root:gsub("/+$", "")
	if root == "" then
		return nil
	end
	if file:sub(1, #root + 1) == root .. "/" then
		return file:sub(#root + 2)
	end
	return nil
end

local function line_text(buf, line)
	local count = vim.api.nvim_buf_line_count(buf)
	if line < 1 or line > count then
		return nil
	end
	return (vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1])
end

local function clamp_char(buf, line, char)
	local text = line_text(buf, line)
	return math.min(char, (text and #text or 0) + 1)
end

--- The Visual selection that is still open: reading it from the marks is not possible
--- before Visual mode ends, so the anchor (`v`) and the cursor are compared directly.
local function visual_range(buf)
	local kind = vim.fn.mode():sub(1, 1)
	if not VISUAL_MODES[kind] then
		return nil
	end
	local anchor = vim.fn.getpos("v")
	if anchor[2] == 0 then
		return nil
	end

	local cursor = vim.api.nvim_win_get_cursor(0)
	local first = { anchor[2], anchor[3] }
	local last = { cursor[1], cursor[2] + 1 }
	if last[1] < first[1] or (last[1] == first[1] and last[2] < first[2]) then
		first, last = last, first
	end

	local start_char, end_line, end_char
	if kind == "V" or kind == "S" then
		-- Whole lines end at column 0 of the line after the block, so pi-selection reads
		-- the true last line (it subtracts one for an end at character 1).
		start_char = 1
		end_line = last[1] + 1
		end_char = 1
	else
		start_char = clamp_char(buf, first[1], first[2])
		end_line = last[1]
		end_char = clamp_char(buf, last[1], last[2] + 1)
	end

	return {
		start_line = first[1],
		start_char = start_char,
		end_line = end_line,
		end_char = end_char,
		active_line = math.min(last[1], vim.api.nvim_buf_line_count(buf)),
	}
end

--- The Visual selection the user last left: only the buffer and its changedtick are
--- remembered. The '< and '> marks are read when the state is written, which is at most one
--- debounce window later, so nothing can be captured from marks that are still being moved.
local function held_range(buf)
	if not held then
		return nil, "no selection recorded"
	end
	if held.buf ~= buf or vim.api.nvim_get_current_buf() ~= buf then
		return nil, "recorded for another buffer"
	end
	if vim.api.nvim_buf_get_changedtick(buf) ~= held.tick then
		return nil, "buffer changed since the selection"
	end

	local start = vim.fn.getpos("'<")
	local stop = vim.fn.getpos("'>")
	if start[2] == 0 or stop[2] == 0 then
		return nil, "marks empty"
	end

	local start_line, stop_line = start[2], stop[2]
	local start_char, stop_char
	if held.kind == "V" then
		-- Whole lines end at column 0 of the line after the block, so pi-selection reads
		-- the true last line (it subtracts one for an end at character 1).
		start_char = 1
		stop_line = stop_line + 1
		stop_char = 1
	else
		start_char = clamp_char(buf, start_line, start[3])
		stop_char = clamp_char(buf, stop_line, stop[3] + 1)
	end

	-- The range is only still the user's selection while the cursor sits inside it.
	local active_line = math.min(stop_line - (held.kind == "V" and 1 or 0), vim.api.nvim_buf_line_count(buf))
	local line = vim.api.nvim_win_get_cursor(0)[1]
	if line < start_line or line > active_line then
		return nil, ("cursor on line %d is outside %d..%d"):format(line, start_line, active_line)
	end

	return {
		start_line = start_line,
		start_char = start_char,
		end_line = stop_line,
		end_char = stop_char,
		active_line = active_line,
	}
end

local function remember_selection(buf)
	held = {
		buf = buf,
		kind = vim.fn.visualmode(),
		tick = vim.api.nvim_buf_get_changedtick(buf),
	}
end

local function build()
	local buf = vim.api.nvim_get_current_buf()
	local path = vim.api.nvim_buf_get_name(buf)
	local cwd = vim.fn.getcwd()
	local selection, reason = visual_range(buf)
	if not selection then
		selection, reason = held_range(buf)
	end
	log("write", {
		file = path,
		tick = vim.api.nvim_buf_get_changedtick(buf),
		cursor = vim.api.nvim_win_get_cursor(0),
		marks = { vim.fn.getpos("'<"), vim.fn.getpos("'>") },
		held = held and { buf = held.buf, kind = held.kind, tick = held.tick } or vim.NIL,
		reason = reason or vim.NIL,
	})


	if selection then
		local line = selection.active_line
		return {
			schema = "active-context-mcp/v1",
			workspace = cwd,
			file = path,
			relativeFile = relative_to(cwd, path) or vim.NIL,
			cursor = { line = line, character = clamp_char(buf, line, selection.end_char) },
			activeLineText = line_text(buf, line) or vim.NIL,
			selection = {
				startLine = selection.start_line,
				startCharacter = selection.start_char,
				endLine = selection.end_line,
				endCharacter = selection.end_char,
			},
			updatedAt = iso_now(),
		}
	end

	local position = vim.api.nvim_win_get_cursor(0)
	-- A buffer that has not been loaded yet reports line 0; the schema is 1-based.
	local line = math.max(position[1], 1)
	local char = math.max(position[2], 0) + 1
	return {
		schema = "active-context-mcp/v1",
		workspace = cwd,
		file = path,
		relativeFile = relative_to(cwd, path) or vim.NIL,
		cursor = { line = line, character = char },
		activeLineText = line_text(buf, line) or vim.NIL,
		-- An empty range: pi-selection falls back to the cursor line.
		selection = { startLine = line, startCharacter = char, endLine = line, endCharacter = char },
		updatedAt = iso_now(),
	}
end

local function write_state(state)
	local path = M.state_path()
	vim.fn.mkdir(vim.fs.dirname(path), "p")

	local payload = vim.json.encode(state) .. "\n"
	local tmp = ("%s.%d.tmp"):format(path, uv.os_getpid())
	local fd = uv.fs_open(tmp, "w", 420)
	if not fd then
		return false
	end
	uv.fs_write(fd, payload, 0)
	uv.fs_close(fd)
	uv.fs_rename(tmp, path)

	last_updated_at = state.updatedAt
	return true
end

--- Write the current editor state now.
function M.write()
	local buf = vim.api.nvim_get_current_buf()
	if not is_file_buffer(buf) then
		-- A terminal or scratch buffer (the pi pane itself, a floating terminal) says
		-- nothing about the file you are working on: keep the previous state.
		return
	end
	write_state(build())
end

local function schedule()
	timer:stop()
	timer:start(config.debounce_ms, 0, vim.schedule_wrap(M.write))
end

local function remove_state()
	local path = M.state_path()
	local fd = uv.fs_open(path, "r", 438)
	if not fd then
		return
	end
	local stat = uv.fs_fstat(fd)
	local data = stat and uv.fs_read(fd, stat.size, 0) or nil
	uv.fs_close(fd)

	local ok, state = pcall(vim.json.decode, data or "")
	-- Only remove the file if this session is still its owner.
	if ok and state and state.updatedAt == last_updated_at then
		uv.fs_unlink(path)
	end
end

--- What the plugin would write right now, for diagnosing "it shows the wrong lines".
function M.status()
	local path = M.state_path()
	print(("pi-selection: %s (%s)"):format(path, uv.fs_stat(path) and "written" or "missing"))

	local buf = vim.api.nvim_get_current_buf()
	print(("buffer: %s buftype=%q"):format(vim.api.nvim_buf_get_name(buf), vim.bo[buf].buftype))
	print(("cursor: %s"):format(vim.inspect(vim.api.nvim_win_get_cursor(0))))
	print(("marks: '< %s '> %s"):format(vim.inspect(vim.fn.getpos("'<")), vim.inspect(vim.fn.getpos("'>"))))
	if held then
		print(("held: buf=%d kind=%q tick=%d (buffer tick %d)"):format(
			held.buf, held.kind, held.tick, vim.api.nvim_buf_get_changedtick(buf)))
	else
		print("held: none")
	end
	local range = is_file_buffer(buf) and (visual_range(buf) or held_range(buf))
	print(("would write: %s"):format(range and ("lines %d..%d"):format(range.start_line, range.end_line) or "cursor line only"))
end

function M.setup(opts)
	config = vim.tbl_extend("force", DEFAULTS, opts or {})
	timer = timer or uv.new_timer()

	local group = vim.api.nvim_create_augroup("PiSelection", { clear = true })

	local function on(events, callback)
		vim.api.nvim_create_autocmd(events, { group = group, pattern = "*", callback = callback })
	end

	on({ "CursorMoved", "CursorMovedI", "BufEnter", "BufWritePost" }, schedule)

	on({ "TextChanged", "TextChangedI", "TextChangedP" }, function()
		-- held_range() invalidates a range whose buffer changed via changedtick, so an edit
		-- only needs a rewrite here. Clearing `held` outright would drop a selection held in
		-- another buffer, and terminal output raises TextChanged constantly.
		schedule()
	end)

	on("ModeChanged", function()
		local old_mode = (vim.v.event or {}).old_mode
		local new_mode = (vim.v.event or {}).new_mode
		log("mode", { old = old_mode, new = new_mode })
		if is_visual(new_mode) then
			-- A new selection is being made: forget the previous one.
			held = nil
			return
		end
		if not is_visual(old_mode) then
			-- Insert mode, operator pending, cmdline: there is no selection to capture.
			return
		end
		-- Leaving Visual mode. Neovim has already moved the '< and '> marks, so the range
		-- is readable right here; deferring would let the next keystrokes shift it.
		local buf = vim.api.nvim_get_current_buf()
		if is_file_buffer(buf) then
			remember_selection(buf)
			schedule()
		end
	end)

	on("VimLeavePre", remove_state)

	vim.api.nvim_create_user_command("PiSelection", function()
		M.write()
		M.status()
	end, { desc = "Write the Neovim editor state for pi-selection now" })

	M.write()
	return M
end

return M
