-- Standalone configuration for the Neovim server started by rex/notebook.lua.
local api, fn, map = vim.api, vim.fn, vim.keymap.set
local dir = vim.env.NOTES or fn.expand("~/Library/Mobile Documents/com~apple~CloudDocs/Documents/notes")
local state = fn.stdpath("state") .. "/notebook-tab"
local names = { "notes", "prompts", "course" }
local notes = {}

vim.o.termguicolors = true
vim.cmd.colorscheme("ghostty")
api.nvim_set_hl(0, "WinBar", { link = "TabLine" })
vim.cmd("filetype plugin indent off")
vim.o.modeline = false
vim.o.mouse = "a"
vim.o.laststatus = 0
vim.o.cmdheight = 0
vim.o.showmode = false
vim.o.ruler = false
vim.o.showtabline = 0
vim.o.signcolumn = "no"
vim.o.linebreak = true
vim.o.autoread = true
-- Load just the built-in file watcher, which --noplugin skips.
vim.cmd("runtime plugin/autoread.lua")
vim.o.hidden = true
vim.o.swapfile = false
vim.o.fixendofline = false
vim.o.fileencodings = "ucs-bom,utf-8,latin1"
vim.opt.fillchars:append({ eob = " " })
vim.opt.shortmess:append("F")
vim.g.mapleader = " "

api.nvim_create_autocmd("TextYankPost", {
    group = api.nvim_create_augroup("highlight_yank", { clear = true }),
    callback = function()
        local event = vim.v.event
        if event.operator == "y" and event.regname == "" then
            fn.setreg("+", event.regcontents, event.regtype)
        end
        vim.hl.hl_op()
    end,
})

local function current()
    for i, note in ipairs(notes) do
        if note.buf == api.nvim_get_current_buf() then return i end
    end
    return 0
end

-- A write can run before the filesystem watcher reports an Alfred append.
local function contents(path)
    local file, err, code = io.open(path, "rb")
    if not file then
        if code == 2 then return nil end
        error(err)
    end
    local text, read_err = file:read("*a")
    file:close()
    return assert(text, read_err)
end

local function save(note)
    if not vim.bo[note.buf].modified then return true end
    if note.problem then return false end
    local ok, err = pcall(api.nvim_buf_call, note.buf, function()
        vim.cmd("silent update")
    end)
    if not ok then
        note.problem = note.problem or "Save failed"
        if note.problem ~= "Conflict" then vim.notify(err, vim.log.levels.ERROR) end
        vim.cmd.redrawstatus()
    end
    return ok
end

local function save_all()
    local unsaved
    for _, note in ipairs(notes) do
        if not save(note) then unsaved = note end
    end
    return unsaved
end

local function watch(note)
    local function on(events, callback)
        api.nvim_create_autocmd(events, { buffer = note.buf, callback = callback, nested = events == "BufLeave" })
    end

    local function loaded()
        local bo = vim.bo[note.buf]
        note.disk = contents(note.path)
        note.problem, note.reloaded = nil, false
        if bo.fileencoding ~= "" and bo.fileencoding ~= "utf-8" then
            bo.readonly, bo.modifiable = true, false
            note.problem = "Not UTF-8"
        end
    end
    on({ "BufReadPost", "BufNewFile" }, loaded)
    on("BufWritePre", function()
        if note.disk ~= contents(note.path) and vim.v.cmdbang == 0 then
            note.problem = "Conflict"
            error("The note changed on disk. Use :edit! to reload or :write! to keep your version.")
        end
    end)
    on("BufWritePost", function()
        note.disk = contents(note.path)
        note.problem, note.reloaded = nil, false
    end)
    on("FileChangedShell", function()
        if note.disk ~= contents(note.path) then
            note.problem = "Conflict"
        end
        vim.v.fcs_choice = ""
    end)
    on("FileChangedShellPost", function()
        note.reloaded = not note.problem
        vim.cmd.redrawstatus()
    end)
    on({ "TextChanged", "TextChangedI", "TextChangedP" }, function()
        if not vim.bo[note.buf].modified then return end
        local tick = api.nvim_buf_get_changedtick(note.buf)
        vim.defer_fn(function()
            if api.nvim_buf_is_loaded(note.buf) and tick == api.nvim_buf_get_changedtick(note.buf) then
                save(note)
                vim.cmd.redrawstatus()
            end
        end, 300)
        vim.cmd.redrawstatus()
    end)
    on("BufLeave", function() save(note) end)
end

-- Neovim's window bar and Rex call these functions by name.
Notebook = {}

---Select a note by its position in the window bar. Ignore unused numbers.
function Notebook.select(i)
    local note = notes[i]
    if not note then return end
    api.nvim_set_current_buf(note.buf)
    if not note.visited then
        api.nvim_win_set_cursor(0, { fn.line("$"), #fn.getline("$") })
        note.visited = true
    end
    fn.writefile({ note.name }, state)
end

---Save before detaching the UI. Leave it open if a note needs attention.
function Notebook.hide()
    local unsaved = save_all()
    if unsaved then
        local hint = unsaved.problem == "Conflict" and " Use :edit! to reload or :write! to overwrite." or ""
        vim.notify("Could not save " .. unsaved.name .. "." .. hint, vim.log.levels.WARN)
        return false
    end
    vim.cmd.detach()
    return true
end

---Build the clickable note labels and counts for the active note.
function Notebook.status()
    local parts = {}
    local active = current()
    for i, note in ipairs(notes) do
        local mark = note.problem and ("! " .. note.problem)
            or vim.bo[note.buf].modified and "●" or note.reloaded and "↻" or "✓"
        local hl = note.problem and "WarningMsg" or i == active and "TabLineSel" or "TabLine"
        parts[i] = ("%%#%s#%%%d@v:lua.Notebook.select@ %s %s %%X"):format(hl, i, note.name, mark)
    end
    local lines = api.nvim_buf_line_count(0)
    if lines == 1 and fn.getline(1) == "" then lines = 0 end
    return table.concat(parts) .. ("%%*%%= %d L, %d W "):format(lines, fn.wordcount().words)
end

vim.o.winbar = "%!v:lua.Notebook.status()"
-- Keeping the old column can land gg several screen rows into a wrapped line.
map({ "n", "x" }, "gg", "gg0")
-- Arrow keys move by screen row unless a count specifies file lines.
for _, key in ipairs({ "<Down>", "<Up>" }) do
    map({ "n", "x" }, key, function()
        return vim.v.count == 0 and "g" .. key or key
    end, { expr = true })
end
map("i", "<Up>", "<C-o>gk")
map("i", "<Down>", "<C-o>gj")

map({ "n", "v" }, "<leader>p", [["+p]])
map("n", "q", Notebook.hide)
local function next_note() Notebook.select(current() % #notes + 1) end
local function previous_note() Notebook.select((current() - 2) % #notes + 1) end
map("n", "gt", function()
    if vim.v.count > 0 then Notebook.select(vim.v.count) else next_note() end
end)
map("n", "gT", previous_note)
map({ "i", "n" }, "<C-j>", next_note)
map({ "i", "n" }, "<C-k>", previous_note)

api.nvim_create_autocmd("VimEnter", {
    nested = true, -- BufReadPost records each note's original contents.
    callback = function()
        vim.bo.bufhidden = "wipe"
        fn.mkdir(fn.stdpath("state"), "p")
        local last = fn.filereadable(state) == 1 and fn.readfile(state)[1]
        local active = 1
        for i, name in ipairs(names) do
            local path = dir .. "/" .. name .. ".md"
            local note = { name = name, path = path, buf = fn.bufadd(path) }
            notes[i] = note
            vim.bo[note.buf].buflisted = true
            watch(note)
            fn.bufload(note.buf)
            if name == last then active = i end
        end
        Notebook.select(active)
    end,
})

api.nvim_create_autocmd("UIEnter", {
    callback = function()
        -- A second terminal should take over the notebook, not mirror it.
        local chan = vim.v.event.chan
        for _, ui in ipairs(api.nvim_list_uis()) do
            if ui.chan ~= chan then fn.chanclose(ui.chan) end
        end
        vim.cmd.checktime()
        -- The server keeps its editing mode while the notebook is hidden.
        if fn.mode() ~= "n" then api.nvim_input([[<C-\><C-N>]]) end
    end,
})
api.nvim_create_autocmd({ "FocusLost", "UILeave", "QuitPre" }, {
    nested = true,
    callback = function() save_all() end,
})
