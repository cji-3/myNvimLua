-- Bing 翻譯與命名風格替換套件。
return {
    "voldikss/vim-translator",
    config = function()
      vim.g.translator_target_lang = "zh-TW"
      vim.g.translator_default_engines = { "bing" }
      vim.g.translator_window_type = "popup"
      vim.g.translator_window_max_width = 0.6
      vim.g.translator_window_max_height = 0.6

      --------------------------------------------------------------------------
      -- URL Encode 與字串處理
      --------------------------------------------------------------------------
      local function url_encode(str)
        if str then
          str = str:gsub("\n", "\r\n")
          str = str:gsub("([^%w %-%_%.%~])", function(c)
            return string.format("%%%02X", string.byte(c))
          end)
          str = str:gsub(" ", "%%20")
        end
        return str
      end

      local function format_text(raw_text, style)
        if style == "raw" then return raw_text end

        local words = {}
        for w in raw_text:gmatch("[%w]+") do
          table.insert(words, w:lower())
        end

        if #words == 0 then return raw_text end

        if style == "snake" then
          return table.concat(words, "_")
        elseif style == "upper_snake" then
          return table.concat(words, "_"):upper()
        elseif style == "camel" then
          local formatted = words[1]
          for i = 2, #words do
            formatted = formatted .. words[i]:gsub("^%l", string.upper)
          end
          return formatted
        elseif style == "pascal" then
          local formatted = ""
          for i = 1, #words do
            formatted = formatted .. words[i]:gsub("^%l", string.upper)
          end
          return formatted
        elseif style == "space" then
          return table.concat(words, " ")
        end
        return raw_text
      end

      local function report_error(message)
        vim.notify(message, vim.log.levels.ERROR, { title = "Bing 翻譯" })
      end

      local function translate_with_bing(text, target_lang, callback, on_error)
        local function fail(message)
          if on_error then
            on_error(message)
          else
            report_error(message)
          end
        end

        local source_lang = target_lang == "en" and "zh-TW" or "en"
        local url = "https://translate.googleapis.com/translate_a/single?client=dict-chrome-ex"
          .. "&sl=" .. source_lang .. "&tl=" .. target_lang .. "&dt=t&q=" .. url_encode(text)
        vim.system({
          "curl", "-sS", "--max-time", "20",
          "-A", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
          "-w", "\n%{http_code}", url,
        }, { text = true }, function(result)
          vim.schedule(function()
            if result.code ~= 0 then
              fail("翻譯連線失敗：" .. (result.stderr or "curl 失敗"))
              return
            end
            local response, status = (result.stdout or ""):match("^(.*)\n(%d%d%d)%s*$")
            if not status or status:sub(1, 1) ~= "2" then
              fail("翻譯回應 HTTP " .. (status or "未知狀態"))
              return
            end
            local ok, decoded = pcall(vim.json.decode, response)
            if not ok or type(decoded) ~= "table" or type(decoded[1]) ~= "table" then
              fail("無法解析翻譯結果")
              return
            end
            local translated = {}
            for _, item in ipairs(decoded[1]) do
              if type(item) == "table" and type(item[1]) == "string" then
                table.insert(translated, item[1])
              end
            end
            local translated_text = table.concat(translated)
            if translated_text == "" then
              fail("沒有回傳翻譯內容")
              return
            end
            callback(translated_text)
          end)
        end)
      end

      local diagnostic_namespace = vim.api.nvim_create_namespace("UserDiagnosticTranslations")
      local diagnostic_translations = {}
      local diagnostic_translation_errors = {}
      local diagnostic_translations_pending = {}
      local diagnostic_change_generations = {}
      local diagnostic_translation_retry_after = 0
      local diagnostic_float_open = false
      local diagnostic_float_win = nil

      local function lighten_diagnostic_color(group, fallback_group)
        local highlight = vim.api.nvim_get_hl(0, { name = group, link = false })
        local foreground = highlight.fg
        if not foreground then
          foreground = vim.api.nvim_get_hl(0, { name = fallback_group, link = false }).fg
        end
        if not foreground then
          return nil
        end

        local red = math.floor(foreground / 65536) % 256
        local green = math.floor(foreground / 256) % 256
        local blue = foreground % 256
        local function lighten(channel)
          return math.floor(channel + (255 - channel) * 0.25)
        end
        return string.format("#%02x%02x%02x", lighten(red), lighten(green), lighten(blue))
      end

      local function set_diagnostic_translation_highlights()
        local error_color = lighten_diagnostic_color("DiagnosticError", "DiagnosticVirtualTextError")
        local warning_color = lighten_diagnostic_color("DiagnosticWarn", "DiagnosticVirtualTextWarn")
        if error_color then
          vim.api.nvim_set_hl(0, "DiagnosticTranslationError", { fg = error_color })
        end
        if warning_color then
          vim.api.nvim_set_hl(0, "DiagnosticTranslationWarn", { fg = warning_color })
        end
      end

      set_diagnostic_translation_highlights()
      vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("UserDiagnosticTranslationHighlights", { clear = true }),
        callback = set_diagnostic_translation_highlights,
      })

      local function get_translatable_diagnostics(bufnr)
        local diagnostics = {}
        local seen = {}
        for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
          if diagnostic.severity and diagnostic.severity <= vim.diagnostic.severity.WARN
              and type(diagnostic.message) == "string" and diagnostic.message ~= "" then
            local key = diagnostic.lnum .. "\0" .. diagnostic.message
            local existing = seen[key]
            if not existing then
              existing = { lnum = diagnostic.lnum, message = diagnostic.message, severity = diagnostic.severity }
              seen[key] = existing
              table.insert(diagnostics, existing)
            elseif diagnostic.severity < existing.severity then
              existing.severity = diagnostic.severity
            end
          end
        end
        return diagnostics
      end

      local function show_diagnostic_translations(bufnr)
        if not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end

        vim.api.nvim_buf_clear_namespace(bufnr, diagnostic_namespace, 0, -1)
        local lines = {}
        for _, diagnostic in ipairs(get_translatable_diagnostics(bufnr)) do
          local translated = diagnostic_translations[diagnostic.message]
          if translated then
            lines[diagnostic.lnum] = lines[diagnostic.lnum] or {}
            table.insert(lines[diagnostic.lnum], {
              text = translated,
              highlight = diagnostic.severity == vim.diagnostic.severity.ERROR
                  and "DiagnosticTranslationError" or "DiagnosticTranslationWarn",
            })
          end
        end

        for lnum, translations in pairs(lines) do
          local virtual_text = {}
          for index, translation in ipairs(translations) do
            if index > 1 then
              table.insert(virtual_text, { "  ", "DiagnosticVirtualTextInfo" })
            end
            table.insert(virtual_text, { "₪ ".. translation.text, translation.highlight })
          end

          vim.api.nvim_buf_set_extmark(bufnr, diagnostic_namespace, lnum, 0, {
            virt_text = virtual_text,
            virt_text_pos = "eol",
            priority = 200,
          })
        end
      end

      local function translate_buffer_diagnostics(bufnr)
        local diagnostics = get_translatable_diagnostics(bufnr)
        show_diagnostic_translations(bufnr)
        local now = vim.uv.now()
        if now < diagnostic_translation_retry_after then
          return
        end

        for _, diagnostic in ipairs(diagnostics) do
          local message = diagnostic.message
          local retry_at = diagnostic_translation_errors[message]
          if retry_at and retry_at <= now then
            diagnostic_translation_errors[message] = nil
          end
          if not diagnostic_translations[message]
              and not diagnostic_translation_errors[message]
              and not diagnostic_translations_pending[message] then
            diagnostic_translations_pending[message] = true
            translate_with_bing(message, "zh-TW", function(translated)
              diagnostic_translations_pending[message] = nil
              diagnostic_translations[message] = translated
              show_diagnostic_translations(bufnr)
              if diagnostic_float_open and vim.fn.mode():sub(1, 1) == "n" and vim.api.nvim_get_current_buf() == bufnr then
                local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
                if #vim.diagnostic.get(bufnr, { lnum = lnum }) > 0 then
                  vim.diagnostic.open_float({
                    scope = "line",
                    border = "rounded",
                    focusable = false,
                    format = function(diagnostic)
                      local text = diagnostic_translations[diagnostic.message]
                      if text then
                        return diagnostic.message .. "\n" .. text
                      end
                      return diagnostic.message
                    end,
                  })
                end
              end
            end, function(error_message)
              diagnostic_translations_pending[message] = nil
              local retry_at = vim.uv.now() + 60000
              diagnostic_translation_errors[message] = retry_at
              diagnostic_translation_retry_after = math.max(diagnostic_translation_retry_after, retry_at)
            end)
          end
        end
      end

      local diagnostic_group = vim.api.nvim_create_augroup("UserDiagnosticTranslation", { clear = true })
      vim.api.nvim_create_autocmd("DiagnosticChanged", {
        group = diagnostic_group,
        callback = function(args)
          local bufnr = args.buf
          if not vim.api.nvim_buf_is_valid(bufnr) then
            return
          end

          show_diagnostic_translations(bufnr)
          diagnostic_change_generations[bufnr] = (diagnostic_change_generations[bufnr] or 0) + 1
          local generation = diagnostic_change_generations[bufnr]
          vim.defer_fn(function()
            if vim.api.nvim_buf_is_valid(bufnr)
                and diagnostic_change_generations[bufnr] == generation
                and vim.fn.mode():sub(1, 1) ~= "i" then
              translate_buffer_diagnostics(bufnr)
            end
          end, 1000)
        end,
      })

      local function open_diagnostic_float()
        local _, win = vim.diagnostic.open_float({
          scope = "line",
          border = "rounded",
          focusable = true,
          format = function(diagnostic)
            local translated = diagnostic_translations[diagnostic.message]
            if translated then
              return diagnostic.message .. "\n" .. translated
            end
            return diagnostic.message
          end,
        })
        diagnostic_float_win = win
        return win
      end

      vim.keymap.set("n", "X", function()
        if diagnostic_float_win and vim.api.nvim_win_is_valid(diagnostic_float_win)
            and vim.api.nvim_get_current_win() ~= diagnostic_float_win then
          vim.api.nvim_set_current_win(diagnostic_float_win)
          return
        end
        local bufnr = vim.api.nvim_get_current_buf()
        local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
        local diagnostics = vim.diagnostic.get(bufnr, { lnum = lnum })
        if #diagnostics == 0 then return end
        diagnostic_float_open = true
        for _, diagnostic in ipairs(diagnostics) do
          local message = diagnostic.message
          if not diagnostic_translations[message]
              and not diagnostic_translations_pending[message] then
            diagnostic_translations_pending[message] = true
            translate_with_bing(message, "zh-TW", function(translated)
              diagnostic_translations_pending[message] = nil
              diagnostic_translations[message] = translated
              show_diagnostic_translations(bufnr)
              if diagnostic_float_open and vim.fn.mode():sub(1, 1) == "n" and vim.api.nvim_get_current_buf() == bufnr then
                open_diagnostic_float()
              end
            end, function(error_message)
              diagnostic_translations_pending[message] = nil
            end)
          end
        end
        open_diagnostic_float()
      end, { silent = true, desc = "顯示目前行診斷（含中文翻譯），再按一次進入浮窗" })

      vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, {
        group = diagnostic_group,
        callback = function()
          diagnostic_float_open = false
        end,
      })

      vim.api.nvim_create_autocmd("InsertLeave", {
        group = diagnostic_group,
        callback = function(args)
          if vim.api.nvim_buf_is_valid(args.buf) then
            translate_buffer_diagnostics(args.buf)
          end
        end,
      })

      local function get_source_text()
        local mode = vim.fn.mode()
        local bufnr = vim.api.nvim_get_current_buf()
        if mode:sub(1, 1) == "n" then
          local word = vim.fn.expand("<cword>")
          if word == "" then return nil end
          return word
        end

        vim.cmd("normal! \27")
        local s_pos = vim.api.nvim_buf_get_mark(bufnr, "<")
        local e_pos = vim.api.nvim_buf_get_mark(bufnr, ">")
        if s_pos[1] == 0 or e_pos[1] == 0 then return nil end

        local start_line = s_pos[1] - 1
        local start_col = s_pos[2]
        local end_line = e_pos[1] - 1
        local end_text = vim.api.nvim_buf_get_lines(bufnr, end_line, end_line + 1, false)[1]
        local end_col = vim.fn.byteidx(end_text, vim.fn.charidx(end_text, e_pos[2]) + 1)
        if end_col < 0 then end_col = #end_text end
        local lines = vim.api.nvim_buf_get_text(bufnr, start_line, start_col, end_line, end_col, {})
        local text = table.concat(lines, "\n"):gsub("^%s*(.-)%s*$", "%1")
        if text == "" then return nil end
        return text, { bufnr, start_line, start_col, end_line, end_col }
      end

      local function show_translation(text, popup, direction)
        if not popup then
          vim.notify(text, vim.log.levels.INFO, { title = direction })
          return
        end

        local lines = vim.split(text, "\n", { plain = true })
        local max_width = math.max(1, math.floor(vim.o.columns * 0.6) - 2)
        local max_height = math.max(1, math.min(
          math.floor(vim.o.lines * 0.4) - 2,
          vim.o.lines - vim.fn.screenrow() - 2
        ))
        local widest_line = 0
        for _, line in ipairs(lines) do
          widest_line = math.max(widest_line, vim.fn.strdisplaywidth(line))
        end
        local width = math.min(math.max(1, widest_line), max_width)
        local content_height = 0
        for _, line in ipairs(lines) do
          content_height = content_height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
        end
        local height = math.min(content_height, max_height)
        local col = math.min(0, vim.o.columns - vim.fn.screencol() - width - 2)
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].bufhidden = "wipe"
        local win = vim.api.nvim_open_win(buf, true, {
          relative = "cursor",
          row = 1,
          col = col,
          width = width,
          height = height,
          style = "minimal",
          border = "rounded",
          title = " " .. direction .. " ",
          title_pos = "center",
        })
        vim.wo[win].wrap = true
        vim.wo[win].linebreak = true
        for _, key in ipairs({ "q", "<Esc>", "<CR>" }) do
          vim.keymap.set("n", key, function()
            if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
          end, { buffer = buf, silent = true, nowait = true })
        end
      end

      local function translate_selection(target_lang, popup)
        local text = get_source_text()
        if not text then
          vim.notify("請先選取文字，或將游標放在要翻譯的單字上", vim.log.levels.WARN, { title = "Bing 翻譯" })
          return
        end
        vim.notify("翻譯中...", vim.log.levels.INFO, { title = "Bing 翻譯" })
        translate_with_bing(text, target_lang, function(translated)
          local direction = target_lang == "en" and "中翻英" or "英翻中"
          show_translation(translated, popup, direction)
        end)
      end

      local function translate_input()
        local width = math.min(70, math.max(30, math.floor(vim.o.columns * 0.7)))
        local input_height = 3
        local output_height = 5
        local total_height = input_height + output_height + 4
        local top = math.max(0, math.floor((vim.o.lines - total_height) / 2))
        local left = math.max(0, math.floor((vim.o.columns - width) / 2))

        local input_buf = vim.api.nvim_create_buf(false, true)
        vim.bo[input_buf].bufhidden = "wipe"
        local input_win = vim.api.nvim_open_win(input_buf, true, {
          relative = "editor",
          row = top,
          col = left,
          width = width,
          height = input_height,
          style = "minimal",
          border = "rounded",
          title = " 翻譯輸入（Enter 翻譯，Esc 關閉） ",
          title_pos = "center",
        })
        vim.wo[input_win].wrap = true
        vim.wo[input_win].linebreak = true

        local output_buf = vim.api.nvim_create_buf(false, true)
        vim.bo[output_buf].bufhidden = "wipe"
        vim.bo[output_buf].modifiable = false
        local output_win = vim.api.nvim_open_win(output_buf, false, {
          relative = "editor",
          row = top + input_height + 2,
          col = left,
          width = width,
          height = output_height,
          style = "minimal",
          border = "rounded",
          title = " 譯文 ",
          title_pos = "center",
        })
        vim.wo[output_win].wrap = true
        vim.wo[output_win].linebreak = true

        local function close_all()
          if vim.api.nvim_win_is_valid(output_win) then vim.api.nvim_win_close(output_win, true) end
          if vim.api.nvim_win_is_valid(input_win) then vim.api.nvim_win_close(input_win, true) end
          vim.cmd("stopinsert")
        end
        local function set_output(lines)
          if not vim.api.nvim_buf_is_valid(output_buf) then return end
          vim.bo[output_buf].modifiable = true
          for i, line in ipairs(lines) do lines[i] = line:gsub("\r", "") end
          vim.api.nvim_buf_set_lines(output_buf, 0, -1, false, lines)
          vim.bo[output_buf].modifiable = false
        end
        local function submit()
          local text = table.concat(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), "\n")
          text = text:gsub("^%s*(.-)%s*$", "%1")
          if text == "" then return end
          local has_chinese = vim.fn.match(text, "[一-鿿]") >= 0
          local target_lang = has_chinese and "en" or "zh-TW"
          set_output({ "翻譯中..." })
          translate_with_bing(text, target_lang, function(translated)
            set_output(vim.split(translated, "\n", { plain = true }))
          end, function(message)
            set_output({ message })
          end)
        end
        vim.keymap.set("i", "<CR>", submit, { buffer = input_buf, silent = true, nowait = true })
        vim.keymap.set("i", "<Esc>", close_all, { buffer = input_buf, silent = true, nowait = true })
        vim.keymap.set("n", "<CR>", submit, { buffer = input_buf, silent = true, nowait = true })
        vim.keymap.set("n", "j", function()
          local line = vim.api.nvim_win_get_cursor(input_win)[1]
          if line >= vim.api.nvim_buf_line_count(input_buf) then
            if vim.api.nvim_win_is_valid(output_win) then vim.api.nvim_set_current_win(output_win) end
          else
            vim.cmd("normal! j")
          end
        end, { buffer = input_buf, silent = true, nowait = true })
        vim.keymap.set("n", "k", function()
          local line = vim.api.nvim_win_get_cursor(output_win)[1]
          if line <= 1 then
            if vim.api.nvim_win_is_valid(input_win) then vim.api.nvim_set_current_win(input_win) end
          else
            vim.cmd("normal! k")
          end
        end, { buffer = output_buf, silent = true, nowait = true })
        for _, key in ipairs({ "q", "<Esc>" }) do
          vim.keymap.set("n", key, close_all, { buffer = input_buf, silent = true, nowait = true })
          vim.keymap.set("n", key, close_all, { buffer = output_buf, silent = true, nowait = true })
        end
        vim.cmd("startinsert")
      end

      local function custom_replace(target_lang, style)
        local text, range = get_source_text()
        if not text or not range then
          vim.notify("請先選取要翻譯並替換的文字", vim.log.levels.WARN, { title = "Bing 翻譯" })
          return
        end

        vim.notify("翻譯中...", vim.log.levels.INFO, { title = "Bing 翻譯" })
        translate_with_bing(text, target_lang, function(translated)
          local final_text = format_text(translated, style)
          local bufnr, start_line, start_col, end_line, end_col = unpack(range)
          if not vim.api.nvim_buf_is_valid(bufnr) then
            report_error("原始緩衝區已關閉，未能替換翻譯")
            return
          end
          vim.api.nvim_buf_set_text(bufnr, start_line, start_col, end_line, end_col, { final_text })
          vim.notify("翻譯完成: " .. final_text, vim.log.levels.INFO, { title = "Bing 翻譯" })
        end)
      end

      --------------------------------------------------------------------------
      -- 快捷鍵綁定
      --------------------------------------------------------------------------
      local opts = { silent = true, noremap = true }

      vim.keymap.set("n", "<leader>ti", translate_input, vim.tbl_extend("force", opts, { desc = "輸入文字翻譯（自動判斷方向）" }))
      vim.keymap.set({ "n", "v" }, "<leader>te", function() translate_selection("en", true) end, vim.tbl_extend("force", opts, { desc = "中翻英 (Bing 彈窗)" }))
      vim.keymap.set({ "n", "v" }, "<leader>tz", function() translate_selection("zh-TW", true) end, vim.tbl_extend("force", opts, { desc = "英翻中 (Bing 彈窗)" }))
      vim.keymap.set({ "n", "v" }, "<leader>tse", function() translate_selection("en", false) end, vim.tbl_extend("force", opts, { desc = "中翻英 (Bing 通知)" }))
      vim.keymap.set({ "n", "v" }, "<leader>tsz", function() translate_selection("zh-TW", false) end, vim.tbl_extend("force", opts, { desc = "英翻中 (Bing 通知)" }))

      vim.keymap.set("v", "<leader>tte", function() custom_replace("en", "snake") end, vim.tbl_extend("force", opts, { desc = "中翻英覆蓋 (底線小分詞)" }))
      vim.keymap.set("v", "<leader>tTE", function() custom_replace("en", "upper_snake") end, vim.tbl_extend("force", opts, { desc = "中翻英覆蓋 (常量底線)" }))
      vim.keymap.set("v", "<leader>ttE", function() custom_replace("en", "camel") end, vim.tbl_extend("force", opts, { desc = "中翻英覆蓋 (小駝峰)" }))
      vim.keymap.set("v", "<leader>tTe", function() custom_replace("en", "pascal") end, vim.tbl_extend("force", opts, { desc = "中翻英覆蓋 (大駝峰)" }))
      vim.keymap.set("v", "<leader>tE",  function() custom_replace("en", "space") end, vim.tbl_extend("force", opts, { desc = "中翻英覆蓋 (空格小分詞)" }))
      vim.keymap.set("v", "<leader>ttz", function() custom_replace("zh-TW", "raw") end, vim.tbl_extend("force", opts, { desc = "英翻中覆蓋" }))
    end
  }
