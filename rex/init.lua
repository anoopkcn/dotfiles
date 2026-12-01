-- Rex init
-- @anoopkcn

-- Session and project picker in the command palette, defined in
-- sessionizer.lua next to this file.
-- require("sessionizer")
-- rex.bind("cmd+shift+o", "sessionizer")

-- Pick a line from notes.md with hay and type it into the focused pane,
-- defined in notes_pick.lua next to this file.
require("notes_pick")
rex.bind("cmd+s", "notes_pick")
