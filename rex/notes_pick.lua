-- Pick a line from a notes file with hay, in a floating pane, and type it
-- into the pane that had focus. The text arrives as typed input, so it works
-- in any program there: a shell, python, neovim in insert mode, Claude Code.
--
-- The notes file is read on this machine, even when the pane is on another
-- host (idli): the action runs here, but the floating pane runs on the pane's
-- host, so the lines go to it as arguments rather than as a path.

-- $1 is the pane to type into, the rest are the notes lines. Cancelling hay
-- sends nothing. Marked lines (Tab) are joined with spaces, since a newline
-- would submit.
local picker = [[
PATH="$HOME/.local/bin:$PATH"  # where hay's installer puts it; not in a login PATH
target=$1; shift
sel=$(printf '%s\n' "$@" | hay --height 100%) || exit 0
rex send -b "$target" "$(printf '%s' "$sel" | tr '\n' ' ')"
rex focus "$target"
]]

local default_file = "~/Library/Mobile Documents/com~apple~CloudDocs/Documents/notes/notes.md"

rex.action{
  name        = "notes_pick",
  title       = "Insert a Line from Notes",
  description = "Filter the lines of a notes file with hay and type the chosen one into the focused pane.",
  args        = { file = "string?", focus = "boolean?" },
  run         = function(ctx, args)
    local target = ctx.block_id
    if target == nil then error("notes_pick: no focused pane", 0) end
    local file = (args.file or default_file):gsub("^~", os.getenv("HOME"))
    local f, err = io.open(file)
    if f == nil then error("notes_pick: " .. err, 0) end
    local text = f:read("*a")
    f:close()
    if not text:find("\n$") then text = text .. "\n" end
    local command = { "sh", "-c", picker, "notes_pick", target }
    for line in text:gmatch("(.-)\r?\n") do command[#command + 1] = line end

    -- Float over the target's own window, not whichever window is active.
    local info, err = rex.session.describe_block{ block_id = target }
    if info == nil then error(err, 0) end

    local layer, err = rex.session.new_layer{
      window_id = info.block.window_id,
      bounds    = { 0.15, 0.2, 0.7, 0.5 },
      focus     = args.focus ~= false,
      layout    = rex.layout.block{
        flavor  = "com.superlogical.terminal.shell",
        options = { command = command },
      },
    }
    if layer == nil then error(err, 0) end
    return { layer_id = layer.layer_id, block_id = layer.block_ids[1] }
  end,
}
