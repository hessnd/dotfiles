-- Worktrunk for Rex: create, list, open, and remove git worktrees from the
-- command palette, using the repository of the focused pane.
--
--   require("worktrunk").setup()
--
-- Actions (bind them, find them in the palette, or run them with `rex do`):
--   worktrunk         List worktrees; open, create, or remove one. With
--                     json=true it returns the list instead of showing it.
--   worktrunk_new     Name a new branch and open its worktree in a new tab.
--                     Asks straight away on the default branch, and shows the
--                     list anywhere else.
--   worktrunk_remove  Tick worktrees to remove.
--
-- Worktrunk does every worktree operation; Rex only asks questions and opens
-- or closes tabs.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

M.config = {
  wt = "wt",             -- the worktrunk binary, a name or a full path
  -- Searched before the server's PATH, for wt, git, and worktrunk hooks.
  path = { "/opt/homebrew/bin", "/usr/local/bin", "~/.cargo/bin", "~/.local/bin" },
  keys = {
    new = "alt+cmd+b",           -- false leaves an action unbound
    manager = "alt+shift+cmd+b",
  },
  close_tabs = true,     -- close a removed worktree's tabs
  prompt_timeout = 300,  -- seconds a question stays open
  exec_timeout = 25,     -- seconds one wt command may take (actions get 30)
  -- layout(path, branch) returns the layout of a worktree's tab.
  layout = function(path)
    return rex.layout.block{ flavor = SHELL, options = { cwd = path } }
  end,
}

-- Small helpers ------------------------------------------------------------

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function strip_ansi(s)
  return (s:gsub("\27%[[%d;?]*[%a]", ""))
end

local function tilde(path)
  local home = os.getenv("HOME")
  if home and path:sub(1, #home + 1) == home .. "/" then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

local function inside(path, dir)
  return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

local function interactive(ctx)
  return ctx.origin == "key" or ctx.origin == "palette"
end

-- Reports a failure. A person gets a dialog they can read; a script gets an
-- error and a non-zero exit.
local function fail(ctx, title, message)
  message = trim(strip_ansi(message or ""))
  if message == "" then message = "unknown error" end
  if not interactive(ctx) then error(title .. ": " .. message, 0) end

  local items = {}
  for line in message:gmatch("[^\r\n]+") do
    if #items == 12 then break end
    items[#items + 1] = { id = tostring(#items + 1), title = trim(line) }
  end
  rex.ui.pick{
    title = title,
    placeholder = "Press Escape to dismiss",
    items = items,
    timeout = M.config.prompt_timeout,
  }
end

-- Rex --------------------------------------------------------------------

-- The directory a terminal block is in: what its shell last reported, or
-- failing that where its foreground process is.
local function block_dir(block_id)
  local r = rex.block.call(TERMINAL, "pwd", { block_id = block_id })
  local pwd = r and r.pwd
  if pwd and pwd ~= "" then
    pwd = pwd:gsub("^file://[^/]*", "")
    pwd = pwd:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    return pwd
  end
  local p = rex.block.call(TERMINAL, "process", { block_id = block_id })
  if p then
    if p.foreground and p.foreground.cwd then return p.foreground.cwd end
    for _, a in ipairs(p.ancestors or {}) do
      if a.cwd then return a.cwd end
    end
  end
  return nil
end

-- The worktree a directory belongs to: the one with the longest path that
-- contains it, so worktrees nested inside the main one resolve correctly.
local function worktree_of(dir, repo)
  local best
  for _, w in ipairs(repo.worktrees) do
    if inside(dir, w.path) and (best == nil or #w.path > #best.path) then
      best = w
    end
  end
  return best
end

-- Every window of the session with the worktrees its terminals are in.
local function windows(repo)
  local view = rex.session.view{}
  local out = {}
  for _, win in ipairs(view and view.windows or {}) do
    local entry = { window_id = win.window_id, total = 0, paths = {} }
    for _, layer in ipairs(win.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        entry.total = entry.total + 1
        local dir = b.creator_name == TERMINAL and block_dir(b.block_id)
        local w = dir and worktree_of(dir, repo)
        if w then entry.paths[w.path] = (entry.paths[w.path] or 0) + 1 end
      end
    end
    out[#out + 1] = entry
  end
  return out
end

-- Focuses the tab already showing a worktree, or opens one for it.
local function open(ctx, repo, w)
  for _, win in ipairs(windows(repo)) do
    if win.total > 0 and win.paths[w.path] == win.total then
      rex.session.focus_window{ window_id = win.window_id }
      return { window_id = win.window_id, path = w.path, branch = w.branch }
    end
  end
  local win, err = rex.session.new_window{
    window_label = w.label,
    layout = M.config.layout(w.path, w.branch),
  }
  if win == nil then
    return fail(ctx, "Couldn't open a tab", err)
  end
  return { window_id = win.window_id, path = w.path, branch = w.branch }
end

-- Worktrunk --------------------------------------------------------------

-- The server may have started with a bare PATH, so add the usual places
-- worktrunk, git, and hook tools are installed.
local function search_path()
  local home = os.getenv("HOME") or ""
  local dirs = {}
  for _, d in ipairs(M.config.path) do
    dirs[#dirs + 1] = (d:gsub("^~", home))
  end
  dirs[#dirs + 1] = os.getenv("PATH") or "/usr/bin:/bin"
  return table.concat(dirs, ":")
end

-- Finds a program in the search path, because rex.exec looks a bare name up
-- in the server's own PATH.
local function resolve(program)
  if program:find("/", 1, true) then return program end
  for dir in search_path():gmatch("[^:]+") do
    local f = io.open(dir .. "/" .. program, "r")
    if f then
      f:close()
      return dir .. "/" .. program
    end
  end
  return program
end

local function run(argv, timeout)
  argv[1] = resolve(argv[1])
  return rex.exec(argv, {
    timeout = timeout or M.config.exec_timeout,
    env = { PATH = search_path(), NO_COLOR = "1" },
  })
end

local function wt(dir, args)
  local argv = { M.config.wt, "-C", dir }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = run(argv)
  if r == nil then
    return nil, "Couldn't run " .. M.config.wt .. ": " .. tostring(err)
  end
  if not r.ok then
    if r.timed_out then
      return nil, "wt " .. args[1] .. " took longer than "
        .. M.config.exec_timeout .. " seconds and was stopped"
    end
    local msg = r.stderr ~= "" and r.stderr or r.stdout
    return nil, msg
  end
  return r
end

-- Reads the repository of the focused pane from `wt list`.
local function load(ctx, args)
  local dir = args.cwd or (ctx.block_id and block_dir(ctx.block_id))
  if dir == nil then
    return nil, "The focused pane hasn't reported a working directory."
  end
  local r, err = wt(dir, { "list", "--format", "json" })
  if r == nil then
    if err:find("not a git repository", 1, true) then
      err = tilde(dir) .. " isn't inside a git repository."
    end
    return nil, err
  end
  local data, derr = rex.json.decode(r.stdout)
  if type(data) ~= "table" or type(data.items) ~= "table" then
    return nil, "Couldn't read wt list output: " .. tostring(derr)
  end

  local repo = {
    default_branch = data.repo and data.repo.default_branch,
    worktrees = {},
  }
  for _, item in ipairs(data.items) do
    local t = item.worktree
    if t and t.path then
      local c = t.changes or {}
      local w = {
        path = t.path,
        branch = item.branch,
        label = item.branch or ("detached " .. (item.head and item.head.short_sha or "")),
        main = t.main == true,
        current = t.current == true,
        dirty = c.staged or c.modified or c.untracked or c.renamed
          or c.deleted or c.conflicted or false,
        symbols = item.display and item.display.symbols or "",
        subject = item.head and item.head.subject,
      }
      repo.worktrees[#repo.worktrees + 1] = w
      if w.main then repo.main = w end
      if w.current then repo.current = w end
    end
  end
  -- A bare repository has no main worktree; any directory works for -C.
  repo.root = repo.main and repo.main.path or dir
  return repo
end

local function find(repo, name)
  for _, w in ipairs(repo.worktrees) do
    if w.branch == name or w.path == name then return w end
  end
end

-- Creates the worktree for a branch, making the branch when it's new, and
-- opens it in a tab.
local function create(ctx, repo, name, base)
  name = trim(name):gsub("%s+", "-")
  if name == "" then return end

  local existing = find(repo, name)
  if existing then return open(ctx, repo, existing) end

  local ok = run({ "git", "check-ref-format", "--branch", name })
  if ok == nil or not ok.ok then
    return fail(ctx, "Invalid branch name", '"' .. name .. '" isn\'t a valid git branch name.')
  end

  -- An existing branch without a worktree gets one; a new name is branched
  -- from the base, which worktrunk defaults to the default branch.
  local has = run({ "git", "-C", repo.root, "show-ref", "--verify", "--quiet",
    "refs/heads/" .. name })
  local args = { "switch", "--no-cd", "--format", "json" }
  if not (has and has.ok) then
    args[#args + 1] = "--create"
    if base then
      args[#args + 1] = "--base"
      args[#args + 1] = base
    end
  end
  args[#args + 1] = name

  local r, err = wt(repo.root, args)
  if r == nil then
    return fail(ctx, "Couldn't create " .. name, err)
  end
  local out = rex.json.decode(r.stdout)
  if type(out) ~= "table" or out.path == nil then
    return fail(ctx, "Couldn't create " .. name, "wt switch didn't report a path.\n" .. r.stdout)
  end

  local w = { path = out.path, branch = out.branch or name, label = out.branch or name }
  repo.worktrees[#repo.worktrees + 1] = w
  return open(ctx, repo, w)
end

-- Removes one worktree. Worktrunk refuses a dirty one unless forced, and only
-- deletes the branch when it's merged.
local function remove_one(repo, w, force)
  local args = { "remove", "--foreground", "--format", "json" }
  if force then args[#args + 1] = "--force" end
  args[#args + 1] = w.branch or w.path
  return wt(repo.root, args)
end

-- Closes the tabs whose terminals are all in a removed worktree, keeping at
-- least one tab in the session.
local function close_tabs(repo, before, removed)
  if not M.config.close_tabs then return end
  local closing, kept = {}, 0
  for _, win in ipairs(before) do
    local gone = 0
    for path, n in pairs(win.paths) do
      if removed[path] then gone = gone + n end
    end
    if win.total > 0 and gone == win.total then
      closing[#closing + 1] = win.window_id
    else
      kept = kept + 1
    end
  end
  if #closing == 0 then return end
  if kept == 0 and repo.main then
    rex.session.new_window{
      window_label = repo.main.label,
      layout = M.config.layout(repo.main.path, repo.main.branch),
    }
  end
  for _, id in ipairs(closing) do
    rex.session.close_window{ window_id = id }
  end
end

local function remove(ctx, repo, targets, force)
  local before = windows(repo)
  local removed, results = {}, {}
  for _, w in ipairs(targets) do
    local r, err = remove_one(repo, w, force)
    if r == nil and w.dirty and not force and interactive(ctx) then
      local choice = rex.ui.pick{
        title = w.label .. " has uncommitted changes",
        timeout = M.config.prompt_timeout,
        items = {
          { id = "keep", title = "Keep worktree", subtitle = tilde(w.path), icon = "branch" },
          { id = "force", title = "Force remove",
            subtitle = "Discards staged, modified, and untracked files" },
        },
      }
      if choice == "force" then
        r, err = remove_one(repo, w, true)
      else
        err = nil
      end
    end
    if r ~= nil then
      removed[w.path] = true
      results[#results + 1] = { branch = w.branch, path = w.path }
    elseif err ~= nil then
      close_tabs(repo, before, removed)
      return fail(ctx, "Couldn't remove " .. w.label, err)
    end
  end
  close_tabs(repo, before, removed)
  return { removed = results }
end

-- UI ---------------------------------------------------------------------

local function row(w)
  local detail = w.symbols
  if w.current then detail = trim("current " .. detail) end
  return {
    id = "wt:" .. w.path,
    title = w.label,
    subtitle = tilde(w.path),
    icon = "branch",
    detail = detail ~= "" and detail or nil,
  }
end

local function ask_new(ctx, repo)
  local base = repo.default_branch or "the default branch"
  local name, why, detail = rex.ui.input{
    title = "New worktree from " .. base,
    placeholder = "Branch name, such as feature/login",
    confirm = "Create worktree",
    timeout = M.config.prompt_timeout,
  }
  if name == nil then
    if why ~= "cancelled" and why ~= "timeout" then
      rex.log("warn", "worktrunk: " .. why .. " " .. (detail or ""))
    end
    return
  end
  return create(ctx, repo, name)
end

local manager

local function ask_remove(ctx, repo, back)
  local items, by_id = {}, {}
  for _, w in ipairs(repo.worktrees) do
    if not w.main then
      local it = row(w)
      items[#items + 1] = it
      by_id[it.id] = w
    end
  end
  if #items == 0 then
    return fail(ctx, "No worktrees to remove", "Only the main worktree exists.")
  end
  local ids = rex.ui.pick{
    title = "Remove worktrees",
    placeholder = "Filter worktrees",
    confirm = "Remove",
    multiple = true,
    items = items,
    timeout = M.config.prompt_timeout,
  }
  if ids == nil or #ids == 0 then return end
  local targets = {}
  for _, id in ipairs(ids) do targets[#targets + 1] = by_id[id] end
  local result = remove(ctx, repo, targets, false)
  -- Show the list again so the result is visible.
  if back and result then
    local fresh = load(ctx, { cwd = repo.root })
    if fresh then return manager(ctx, fresh) end
  end
  return result
end

manager = function(ctx, repo)
  local base = repo.default_branch or "the default branch"
  local items = {
    { id = "@new", title = "New worktree…", subtitle = "Branch from " .. base, icon = "plus" },
  }
  local by_id, removable = {}, false
  for _, w in ipairs(repo.worktrees) do
    local it = row(w)
    items[#items + 1] = it
    by_id[it.id] = w
    if not w.main then removable = true end
  end
  if removable then
    items[#items + 1] = { id = "@remove", title = "Remove worktrees…",
      subtitle = "Choose worktrees to delete" }
  end

  local choice = rex.ui.pick{
    title = "Worktrees",
    placeholder = "Filter, or type a new branch name",
    items = items,
    allow_other = true,
    timeout = M.config.prompt_timeout,
  }
  if choice == nil then return end
  if type(choice) == "table" then return create(ctx, repo, choice.text) end
  if choice == "@new" then return ask_new(ctx, repo) end
  if choice == "@remove" then return ask_remove(ctx, repo, true) end
  return open(ctx, repo, by_id[choice])
end

-- Actions ----------------------------------------------------------------

local function with_repo(fn)
  return function(ctx, args)
    local repo, err = load(ctx, args)
    if repo == nil then return fail(ctx, "Worktrunk", err) end
    return fn(ctx, args, repo)
  end
end

function M.setup(opts)
  for k, v in pairs(opts or {}) do
    if k == "keys" then
      for name, key in pairs(v) do M.config.keys[name] = key end
    else
      M.config[k] = v
    end
  end

  rex.action{
    name = "worktrunk",
    title = "Worktrunk: Worktrees…",
    description = "List this repository's worktrees; open, create, or remove one.",
    category = "Worktrunk",
    keywords = "wt git worktree branch list switch",
    args = { json = "boolean?", cwd = "string?" },
    run = with_repo(function(ctx, args, repo)
      if args.json then
        local list = {}
        for _, w in ipairs(repo.worktrees) do
          list[#list + 1] = { branch = w.branch, path = w.path, main = w.main,
            current = w.current, dirty = w.dirty }
        end
        return { default_branch = repo.default_branch, worktrees = list }
      end
      return manager(ctx, repo)
    end),
  }

  rex.action{
    name = "worktrunk_new",
    title = "Worktrunk: New Worktree…",
    description = "Name a branch and open its worktree in a new tab.",
    category = "Worktrunk",
    keywords = "wt git worktree branch create",
    args = { name = "string?", base = "string?", cwd = "string?" },
    run = with_repo(function(ctx, args, repo)
      if args.name then return create(ctx, repo, args.name, args.base) end
      local on_default = repo.current and repo.current.branch ~= nil
        and repo.current.branch == repo.default_branch
      if on_default then return ask_new(ctx, repo) end
      return manager(ctx, repo)
    end),
  }

  rex.action{
    name = "worktrunk_remove",
    title = "Worktrunk: Remove Worktrees…",
    description = "Remove worktrees; worktrunk deletes their branches when merged.",
    category = "Worktrunk",
    keywords = "wt git worktree branch delete",
    args = { branch = "string?", force = "boolean?", cwd = "string?" },
    run = with_repo(function(ctx, args, repo)
      if args.branch == nil then return ask_remove(ctx, repo, false) end
      local w = find(repo, args.branch)
      if w == nil then
        return fail(ctx, "Worktrunk", "No worktree for " .. args.branch .. ".")
      end
      if w.main then
        return fail(ctx, "Worktrunk", "The main worktree can't be removed.")
      end
      return remove(ctx, repo, { w }, args.force == true)
    end),
  }

  local keys = M.config.keys
  if keys.new then rex.bind(keys.new, "worktrunk_new") end
  if keys.manager then rex.bind(keys.manager, "worktrunk") end
end

return M
