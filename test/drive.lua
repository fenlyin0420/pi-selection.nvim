-- Drive pi-selection.nvim in a headless Neovim and dump the resulting state file.
-- Usage: nvim --headless --clean -l test/drive.lua <scenario> <state_file>
vim.opt.rtp:prepend(vim.fn.getcwd())

local scenario = _G.arg[1]
-- No second argument: write to the real state file pi-selection reads.
local state_file = _G.arg[2] and vim.fn.fnamemodify(_G.arg[2], ":p") or nil

require("pi-selection").setup({ debounce_ms = 10, state_file = state_file })

local function keys(sequence)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(sequence, true, false, true), "x", false)
end

-- Headless Neovim does not deliver CursorMoved, so scenarios end with an explicit write.
-- ModeChanged and the mark capture it depends on are exercised for real.
local function settle()
	vim.wait(100)
	require("pi-selection").write()
	vim.wait(100)
end

local function select_lines(first, last)
	vim.api.nvim_win_set_cursor(0, { first, 0 })
	keys("V" .. (last - first) .. "j<Esc>")
end

vim.cmd("edit " .. vim.fn.fnamemodify("test/fixture/src/main.py", ":p"))

if scenario == "linewise" then
	select_lines(4, 6)
elseif scenario == "visual-mode" then
	-- Still in Visual mode: /selection has to see the live range, not the cursor line.
	vim.api.nvim_win_set_cursor(0, { 4, 0 })
	keys("V2j")
elseif scenario == "charwise" then
	vim.api.nvim_win_set_cursor(0, { 4, 4 })
	keys("vll<Esc>")
elseif scenario == "held" then
	-- The selection survives leaving Visual mode while the cursor stays inside it.
	select_lines(4, 6)
	vim.api.nvim_win_set_cursor(0, { 5, 0 })
elseif scenario == "moved-away" then
	-- Moving out of the selection drops it back to the cursor line.
	select_lines(4, 6)
	keys("13G")
elseif scenario == "edited" then
	-- Editing the buffer drops the selection.
	select_lines(4, 6)
	keys("ggOimport sys<Esc>")
elseif scenario == "e2e" then
	-- Feed the state to pi-selection's real /selection handler.
	select_lines(4, 6)
	settle()
	print(vim.fn.system({ "node", "test/consume.mts", "test/fixture" }))
	vim.cmd("qa!")
	return
elseif scenario == "terminal-buffer" then
	-- A terminal or scratch buffer must not overwrite the file state.
	select_lines(4, 6)
	settle()
	local target = state_file or require("pi-selection").state_path()
	local before = table.concat(vim.fn.readfile(target), "\n")
	vim.cmd("enew")
	vim.bo.buftype = "nofile"
	settle()
	local after = vim.fn.filereadable(target) == 1 and table.concat(vim.fn.readfile(target), "\n") or "missing"
	print(after == before and "unchanged" or "OVERWRITTEN")
	print(after)
	vim.cmd("qa!")
	return
end

-- VimLeavePre removes the state file this session owns, so read it before quitting.
settle()
local target = state_file or require("pi-selection").state_path()
print(vim.fn.filereadable(target) == 1 and table.concat(vim.fn.readfile(target), "\n") or "missing")
vim.cmd("qa!")
