-- Session and project picker for the command palette, a Rex take on the
-- tmux-sessionizer idea: it lists open sessions and project folders on this
-- machine and on the hosts in `rex hosts`, and switches the Rex app to the one
-- picked. init.lua loads it with require("sessionizer").
--
-- The action runs inside the Rex server. When the CLI invokes it, rex.servers()
-- is empty, so the action also runs this file as a standalone script to list
-- and open rows on other hosts.
--
-- While the app shows a session of another host, the action's API calls go to
-- that host and nothing in the action reaches this server. This machine's
-- sessions are then read and created through the script as well.
--
-- When the app runs the action, it lends the action its own connections to
-- the other hosts (rex.servers() then names them). A call over one takes about
-- 12 ms, so the list asks each host for its open sessions that way.
--
-- Text typed in the picker that matches no row opens a session for it: a
-- folder on this machine for text with a / or a leading ~, or else a new
-- session of that name in the home directory.
--
--   rex do sessionizer                    pick a row in the app
--   rex do sessionizer key=KEY            open the row with id KEY
--   rex do sessionizer list=true --json   print the rows and their ids

local terminal = "com.superlogical.terminal"
local home = os.getenv("HOME")
local script = debug.getinfo(1, "S").source:gsub("^@", "")

-- The CLI. On macOS the server's PATH lacks it, and it ships inside the
-- server app.
local cli = home .. "/Library/Application Support/com.superlogical.rex/RexServer"
  .. "/Versions/Current/Rex Server.app/Contents/MacOS/rex"
do
  local f = io.open(cli)
  if f then f:close() else cli = "rex" end
end

-- Every directory directly under a root is a candidate project; nothing deeper
-- is searched. To list the folders inside a grouping folder, add it as a root.
-- Roots are relative to the home directory, on this machine and on each host.
local roots = {
  "develop", "develop/thirdparty", "develop/agents-on-hpc",
  "work", "Dropbox", "Dropbox/projects",
}

-- What is known about the other hosts is kept in this file, one entry a host:
-- { host, home, sessions, dirs, note }. A script the action starts after each
-- list rewrites it, since connecting to a host from here takes a few hundred
-- milliseconds and one that is down would hold the palette up for its whole
-- timeout. The projects in the list come from the file. So do the sessions,
-- unless the app's connection can give the live ones (see live_sessions).
-- This machine's rows are always fetched fresh.
local cache = (os.getenv("XDG_CACHE_HOME") or home .. "/.cache") .. "/rex-sessionizer"
local cache_file = cache .. "/remote.json"

-- "akc@idli" -> "Idli": the name shown beside a host's rows.
local function host_name(label)
  local n = label:gsub("^.*@", ""):gsub("%..*$", "")
  return n:sub(1, 1):upper() .. n:sub(2)
end

local this_name
local function local_name()
  if this_name == nil then
    local r = rex.exec{ "uname", "-n" }
    this_name = host_name(r and r.ok and r.stdout:gsub("%s+$", "") or "local")
  end
  return this_name
end

local function terminal_block(view)
  for _, w in ipairs(view.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        if b.creator_name == terminal then return b.block_id end
      end
    end
  end
end

-- The open sessions of the server behind api (rex, or a rex.server table) as
-- { id, label, tabs, dir }, then a terminal { session_id, block_id } if any
-- session has one. Returns nil and a message when the server can't be asked.
local function sessions(api)
  local r, err = api.call("session.list")
  if r == nil then return nil, err end
  local out, term = {}, nil
  for _, s in ipairs(r.sessions or {}) do
    -- session.list gives no tab counts. A session the caller isn't attached to
    -- can't be viewed, and just shows none; the app attaches to all of them.
    local view = api.session.view{ session_id = s.session_id }
    local block = view and terminal_block(view)
    -- The foreground program's directory; pwd is empty unless the shell
    -- reports it with OSC 7.
    local proc = block and api.block.call(terminal, "process", {
      session_id = s.session_id, block_id = block,
    })
    out[#out + 1] = {
      id = s.session_id, label = s.label or "", tabs = view and #view.windows,
      dir = proc and proc.foreground and proc.foreground.cwd,
    }
    if term == nil and block then term = { session_id = s.session_id, block_id = block } end
  end
  return out, term
end

-- path with host_home shown as ~.
local function tilde(path, host_home)
  if host_home ~= "" and (path .. "/"):sub(1, #host_home + 1) == host_home .. "/" then
    return "~" .. path:sub(#host_home + 1)
  end
  return path
end

-- Append parent's visible folders to dirs, sorted ignoring case.
local function add_dirs(dirs, parent, names)
  local visible = {}
  for _, name in ipairs(names) do
    if name:sub(1, 1) ~= "." then visible[#visible + 1] = name end
  end
  table.sort(visible, function(a, b)
    local ua, ub = a:upper(), b:upper()
    if ua ~= ub then return ua < ub end
    return a < b
  end)
  for _, name in ipairs(visible) do dirs[#dirs + 1] = parent .. "/" .. name end
end

-- Project directories on this machine, the roots in order.
local function local_dirs()
  -- -H: a root may be a symlink (~/Dropbox on macOS).
  local argv = { "find", "-H" }
  for _, root in ipairs(roots) do argv[#argv + 1] = home .. "/" .. root end
  for _, a in ipairs{ "-mindepth", "1", "-maxdepth", "1", "-type", "d" } do
    argv[#argv + 1] = a
  end
  -- A missing root makes find exit non-zero and still list the others.
  local r, err = rex.exec(argv, { stderr = false, timeout = 10 })
  if r == nil then error("sessionizer: " .. err, 0) end
  local by_parent = {}
  for dir in r.stdout:gmatch("[^\n]+") do
    local parent, name = dir:match("^(.*)/([^/]+)$")
    by_parent[parent] = by_parent[parent] or {}
    table.insert(by_parent[parent], name)
  end
  local dirs = {}
  for _, root in ipairs(roots) do
    add_dirs(dirs, home .. "/" .. root, by_parent[home .. "/" .. root] or {})
  end
  return dirs
end

-- Project directories on the host behind api, and its home directory, read
-- through the list_dir method of terminal term there.
local function remote_dirs(api, term)
  local dirs, remote_home = {}, ""
  for _, root in ipairs(roots) do
    local r = api.block.call(terminal, "list_dir", {
      session_id = term.session_id, block_id = term.block_id, path = "~/" .. root,
    })
    if r and r.status == "ok" then
      remote_home = r.home
      local names = {}
      for _, e in ipairs(r.entries or {}) do names[#names + 1] = e.name end
      add_dirs(dirs, r.path, names)
    end
  end
  return dirs, remote_home
end

-- Rows for host (a rex.server label, "" for this machine) from its sessions
-- and project directories. A project whose session is open is shown only as
-- that session.
--
-- Each project gets a session label unique on its host: the folder name with
-- . as _ (as tmux needed, so older sessions still match); when two folders
-- share that name, "<parent>/<name>" (develop/foo, work/foo); if that clashes
-- too, the ~ path. A session named plain "foo" then claims neither folder.
local function host_rows(host, host_home, sess, dirs, current)
  local projects, seen, count = {}, {}, {}
  for _, dir in ipairs(dirs) do
    if not seen[dir] then
      seen[dir] = true
      local parent, name = dir:match("^(.*)/([^/]+)$")
      local key = name:gsub("%.", "_")
      local key2 = parent:match("[^/]*$"):gsub("%.", "_") .. "/" .. key
      parent = tilde(parent, host_home)
      projects[#projects + 1] = { dir = dir, name = name, parent = parent, key = key, key2 = key2 }
      count[key] = (count[key] or 0) + 1
    end
  end
  local count2 = {}
  for _, p in ipairs(projects) do
    p.label = p.key
    if count[p.key] > 1 then
      p.label = p.key2
      count2[p.label] = (count2[p.label] or 0) + 1
    end
  end
  local by_label = {}
  for _, p in ipairs(projects) do
    if count[p.key] > 1 and count2[p.key2] > 1 then p.label = p.parent .. "/" .. p.name end
    -- The first root is implicit unless a name occurs in more than one root.
    if p.parent ~= "~/" .. roots[1] or count[p.key] > 1 then p.location = p.parent end
    by_label[p.label] = by_label[p.label] or p
  end

  local rows, open = {}, {}
  for _, s in ipairs(sess) do
    open[s.label] = true
    local p = by_label[s.label]
    local subtitle = p and p.location
    if s.dir and (not p or s.dir ~= p.dir) then subtitle = tilde(s.dir, host_home) end
    local status = {}
    if s.id == current then status[#status + 1] = "Current" end
    if s.tabs then status[#status + 1] = s.tabs .. (s.tabs == 1 and " tab" or " tabs") end
    rows[#rows + 1] = {
      host = host, kind = s.id == current and "current" or "session", session_id = s.id,
      title = p and p.name or (s.label ~= "" and s.label or "unnamed session"),
      subtitle = subtitle, detail = #status > 0 and table.concat(status, " · ") or "Open",
    }
  end
  for _, p in ipairs(projects) do
    if not open[p.label] then
      rows[#rows + 1] = {
        host = host, kind = "project", label = p.label, dir = p.dir,
        title = p.name, detail = p.location,
      }
    end
  end
  return rows
end

-- Script: the cache entry of another host. An entry without sessions is a
-- host that could not be reached, and note says what is missing. prev is the
-- host's entry from the last refresh, or {}.
local function remote_state(host, prev)
  local api, name = rex.server(host), host_name(host)
  -- A connection can only look inside sessions it is attached to.
  local sess, term
  if api.call("session.attach_all", { event_scope = "session" }) then
    sess, term = sessions(api)
  end
  if sess == nil then return { host = host, note = "cannot reach " .. name } end
  if term == nil then
    -- Folders are listed through a terminal, so with none open the host's
    -- projects are the ones found last time.
    local dirs = prev.dirs or {}
    return {
      host = host, home = prev.home or "", sessions = sess, dirs = dirs,
      note = #dirs == 0 and "no terminal on " .. name .. ": open one there to list its projects" or nil,
    }
  end
  local dirs, remote_home = remote_dirs(api, term)
  return { host = host, home = remote_home, sessions = sess, dirs = dirs }
end

-- When a call over the app's connection to a host last failed. Such a call
-- can take 10 s to fail, so the host is left alone for a while afterwards.
local failed_at = {}
local retry_after = 60

-- Action: the open sessions of host now, asked over the app's connection to
-- it, or nil when the app lent none or the call fails. cached is the host's
-- sessions in the cache, whose tab counts and directories are reused.
local function live_sessions(host, cached, lent)
  if not lent[host] then return nil end
  if failed_at[host] and os.time() - failed_at[host] < retry_after then return nil end
  local ok, api = pcall(rex.server, host)
  local r = ok and api.call("session.list")
  if not r then
    failed_at[host] = os.time()
    return nil
  end
  failed_at[host] = nil
  local known = {}
  for _, s in ipairs(cached) do known[s.id] = s end
  local out = {}
  for _, s in ipairs(r.sessions or {}) do
    local k = known[s.session_id]
    local n, dir = k and k.tabs, k and k.dir
    if k == nil then
      -- Opened since the refresh.
      local view = api.session.view{ session_id = s.session_id }
      n = view and #view.windows
    end
    out[#out + 1] = { id = s.session_id, label = s.label or "", tabs = n, dir = dir }
  end
  return out
end

-- This machine's open sessions and the labels of its hosts, from the server
-- rex talks to.
local function home_state()
  local sess, err = sessions(rex)
  if sess == nil then error("sessionizer: " .. tostring(err), 0) end
  local hosts = {}
  for _, h in ipairs((rex.call("hosts.list") or {}).hosts or {}) do
    hosts[#hosts + 1] = h.label
  end
  return { sessions = sess, hosts = hosts }
end

-- Run this file as a script with the CLI, which always talks to this
-- machine's server, and return what the script returned.
local function run_script(args)
  local argv = { cli, "do", script, "--json", "--args", rex.json.encode(args) }
  local r, err = rex.exec(argv, { timeout = 20 })
  if r == nil then error("sessionizer: " .. err, 0) end
  if not r.ok then
    error(r.stderr ~= "" and r.stderr or "sessionizer: the script failed", 0)
  end
  if r.stdout:find("%S") then return rex.json.decode(r.stdout) end
end

local function cached_hosts()
  local f = io.open(cache_file)
  if f == nil then return {} end
  local ok, entries = pcall(rex.json.decode, f:read("*a"))
  f:close()
  return ok and type(entries) == "table" and entries or {}
end

-- Script: rebuild the cache of the other hosts.
local function refresh()
  local prev = {}
  for _, e in ipairs(cached_hosts()) do
    prev[e.host] = e
  end
  local entries = {}
  for _, host in ipairs(rex.servers()) do
    entries[#entries + 1] = remote_state(host, prev[host] or {})
  end
  -- A rename keeps a reader from seeing half a file.
  local tmp = cache_file .. ".tmp"
  local f = io.open(tmp, "w")
  if f == nil then
    rex.exec{ "mkdir", "-p", cache }
    f = assert(io.open(tmp, "w"))
  end
  f:write(rex.json.encode(entries))
  f:close()
  assert(os.rename(tmp, cache_file))
end

-- The picker's items and a table from item id to row. This machine's rows are
-- fetched now and the other hosts' come from the cache, with their sessions
-- replaced by the live ones where the app can ask. Open sessions go
-- first, the current one last among them so the one used before sits on top,
-- then projects, then notes about hosts. The host name is shown only when
-- there is more than one host. away is true while the app shows a session of
-- another host.
local function list(current, away)
  local state = away and run_script{ home = true } or home_state()
  local sess, hosts = state.sessions or {}, state.hosts or {}
  local rows = host_rows("", home, sess, local_dirs(), current)

  local names
  if #hosts > 0 then
    names = { [""] = local_name() }
    for _, label in ipairs(hosts) do names[label] = host_name(label) end
    local lent = {}
    for _, name in ipairs(rex.servers()) do lent[name] = true end
    for _, e in ipairs(cached_hosts()) do
      -- Skip a host removed since the refresh.
      if type(e) == "table" and names[e.host] then
        -- A host the refresh could not reach is not asked either.
        if e.sessions then
          local sess = live_sessions(e.host, e.sessions, lent) or e.sessions
          for _, row in ipairs(host_rows(e.host, e.home or "", sess, e.dirs or {}, current)) do
            rows[#rows + 1] = row
          end
        end
        if e.note then rows[#rows + 1] = { host = e.host, kind = "note", title = e.note } end
      end
    end
  end

  local icons = { session = "terminal", current = "terminal", project = "folder", note = "server" }
  local items, by_id = {}, {}
  for _, kind in ipairs{ "session", "current", "project", "note" } do
    for _, row in ipairs(rows) do
      if row.kind == kind then
        local id = row.host .. "|" .. (row.session_id or row.dir or "")
        by_id[id] = row
        local detail = row.detail
        if names then
          detail = detail and (detail .. " · " .. names[row.host]) or names[row.host]
        end
        items[#items + 1] = {
          id = id, icon = icons[kind], title = row.title,
          subtitle = row.subtitle, detail = detail,
        }
      end
    end
  end
  return items, by_id, #hosts > 0
end

-- The session a project row stands for on the server behind api, created if
-- no session has its label.
local function project_session(api, row)
  local where = row.host == "" and "this machine" or row.host
  -- Reuse a session with the same label, in case one opened since the list.
  -- Rex does not enforce unique labels.
  local r, err = api.call("session.list")
  if r == nil then
    error("sessionizer: could not list sessions on " .. where .. ": " .. tostring(err), 0)
  end
  for _, s in ipairs(r.sessions or {}) do
    if s.label == row.label then return s.session_id end
  end
  r, err = api.call("session.create", {
    label = row.label,
    initial_windows = { {
      layout = rex.layout.block{ flavor = terminal .. ".shell", options = { cwd = row.dir } },
    } },
  })
  if r == nil then
    error("sessionizer: could not create session " .. row.label .. " in " .. row.dir
      .. " on " .. where .. ": " .. tostring(err), 0)
  end
  return r.session_id
end

-- Script: switch the app with client ID client on this server to a row of
-- another host, making a session for a project if needed. The request has to
-- go through the server that owns the session, which knows the app by its
-- label and not by the client ID it has here. Without a matching label, the
-- app is taken to be the only one connected there.
local function open_remote(row, client_id)
  local app
  for _, c in ipairs((rex.call("client.list") or {}).clients or {}) do
    if c.client_id == client_id then app = c.info and c.info.label end
  end
  local api = rex.server(row.host)
  local id = row.session_id or project_session(api, row)
  local match, apps = nil, {}
  for _, c in ipairs((api.call("client.list") or {}).clients or {}) do
    -- An app whose connection dropped stays listed as lost for a while, beside
    -- the entry of its new connection, and can't be asked.
    if c.info and c.info.kind == "app" and c.connection_state ~= "lost" then
      apps[#apps + 1] = c.client_id
      if app ~= nil and c.info.label == app then match = match or c.client_id end
    end
  end
  local client = match or (#apps == 1 and apps[1])
  if not client then error("sessionizer: no app to switch is connected to " .. row.host, 0) end
  local r, err = api.call("client.perform", {
    client_id = client, action = "session.select", args = { session_id = id },
  })
  if r == nil then
    error("sessionizer: could not switch to " .. id .. " on " .. row.host .. ": " .. tostring(err), 0)
  end
end

-- Action: switch the app that ran it to a row, making a session for a project
-- if needed. away is true while the app shows a session of another host.
local function open(row, ctx, away)
  if row.host ~= "" then
    run_script{ open = row, client = ctx.client_id }
    return
  end
  local id = row.session_id
  if id == nil then
    id = away and run_script{ session = row }.session_id or project_session(rex, row)
  end
  -- The app looks the session up on this server, whichever host it is showing.
  rex.client.queue("session.select", { session_id = id })
end

-- The row for text typed in the picker instead of a chosen row. Text with a
-- / or a leading ~ is a folder on this machine, relative to the home
-- directory unless absolute, and a folder not listed gets its ~ path as the
-- session's name. Any other text names a session that starts in the home
-- directory. rows is the picker's table from item id to row. Returns
-- nil when nothing was typed, and nil and a message when the folder doesn't
-- exist.
local function typed_row(text, rows)
  text = text:match("^%s*(.-)%s*$")
  if text == "" then return nil end
  if not (text:find("/") or text:find("^~")) then
    return { host = "", kind = "project", label = text, dir = home }
  end
  local dir = text:gsub("^~/?", home .. "/"):gsub("/+$", "")
  if dir:sub(1, 1) ~= "/" then dir = home .. "/" .. dir end
  if rows["|" .. dir] then return rows["|" .. dir] end
  local r = rex.exec{ "test", "-d", dir }
  if not (r and r.ok) then return nil, "no folder " .. text end
  -- The ~ path, which can't clash with a project's label.
  return { host = "", kind = "project", label = tilde(dir, home), dir = dir }
end

rex.action{
  name     = "sessionizer",
  title    = "Open Project Session...",
  keywords = "project session sessionizer switch",
  args     = { key = "string?", list = "boolean?" },
  run      = function(ctx, args)
    -- ctx.server names the host whose session the app is showing, if not ours.
    local away = ctx.server ~= nil and ctx.server ~= ""
    local items, rows, remote = list(ctx.session_id, away)
    if remote then
      -- Detached, or Rex would stop it when the action returns. Short timeout:
      -- a stuck host must not keep the refresh around.
      rex.exec.start({ cli, "--timeout", "2s", "do", script, "refresh=true" },
        { detach = true, stdout = false, stderr = false })
    end
    if args.list then return items end

    local key, why = args.key, nil
    if key == nil then
      key, why = rex.ui.pick{
        title       = "Sessions",
        placeholder = "Search or enter a name or path",
        items       = items,
        allow_other = true,
      }
      if key == nil then
        if why ~= "cancelled" then rex.log("warn", "sessionizer: " .. why) end
        return
      end
    end
    local row
    if type(key) == "table" then
      row, why = typed_row(key.text, rows)
      if row == nil then
        if why then error("sessionizer: " .. why, 0) end
        return
      end
    else
      row = rows[key]
      if row == nil then error("sessionizer: no row " .. key, 0) end
    end
    if row.kind == "note" then return end
    -- Let the macOS picker restore focus before switching sessions. Even
    -- queued actions can run too early, and rex.sleep only works in scripts.
    if args.key == nil then rex.exec{ "sleep", "0.15" } end
    open(row, ctx, away)
  end,
}

-- Run as a script by the action; rex.args is nil in init.lua.
local script_args = rex.args or {}
if script_args.refresh then
  refresh()
elseif script_args.open then
  open_remote(script_args.open, script_args.client)
elseif script_args.home then
  -- A connection can only look inside sessions it is attached to.
  rex.call("session.attach_all", { event_scope = "session" })
  return home_state()
elseif script_args.session then
  return { session_id = project_session(rex, script_args.session) }
end
