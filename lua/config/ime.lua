-- 輸入法自動切換（Windows + im-select.exe）
-- Normal 模式強制英文，Insert 模式還原離開前用的輸入法（原本中文就中文）。
-- 需要 im-select.exe：https://github.com/daipeihust/im-select/releases
-- 下載 Windows 版 im-select.exe，放進 PATH 或 Neovim 設定目錄即可。
-- 找不到 im-select.exe 時整個模組自動停用，不影響其他功能。

if vim.fn.has("win32") ~= 1 then
	return
end

local function find_im_select()
	local in_path = vim.fn.exepath("im-select")
	if in_path ~= "" then
		return in_path
	end
	local in_config = vim.fn.stdpath("config") .. "/im-select.exe"
	if vim.fn.filereadable(in_config) == 1 then
		return in_config
	end
	return nil
end

local im_select = find_im_select()
if not im_select then
	return
end

local ENGLISH = "1033" -- en-US
local saved = nil -- 離開 Insert 前的輸入法代碼

local function current_ime()
	local out = vim.fn.system({ im_select })
	return vim.trim(out)
end

local function switch_ime(code)
	vim.fn.jobstart({ im_select, code })
end

local group = vim.api.nvim_create_augroup("UserImeSwitch", { clear = true })

-- 進 Neovim 先切英文，Normal 模式指令才不會被注音吃掉。
vim.api.nvim_create_autocmd("VimEnter", {
	group = group,
	callback = function()
		local cur = current_ime()
		if cur ~= "" and cur ~= ENGLISH then
			saved = cur
		end
		switch_ime(ENGLISH)
	end,
})

-- 離開 Insert：記住現在用的輸入法，再切英文。
vim.api.nvim_create_autocmd("InsertLeave", {
	group = group,
	callback = function()
		local cur = current_ime()
		if cur ~= "" then
			saved = cur
		end
		if cur ~= ENGLISH then
			switch_ime(ENGLISH)
		end
	end,
})

-- 進 Insert：還原剛剛記住的輸入法（原本中文就切回中文，原本英文就不動）。
vim.api.nvim_create_autocmd("InsertEnter", {
	group = group,
	callback = function()
		if saved and saved ~= ENGLISH then
			switch_ime(saved)
		end
	end,
})

-- 離開 Neovim：還原進來之前用的輸入法，不要把人留在英文模式。
vim.api.nvim_create_autocmd("VimLeavePre", {
	group = group,
	callback = function()
		if saved and saved ~= ENGLISH then
			vim.fn.system({ im_select, saved })
		end
	end,
})

-- 離開焦點：還原原本輸入法，不要把其他程式留在英文。
vim.api.nvim_create_autocmd("FocusLost", {
	group = group,
	callback = function()
		if saved and saved ~= ENGLISH then
			switch_ime(saved)
		end
	end,
})

-- 回到焦點：Normal 模式切英文，Insert 模式還原。
vim.api.nvim_create_autocmd("FocusGained", {
	group = group,
	callback = function()
		if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
			if saved and saved ~= ENGLISH then
				switch_ime(saved)
			end
		else
			switch_ime(ENGLISH)
		end
	end,
})
