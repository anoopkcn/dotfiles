-- The editor lives on the Mac. Only its terminal UI belongs to a Rex tab.
local home = os.getenv("HOME")
local nvim = home .. "/.local/bin/nvim"
local config = (os.getenv("XDG_CONFIG_HOME") or home .. "/.config") .. "/nvim/notebook.lua"
local dir = (os.getenv("XDG_CACHE_HOME") or home .. "/.cache") .. "/rex-notebook"
local socket = dir .. "/server.sock"
local label = "Notebook"

-- Hold the lock across exec. Only the server that won the lock may replace
-- a socket left by a crash, even if two shortcuts arrive together.
local start = [=[
set -e
umask 077
mkdir -p "$1"
zmodload zsh/system
: >> "$1/lock"
zsystem flock -t 0 -e "$1/lock" || exit 0
if [[ -S "$2" ]]; then /bin/rm "$2"; fi
exec "$3" --headless --listen "$2" --noplugin -i NONE -u "$4"
]=]

local function request(expr)
  local r, err = rex.exec({ nvim, "--server", socket, "--remote-expr", expr }, { timeout = 1 })
  if not r then error(err, 0) end
  if r.timed_out then error("The notebook server is busy.", 0) end
  return r
end

local function ensure_server()
  if request("1").ok then return end
  local process, err = rex.exec.start(
    { "/bin/zsh", "-fc", start, "notebook", dir, socket, nvim, config },
    { detach = true, stdout = false, cwd = home })
  if not process then error(err, 0) end
  for _ = 1, 40 do
    local result = process:wait(0.05)
    if result and not result.ok then error(result.stderr, 0) end
    if request("1").ok then return end
  end
  error("The notebook server did not start.", 0)
end

-- Look up the invoking pane's tab even when the CLI targets a background tab.
local function find_notebook(target)
  local view, err = rex.session.view{}
  if not view then error(err, 0) end
  for _, window in ipairs(view.windows or {}) do
    local found, notebook, layer_id
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.block_id == target then found = true end
        if layer.kind == "floating" and block.label == label then
          notebook, layer_id = block.block_id, layer.layer_id
        end
      end
    end
    if found then return window.window_id, notebook, layer_id end
  end
  error("The notebook needs a focused pane.", 0)
end

local function toggle(ctx)
  -- A floating terminal on another host cannot reach the local iCloud files.
  if ctx.server and ctx.server ~= "" then
    local r, err = rex.exec{ "/usr/bin/osascript", "-e",
      'tell application "Alfred 6" to run trigger "notepad" in workflow "com.anoopkcn.notepad"' }
    if not r or not r.ok then error(err or r.stderr, 0) end
    return
  end
  local window_id, notebook, layer_id = find_notebook(ctx.block_id)
  if notebook == ctx.block_id then
    local r = request("v:lua.Notebook.hide()")
    if not r.ok then error(r.stderr, 0) end
    return
  elseif notebook then
    assert(rex.session.set_layer_state{ layer_id = layer_id, state = "normal", focus = true })
    return { block_id = notebook, layer_id = layer_id }
  end

  ensure_server()
  local layer, err = rex.session.new_layer{
    window_id = window_id,
    bounds = { 0.15, 0.15, 0.70, 0.70 },
    focus = true,
    layout = rex.layout.block{
      label = label,
      flavor = "com.superlogical.terminal.shell",
      options = {
        shell = "none",
        command = { nvim, "--server", socket, "--remote-ui" },
        -- Rex can keep the exited terminal open when the notebook is dismissed immediately.
        exit = { quick_exit_threshold_ms = 0 },
      },
    },
  }
  if not layer then error(err, 0) end
  return { layer_id = layer.layer_id, block_id = layer.block_ids[1] }
end

rex.action{
  name = "notebook",
  title = "Toggle Notebook",
  description = "Edit notes, prompts and course materials in a floating Neovim pane.",
  run = toggle,
}
