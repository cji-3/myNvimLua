-- ============================================================================
-- 產生 compile_flags.txt 給 clangd 用
-- <leader>ac：C 專用，只放 -std=c99
-- <leader>aa：Arduino（AVR / Uno）專用，跑 scripts/gen-arduino-flags.ps1
-- <leader>ae：ESP32 專用，跑 scripts/gen-esp32-commands.ps1（arduino-cli 產生 compile_commands.json）
-- 產生位置：目前檔案所在資料夾（沒有檔案時用目前工作目錄），直接覆蓋舊檔。
-- ============================================================================

local function target_dir()
  local file = vim.api.nvim_buf_get_name(0)
  if file ~= "" then
    return vim.fn.fnamemodify(file, ":p:h")
  end
  return vim.fn.getcwd()
end

local function restart_clangd()
  -- compile_flags.txt 變更後重啟 clangd 才會重新讀取。
  if vim.fn.exists(":LspRestart") == 2 then
    vim.cmd("silent! LspRestart clangd")
  end
end

local function write_c_flags()
  local dir = target_dir()
  local path = dir .. "/compile_flags.txt"
  local ok, err = pcall(vim.fn.writefile, { "-std=c99" }, path)
  if not ok then
    vim.notify("寫入 compile_flags.txt 失敗：" .. tostring(err), vim.log.levels.ERROR)
    return
  end
  vim.notify("已產生 C 專用 compile_flags.txt（-std=c99）：" .. path, vim.log.levels.INFO)
  restart_clangd()
end

local function run_flags_script(script_name, label, output_name)
  output_name = output_name or "compile_flags.txt"
  local script = vim.fn.stdpath("config") .. "/scripts/" .. script_name
  if vim.fn.filereadable(script) == 0 then
    vim.notify("找不到 " .. script .. "，請確認 scripts 資料夾在 Neovim 設定目錄裡", vim.log.levels.ERROR)
    return
  end

  local dir = target_dir()
  vim.notify("正在產生 " .. label .. " " .. output_name .. "……", vim.log.levels.INFO)
  vim.fn.jobstart({
    "powershell",
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-File", script,
    "-OutputDir", dir,
  }, {
    stdout_buffered = true,
    stderr_buffered = true,
    on_exit = function(_, code)
      vim.schedule(function()
        if code == 0 then
          vim.notify("已產生 " .. label .. " " .. output_name .. "：" .. dir .. "/" .. output_name, vim.log.levels.INFO)
          restart_clangd()
        else
          vim.notify(label .. " " .. output_name .. " 產生失敗（exit code " .. code .. "），請手動跑 " .. script_name .. " 看錯誤", vim.log.levels.ERROR)
        end
      end)
    end,
  })
end

vim.keymap.set("n", "<leader>ac", write_c_flags, { desc = "產生 C 專用 compile_flags.txt" })
vim.keymap.set("n", "<leader>aa", function()
  run_flags_script("gen-arduino-flags.ps1", "Arduino")
end, { desc = "產生 Arduino 專用 compile_flags.txt" })
vim.keymap.set("n", "<leader>ae", function()
  run_flags_script("gen-esp32-commands.ps1", "ESP32", "build/compile_commands.json")
end, { desc = "產生 ESP32 compile_commands.json（arduino-cli）" })
