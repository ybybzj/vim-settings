-- OSC 7577 Program Resume reporting for Rex terminal.
-- Captures OSC7577_TOKEN immediately and strips it from vim.env so child
-- processes (LSPs, ToggleTerm, :!) never inherit it.

local token = vim.env.OSC7577_TOKEN
vim.env.OSC7577_TOKEN = nil

if not token or token == "" then
	return
end

local uv = vim.uv or vim.loop
local sessions_dir = vim.fn.stdpath("state") .. "/rex-sessions"
vim.fn.mkdir(sessions_dir, "p", 448) -- 0700

local function resolve_owner_pid()
	if vim.tbl_contains(vim.v.argv, "--embed") then
		return uv.os_getppid()
	end
	return vim.fn.getpid()
end

local function is_under_sessions_dir(path)
	if not path or path == "" then
		return false
	end
	local real_dir = uv.fs_realpath(sessions_dir) or sessions_dir
	local real_path = uv.fs_realpath(path) or vim.fn.fnamemodify(path, ":p")
	return real_path:sub(1, #real_dir + 1) == (real_dir .. "/")
end

local function find_resumed_session_file()
	for i = 1, #vim.v.argv - 1 do
		if vim.v.argv[i] == "-S" then
			local candidate = vim.v.argv[i + 1]
			if is_under_sessions_dir(candidate) then
				return vim.fn.fnamemodify(candidate, ":p")
			end
		end
	end
	return nil
end

local owner_pid = resolve_owner_pid()
local instance_key = (vim.env.REX_BLOCK and vim.env.REX_BLOCK ~= "" and vim.env.REX_BLOCK or tostring(owner_pid))
	:gsub("[^%w_-]", "_")
local session_file = find_resumed_session_file() or (sessions_dir .. "/" .. instance_key .. ".vim")

-- Prune stale session files older than 30 days (per OSC 7577 guidance).
local function prune_old_sessions()
	local cutoff = os.time() - (30 * 24 * 60 * 60)
	local handle = uv.fs_scandir(sessions_dir)
	if not handle then
		return
	end
	while true do
		local name, kind = uv.fs_scandir_next(handle)
		if not name then
			break
		end
		if kind == "file" and name:sub(-4) == ".vim" then
			local full = sessions_dir .. "/" .. name
			if full ~= session_file then
				local st = uv.fs_stat(full)
				if st and st.mtime and st.mtime.sec < cutoff then
					pcall(os.remove, full)
				end
			end
		end
	end
end

local function emit_osc7577(body)
	local mac = vim.fn.sha256(body .. ":" .. token)
	local seq = "\27]7577;" .. body .. ":mac=" .. mac .. "\27\\"
	-- Write directly through stderr (and flush) so the outer PTY receives it cleanly.
	pcall(function()
		io.stderr:write(seq)
		io.stderr:flush()
	end)
end

local function report_resume()
	if #vim.api.nvim_list_uis() == 0 then
		return
	end
	local cwd = vim.fn.getcwd()
	local argv = {
		vim.base64.encode("nvim"),
		vim.base64.encode("-S"),
		vim.base64.encode(session_file),
	}
	local body = string.format(
		"pid=%d:time=%d:argv=%s:cwd=%s",
		owner_pid,
		os.time(),
		table.concat(argv, ","),
		vim.base64.encode(cwd)
	)
	emit_osc7577(body)
end

local function clear_resume()
	local body = string.format("pid=%d:time=%d:clear=1", owner_pid, os.time())
	emit_osc7577(body)
end

local saving = false
local leaving = false
local debounce_timer = nil

local function save_and_report()
	if leaving or saving or #vim.api.nvim_list_uis() == 0 then
		return
	end
	saving = true
	local ok = pcall(vim.cmd, "silent! mksession! " .. vim.fn.fnameescape(session_file))
	saving = false
	if ok then
		report_resume()
	end
end

local function schedule_save()
	if leaving or #vim.api.nvim_list_uis() == 0 then
		return
	end
	if not debounce_timer then
		debounce_timer = uv.new_timer()
	end
	if debounce_timer then
		debounce_timer:stop()
		debounce_timer:start(400, 0, vim.schedule_wrap(save_and_report))
	end
end

local group = vim.api.nvim_create_augroup("my/rex-program-resume", { clear = true })

vim.api.nvim_create_autocmd("VimEnter", {
	group = group,
	callback = function()
		vim.schedule(function()
			prune_old_sessions()
			save_and_report()
		end)
	end,
})

vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "TabEnter", "DirChanged", "FocusLost" }, {
	group = group,
	callback = schedule_save,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
	group = group,
	callback = function()
		-- Normal user quit (:q / :qa). Signal deaths (SIGHUP/SIGTERM on reboot)
		-- bypass VimLeavePre so the session file and Rex resume record survive.
		leaving = true
		if debounce_timer then
			debounce_timer:stop()
			debounce_timer:close()
			debounce_timer = nil
		end
		clear_resume()
		pcall(os.remove, session_file)
	end,
})
