local function replace_visual_selection()
    local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
    local text = table.concat(lines, "\n")

    if text == "" then
        return
    end

    if text:find("\n", 1, true) then
        vim.notify("This mapping only supports replacing one line at a time", vim.log.levels.WARN)
        return
    end

    local pattern = vim.fn.escape(text, [[\/]])
    -- ~ in the replacement would insert the previous replacement string.
    local replacement = vim.fn.escape(text, [[\/&~]])

    local cmd = "%s/\\V" .. pattern .. "/" .. replacement .. "/gI"

    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "x", false)

    vim.schedule(function()
        vim.api.nvim_feedkeys(":" .. cmd, "n", false)

        local left = vim.api.nvim_replace_termcodes("<Left><Left><Left>", true, false, true)
        vim.api.nvim_feedkeys(left, "n", false)
    end)
end

vim.keymap.set("n", "<leader>s", [[:%s/\<<C-r><C-w>\>/<C-r><C-w>/gI<Left><Left><Left>]],
    { desc = "Replace word cursor is on globally" })

vim.keymap.set("x", "<leader>s", replace_visual_selection,
    { desc = "Replace visual selection globally" })
