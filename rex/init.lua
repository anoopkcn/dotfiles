-- Rex init
-- @anoopkcn

-- Session and project picker in the command palette, defined in
-- sessionizer.lua next to this file.
require("sessionizer")
rex.bind("cmd+shift+o", "sessionizer")

require("notebook")
rex.bind("cmd+s", "notebook")
