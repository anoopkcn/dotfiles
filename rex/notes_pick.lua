-- Pick a line from a notes file with hay, in a floating pane, and type it
-- into the pane that had focus. The text arrives as typed input, so it works
-- in any program there: a shell, python, neovim in insert mode, Claude Code.

-- $1 is the notes file, $2 the pane to type into. Cancelling hay sends nothing.
-- Marked lines (Tab) are joined with spaces, since a newline would submit.
local picker = [[
PATH="$HOME/.local/bin:$PATH"  # where hay's installer puts it; not in a login PATH
sel=$(hay --height 100% < "$1") || exit 0
rex send -b "$2" "$(printf '%s' "$sel" | tr '\n' ' ')"
rex focus "$2"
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

    -- Float over the target's own window, not whichever window is active.
    local info, err = rex.session.describe_block{ block_id = target }
    if info == nil then error(err, 0) end

    local layer, err = rex.session.new_layer{
      window_id = info.block.window_id,
      bounds    = { 0.15, 0.2, 0.7, 0.5 },
      focus     = args.focus ~= false,
      layout    = rex.layout.block{
        flavor  = "com.superlogical.terminal.shell",
        options = { command = { "sh", "-c", picker, "notes_pick", file, target } },
      },
    }
    if layer == nil then error(err, 0) end
    return { layer_id = layer.layer_id, block_id = layer.block_ids[1] }
  end,
}
