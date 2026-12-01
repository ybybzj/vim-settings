-- Seamless Ctrl+Arrow navigation across Neovim splits and Rex (or tmux) panes.
local map = vim.keymap.set

local function rex_bin()
	local dir = vim.env.REX_BIN_DIR
	if dir and dir ~= "" then
		return dir .. "/rex"
	end
	return "rex"
end

local function focus_rex_pane(rex_dir)
	local block_id = vim.env.REX_BLOCK
	if not block_id or block_id == "" then
		return false
	end
	local res = vim.system({
		rex_bin(),
		"do",
		"-s",
		block_id,
		"focus_from_nvim",
		"direction=" .. rex_dir,
		"block_id=" .. block_id,
	}, { text = true }):wait(500)
	if not res or res.code ~= 0 or not res.stdout then
		return false
	end
	local ok, decoded = pcall(vim.json.decode, res.stdout)
	return ok and type(decoded) == "table" and decoded.moved == true
end

local function move_in_rex(vim_dir, rex_dir)
	local nvim_wrap = require("tmux.wrapper.nvim")
	local is_border = nvim_wrap.is_nvim_border(vim_dir)
	local is_float = nvim_wrap.is_nvim_float()
	if is_float or is_border then
		if focus_rex_pane(rex_dir) then
			return
		end
	end
	if vim.fn.getcmdwintype() == "" then
		if is_border and not is_float then
			-- Matches tmux.nvim cycle_navigation = true when no Rex pane lies that way.
			nvim_wrap.wincmd(nvim_wrap.opposite_direction(vim_dir), 999)
		elseif not is_border then
			nvim_wrap.wincmd(vim_dir, vim.v.count)
		end
	end
end

local function navigate(vim_dir, rex_dir, tmux_fn)
	return function()
		if vim.env.REX_BLOCK and vim.env.REX_BLOCK ~= "" then
			move_in_rex(vim_dir, rex_dir)
		else
			require("tmux")[tmux_fn]()
		end
	end
end

return {
	"aserowy/tmux.nvim",
	config = function()
		local tmux = require("tmux")
		tmux.setup({
			navigation = {
				-- cycles to opposite pane while navigating into the border
				cycle_navigation = true,

				-- enables default keybindings (C-hjkl) for normal mode
				enable_default_keybindings = false,

				-- prevents unzoom tmux when navigating beyond vim border
				persist_zoom = false,
			},
		})
		-- Seamless Neovim <-> Rex / tmux navigation
		map("", "<C-Left>", navigate("h", "left", "move_left"), { silent = true, desc = "Navigate left (Neovim/Rex/tmux)" })
		map("", "<C-Right>", navigate("l", "right", "move_right"), { silent = true, desc = "Navigate right (Neovim/Rex/tmux)" })
		map("", "<C-Up>", navigate("k", "up", "move_top"), { silent = true, desc = "Navigate up (Neovim/Rex/tmux)" })
		map("", "<C-Down>", navigate("j", "down", "move_bottom"), { silent = true, desc = "Navigate down (Neovim/Rex/tmux)" })
	end,
}

