-- Finds the [start, end] line numbers (1-indexed, inclusive) of the
-- "paragraph" (contiguous non-blank block of lines) that `lnum` sits in.
local function get_paragraph_bounds(lines, lnum)
	local start_l = lnum
	while start_l > 1 and lines[start_l - 1] ~= "" do
		start_l = start_l - 1
	end

	local end_l = lnum
	local n = #lines
	while end_l < n and lines[end_l + 1] ~= "" do
		end_l = end_l + 1
	end

	return start_l, end_l
end

-- Looks for a block shaped like:
--   (
--     "domain.in",
--     Vector(
-- Returns the matched name (e.g. "domain.in") and the line index of the
-- opening "(" if found within [start_l, end_l].
local function find_domain_name(lines, start_l, end_l)
	for i = start_l, end_l - 2 do
		if lines[i]:match("^%s*%(%s*$") then
			local name = lines[i + 1]:match('^%s*"([^"]*)",%s*$')
			if name and lines[i + 2]:match("^%s*Vector%(%s*$") then
				return name, i
			end
		end
	end
	return nil, nil
end

-- Escapes Lua pattern special characters in `s` so it can be used literally
-- inside a pattern.
local function escape_pattern(s)
	return (s:gsub("[%(%)%.%%%+%-%*%?%[%]%^%$]", "%%%1"))
end

-- Looks (within [start_l, end_l]) for an entry shaped like:
--     (
--       "<label>",
--       Vector(
--         ...
--       )
-- The "<label>", and Vector( may also be collapsed onto the same line (with
-- or without a leading "("), the whole thing (including Vector's contents)
-- may be fully collapsed onto a single line, and the Vector(...) may be
-- empty. Returns everything inside the Vector(...) as a string (or nil if
-- not found).
local function find_vector_content(lines, start_l, end_l, label)
	local esc_label = escape_pattern(label)
	local label_pat = '"' .. esc_label .. '",%s*'

	for i = start_l, end_l do
		local line = lines[i]

		-- Fully inline: ("label", Vector(...)),  /  "label", Vector(...)
		local inline = line:match(label_pat .. "Vector%((.-)%)%)?,?%s*$")
		if inline then
			return inline
		end

		-- Label and "Vector(" open on this same line, contents follow on
		-- subsequent lines, closed by ")" or "))," on its own line.
		if line:match(label_pat .. "Vector%(%s*$") then
			local content = {}
			local j = i + 1
			while j <= end_l do
				if lines[j]:match("^%s*%)%)?,?%s*$") then
					break
				end
				table.insert(content, lines[j])
				j = j + 1
			end
			return table.concat(content, "\n")
		end

		-- Original shape: label alone on its own line, "Vector(" on the next.
		local name = line:match('^%s*"([^"]*)",%s*$')
		if name == label then
			local vec_line = i + 1
			if vec_line > end_l then
				return nil
			end

			local vec_inline = lines[vec_line]:match("^%s*Vector%((.-)%)%)?,?%s*$")
			if vec_inline then
				return vec_inline
			end

			if lines[vec_line]:match("^%s*Vector%(%s*$") then
				local content = {}
				local j = vec_line + 1
				while j <= end_l do
					if lines[j]:match("^%s*%)%)?,?%s*$") then
						break
					end
					table.insert(content, lines[j])
					j = j + 1
				end
				return table.concat(content, "\n")
			end
		end
	end
	return nil
end

-- Ensures `content` (the text pulled from inside a Vector(...)) ends with a
-- trailing comma after its last item. Leaves any trailing whitespace/newlines
-- in place, and leaves empty/blank content untouched.
local function ensure_trailing_comma(content)
	if not content then
		return content
	end

	local body, trailing = content:match("^(.-)(%s*)$")
	if body == "" then
		return content
	end

	if body:sub(-1) ~= "," then
		body = body .. ","
	end

	return body .. trailing
end

-- Searches (from the cursor, forward if `forward` is true / backward if
-- false) for the *next* "domain" block (always skipping past the paragraph
-- the cursor currently sits in), copies its name to the system clipboard,
-- and copies the contents of its "Missed Doms" Vector(...) into the unnamed
-- (yank) register.
--
-- If a line starting with "sbt:fpFinder>" is encountered before a domain
-- block is found, the cursor is moved there (and the window scrolled) and
-- the search stops without copying anything.
local function copyDomainInfo(id, forward)
	if not (id and vim.api.nvim_buf_is_valid(id)) then
		return
	end

	vim.api.nvim_buf_call(id, function()
		local lines = vim.api.nvim_buf_get_lines(id, 0, -1, false)
		local cur_lnum = vim.api.nvim_win_get_cursor(0)[1]

		local step = forward and 1 or -1
		local s, e = get_paragraph_bounds(lines, cur_lnum)
		local lnum = (forward and e or s) + step

		local name, block_start, block_end

		while lnum >= 1 and lnum <= #lines do
			local line = lines[lnum]

			if vim.startswith(line, "sbt:fpFinder>") then
				vim.api.nvim_win_set_cursor(0, { lnum, 0 })
				vim.cmd("normal! zt")
				vim.notify("Reached sbt:fpFinder> prompt", vim.log.levels.INFO)
				return
			end

			if line == "" then
				lnum = lnum + step
			else
				local ps, pe = get_paragraph_bounds(lines, lnum)
				name = select(1, find_domain_name(lines, ps, pe))
				if name then
					block_start, block_end = ps, pe
					break
				end
				lnum = (forward and pe or ps) + step
			end
		end

		if not name then
			vim.notify("No domain block found", vim.log.levels.WARN)
			return
		end

		-- Move the cursor to the start of the matched paragraph and scroll it
		-- to the top of the window.
		vim.api.nvim_win_set_cursor(0, { block_start, 0 })
		vim.cmd("normal! zt")

		vim.fn.setreg("+", name)

		local vec_content = ensure_trailing_comma(find_vector_content(lines, block_start, block_end, "Missed Doms"))
		local count = 0
		if vec_content then
			for _ in vec_content:gmatch('"[^"]*"') do
				count = count + 1
			end
		end
		vim.fn.setreg('"', vec_content or "")

		vim.notify(("Copied domain %q to clipboard and %d Missed Doms entries to yank register"):format(name, count))
	end)
end

return {
	"akinsho/toggleterm.nvim",
	dependencies = {
		"nvim-neo-tree/neo-tree.nvim", -- makes sure that this loads after Neo-tree.
	},
	event = "VeryLazy",
	config = function()
		local events = require("neo-tree.events")

		-- Right-term width is controlled by edgy (`options.right.size` in edgy.lua).
		require("toggleterm").setup({
			auto_scroll = false, -- don't jump to bottom on output while reading scrollback
			shell = "fish", -- nvim's 'shell' is bash; keep terminals on fish
			on_close = function()
				events.fire_event(events.GIT_EVENT)
			end,
		})

		local term = require("toggleterm.terminal").Terminal

		local lazygit = term:new({ cmd = "lazygit", hidden = true, direction = "float" })
		local termFloat = term:new({ hidden = true, direction = "float" })
		-- newline_chr = "": the run commands below add their own "\n"
		local function newRightTerm()
			return term:new({ hidden = true, direction = "vertical", newline_chr = "" })
		end
		local termRight = newRightTerm()

		-- Expose terminals globally for use in other configs (like edgy)
		_G.my_terminals = {
			lazygit = lazygit,
			float = termFloat,
			right = termRight,
		}

		local set = vim.keymap.set

		set("n", "<leader>pb", function()
			copyDomainInfo(termRight.bufnr, false)
		end, { desc = "Copy domain name/Missed Doms (search backward)" })

		set("n", "<leader>pf", function()
			copyDomainInfo(termRight.bufnr, true)
		end, { desc = "Copy domain name/Missed Doms (search forward)" })

		for _, key in ipairs({ "<C-.>", "\\tt" }) do
			set({ "n", "t" }, key, function()
				termFloat:toggle()
			end, { desc = "Toggle floating terminal" })
		end

		for _, key in ipairs({ "<C-g>", "\\tg" }) do
			set({ "n", "t" }, key, function()
				lazygit:toggle()
				events.fire_event(events.GIT_EVENT)
			end, { desc = "Toggle lazygit" })
		end

		set({ "n", "t" }, "<S-Esc>", "<C-\\><C-n>", { desc = "Leave terminal mode" })

		local save = function()
			vim.api.nvim_command([[update]])
		end

		-- `wincmd p` (toggleterm's goto_previous) is unreliable here: the "previous" window
		-- is often a closed float or the Outline pane (edgy refocuses it on terminal enter).
		-- Track the last real editing window instead.
		local function isMainWin(win)
			if not (win and vim.api.nvim_win_is_valid(win)) then
				return false
			end
			local buf = vim.api.nvim_win_get_buf(win)
			return vim.api.nvim_win_get_config(win).relative == "" and vim.bo[buf].buftype == ""
		end

		local lastMainWin = nil
		vim.api.nvim_create_autocmd("WinLeave", {
			group = vim.api.nvim_create_augroup("rightTermLastMainWin", { clear = true }),
			callback = function()
				local win = vim.api.nvim_get_current_win()
				if isMainWin(win) then
					lastMainWin = win
				end
			end,
		})

		local function goToMainWin()
			if isMainWin(lastMainWin) then
				vim.api.nvim_set_current_win(lastMainWin)
				return
			end
			for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
				if isMainWin(win) then
					vim.api.nvim_set_current_win(win)
					return
				end
			end
			vim.cmd("wincmd p")
		end

		local zoom = { on = false, win = nil, prev = nil, splitHidden = false }

		local function zoomVisible()
			return zoom.win ~= nil and vim.api.nvim_win_is_valid(zoom.win)
		end

		-- Open the right term (if hidden) without moving focus away from the current window.
		local function ensureRightOpen()
			if termRight:is_open() or zoomVisible() then
				return
			end
			local win = vim.api.nvim_get_current_win()
			termRight:open()
			if vim.api.nvim_win_is_valid(win) and win ~= vim.api.nvim_get_current_win() then
				vim.api.nvim_set_current_win(win)
				-- toggleterm may have queued a startinsert for the terminal; cancel it so it
				-- doesn't land in the window we just returned to.
				vim.schedule(function()
					vim.cmd("stopinsert")
				end)
			end
		end

		-- Temporarily "zoom" the right term: show its buffer in a large float on top of
		-- the layout. While zoom mode is on, <C-,> hides/shows the float instead of
		-- jumping to the split.
		-- Neovim sizes a terminal's pty to the max width/height of all windows showing it,
		-- so the (taller) edgy split is hidden while the float is up; otherwise TUIs get
		-- the split's height and their top rows are cut off in the float.
		local function restoreSplit()
			if not zoom.splitHidden then
				return
			end
			zoom.splitHidden = false
			if termRight.bufnr and vim.api.nvim_buf_is_valid(termRight.bufnr) then
				ensureRightOpen()
			end
		end

		local function showZoom()
			local cur = vim.api.nvim_get_current_win()
			if cur ~= zoom.win then
				zoom.prev = cur
			end
			if not (termRight.bufnr and vim.api.nvim_buf_is_valid(termRight.bufnr)) then
				termRight:open()
			end
			if termRight:is_open() then
				termRight:close()
				zoom.splitHidden = true
			end
			local width = math.floor(vim.o.columns * 0.92)
			local height = math.floor((vim.o.lines - vim.o.cmdheight) * 0.88)
			zoom.win = vim.api.nvim_open_win(termRight.bufnr, true, {
				relative = "editor",
				width = width,
				height = height,
				row = math.floor((vim.o.lines - height) / 2) - 1,
				col = math.floor((vim.o.columns - width) / 2),
				border = "rounded",
				title = " right term (zoomed) ",
				title_pos = "center",
			})
			-- Also restore the split if the float is closed some other way (e.g. :q).
			vim.api.nvim_create_autocmd("WinClosed", {
				pattern = tostring(zoom.win),
				once = true,
				callback = function()
					vim.schedule(restoreSplit)
				end,
			})
			vim.cmd("startinsert")
		end

		local function hideZoom()
			if zoomVisible() then
				vim.api.nvim_win_close(zoom.win, true)
			end
			zoom.win = nil
			if isMainWin(zoom.prev) then
				vim.api.nvim_set_current_win(zoom.prev)
			else
				goToMainWin()
			end
			restoreSplit()
		end

		local function toggleRightZoom()
			if zoom.on then
				zoom.on = false
				if zoomVisible() then
					hideZoom()
				end
			else
				zoom.on = true
				save()
				showZoom()
			end
		end

		local rightTerm = function()
			if zoom.on and not (termRight.bufnr and vim.api.nvim_buf_is_valid(termRight.bufnr)) then
				zoom.on = false -- terminal went away; fall back to normal behaviour
			end
			if zoom.on then
				if not zoomVisible() then
					save()
					showZoom()
				elseif vim.api.nvim_get_current_win() == zoom.win then
					hideZoom()
				else
					save()
					vim.api.nvim_set_current_win(zoom.win)
					vim.cmd("startinsert")
				end
				return
			end
			if termRight:is_open() then
				if termRight:is_focused() then
					goToMainWin()
				else
					save()
					termRight:focus()
				end
			else
				save()
				termRight:toggle()
			end
		end

		for _, key in ipairs({ "<C-'>", "\\tv" }) do
			set({ "n", "t" }, key, function()
				if zoom.on then
					if zoomVisible() then
						hideZoom()
					else
						save()
						showZoom()
					end
				else
					termRight:toggle()
				end
			end, { desc = "Toggle vertical terminal" })
		end

		set({ "n" }, "<leader>ct", function()
			if zoom.on then
				zoom.on = false
				zoom.splitHidden = false -- about to shut it down; don't reopen the split
				hideZoom()
			end
			termRight:shutdown() -- kills the job too; close() would leave the old shell running
			termRight = newRightTerm()
			_G.my_terminals.right = termRight
		end, { desc = "Reset right terminal" })

		local CLEAR = "\x0c" -- Ctrl-L

		local function sendRight(cmd)
			ensureRightOpen()
			termRight:send(cmd, true)
		end

		local function clearAndRun(cmd)
			return CLEAR .. cmd .. "\n"
		end

		-- Persistent right term
		for _, key in ipairs({ "<C-,>", "\\tr" }) do
			set({ "n", "t" }, key, rightTerm, { desc = "Focus right terminal (or go back)" })
		end

		for _, key in ipairs({ "<C-;>", "\\tz" }) do
			set({ "n", "t" }, key, toggleRightZoom, { desc = "Zoom right terminal (float toggle)" })
		end

		set({ "n" }, "<leader>tc", function()
			sendRight(CLEAR)
		end, { desc = "Clear right terminal" })

		set({ "n" }, "<leader>rf", function()
			sendRight(clearAndRun(";project fpFinder;run;"))
		end, { desc = "Run fpFinder" })

		set({ "n" }, "<leader>rl", function()
			sendRight(clearAndRun("\x1b[A"))
		end, { desc = "Run last command" })

		set({ "n" }, "<leader>rj", function()
			sendRight(clearAndRun("just"))
		end, { desc = "Run just" })

		set({ "n" }, "<leader>ri", function()
			sendRight(clearAndRun("just lint"))
		end, { desc = "Run just lint" })

		set({ "n" }, "<leader>ru", function()
			sendRight(clearAndRun(";project genLists;run;project fpFinder;"))

			local delay = 8000

			vim.defer_fn(function()
				if not termFloat:is_open() then
					termFloat:toggle()
				end
				termFloat:send(CLEAR .. "just all", false)
			end, delay)

			vim.defer_fn(function()
				lazygit:toggle()
			end, delay + 10000)
		end, { desc = "Run gen rules" })

		set({ "n" }, "<leader>rs", function()
			sendRight(clearAndRun("sbt"))
		end, { desc = "Run sbt" })
	end,
}
