-- A fake `maki` global for driving the sidebar against scripted session, git and file state.
-- `load_plugin` is provided by tests/logic.rs and runs plugin/maki_sidebar.lua.

cols, rows = 160, 40
OPTS = nil -- a test sets this to override plugin options
current_session = "s1"
session = {
  id = "s1",
  cwd = "/repo",
  model = "anthropic/claude-sonnet-4-5",
  mode = "build",
  status = "working",
  cost = 5.9537,
  context_size = 182000,
  context_window = 1000000,
  usage = { input_tokens = 620000, output_tokens = 88000, cache_read_input_tokens = 18100000 },
}
-- `git status --porcelain -z` and `git diff --shortstat` output
git_status, git_shortstat = "", ""
-- `git rev-list --left-right --count @{u}...HEAD` output, nil for a branch with no upstream
git_upstream = nil
-- set to make jobstart throw, like a denied permission or a broken spawn
git_error = nil
-- set to make `diff --shortstat HEAD` fail, like a repo with no commits
unborn = false
-- `git status` exit code, or "timeout" to make jobwait give up on it
status_exit = 0
git_runs, diff_calls = 0, 0
-- what maki.provider.usage answers; nil is a provider with no usage endpoint
provider_usage = nil
-- set to make provider.usage throw, like a failed fetch
usage_error = nil
-- set to park provider.usage, like a slow provider, until resume_fetch()
provider_hang = false
usage_calls, usage_slug = 0, nil

shown = {}
opened, opens, win_visible = nil, 0, false
-- theme colors maki.ui.theme_color knows. No background or foreground by default, so
-- "auto" paints nothing unless a test sets them.
palette = { selection = "#1b1f29" }
warnings = {}
handlers = {}
commands = {}
flashed = nil
diff_env = nil -- env of the last git diff job
tasks = {}
local layers = {}

maki = {
  log = {
    info = function(_) end,
    warn = function(msg)
      warnings[#warnings + 1] = msg
    end,
  },
  split = function(s, sep, _)
    local out, start = {}, 1
    while true do
      local i = s:find(sep, start, true)
      if not i then
        out[#out + 1] = s:sub(start)
        return out
      end
      out[#out + 1] = s:sub(start, i - 1)
      start = i + #sep
    end
  end,
  async = {
    spawn = function(fn)
      local co = coroutine.create(fn)
      tasks[#tasks + 1] = co
      assert(coroutine.resume(co))
    end,
    sleep = function(ms)
      slept = ms
      coroutine.yield()
    end,
  },
  session = {
    current = function()
      return current_session
    end,
    read = function(_)
      return session
    end,
  },
  provider = {
    usage = function(slug)
      usage_calls, usage_slug = usage_calls + 1, slug
      if provider_hang then
        coroutine.yield()
      end
      if usage_error then
        error(usage_error)
      end
      if provider_usage == nil then
        return nil, slug .. " does not report usage"
      end
      return provider_usage
    end,
  },
  fn = {
    jobstart = function(argv, o)
      if git_error then
        error(git_error)
      end
      if argv[3] == "status" then
        git_runs = git_runs + 1
        return 1
      end
      if argv[3] == "rev-list" then
        return 4
      end
      diff_env = o and o.env
      return argv[5] == "HEAD" and 2 or 3
    end,
    jobwait = function(id, _)
      if id == 1 then
        if status_exit == "timeout" then
          return nil, "timed out"
        end
        return { stdout = git_status, exit_code = status_exit }
      end
      if id == 4 then
        return { stdout = git_upstream or "", exit_code = git_upstream and 0 or 128 }
      end
      diff_calls = diff_calls + 1
      if id == 2 and unborn then
        return { stdout = "", exit_code = 128 }
      end
      return { stdout = git_shortstat, exit_code = 0 }
    end,
  },
  api = {
    register_options = function(spec)
      local merged = {}
      for k, s in pairs(spec) do
        merged[k] = s.default
      end
      for k, v in pairs(OPTS or {}) do
        assert(spec[k], "unknown option " .. k)
        merged[k] = v
      end
      return merged
    end,
    create_autocmd = function(events, o)
      for _, e in ipairs(type(events) == "table" and events or { events }) do
        handlers[e] = function(ev)
          ev.event = e
          return o.callback(ev)
        end
      end
    end,
    -- Like maki: the last layer runs first, and one that throws is skipped.
    declare_slot = function(name, default, o)
      assert(name == "sidebar.sections", name)
      slot_capability = o and o.capability
      local function call(i, ...)
        if i == 0 then
          return default(...)
        end
        local args = { ... }
        local ok, value = pcall(layers[i], function(...)
          return call(i - 1, ...)
        end, ...)
        if ok then
          return value
        end
        return call(i - 1, table.unpack(args))
      end
      return function(...)
        return call(#layers, ...)
      end
    end,
    exec_autocmds = function(event, _)
      if handlers[event] then
        handlers[event]({})
      end
    end,
    register_command = function(spec)
      commands[spec.name] = spec.handler
    end,
    set_slot = function(name, fn)
      assert(name == "sidebar.sections", name)
      layers[#layers + 1] = fn
    end,
  },
  ui = {
    -- cells, like ratatui: count codepoints, not bytes
    truncate_text = function(t, w)
      if not utf8.len(t) or utf8.len(t) <= w then
        return { head = t, tail = "" }
      end
      local i = utf8.offset(t, w + 1) or (#t + 1)
      return { head = t:sub(1, i - 1), tail = t:sub(i) }
    end,
    display_width = function(t)
      return utf8.len(t)
    end,
    terminal_size = function()
      return { cols = cols, rows = rows }
    end,
    flash = function(msg)
      flashed = msg
    end,
    theme_color = function(n)
      return palette[n]
    end,
    -- a fresh table per call, like the host; the fg names the style so tests can trace it
    theme_style = function(n)
      return n ~= "unknown" and { fg = "fg:" .. n } or nil
    end,
    buf = function(_)
      return {
        -- as strict as maki's parse_line, which raises on any other shape
        set_lines = function(_, new)
          for i, line in ipairs(new) do
            if type(line) ~= "string" then
              assert(type(line) == "table", "line " .. i .. " must be a string or table of spans")
              for _, span in ipairs(line) do
                assert(type(span) == "table", "line " .. i .. ": span must be a table {text, style?}")
                assert(type(span[1]) == "string", "line " .. i .. ": span[1] must be a string")
                local style = type(span[2])
                assert(style == "nil" or style == "string" or style == "table", "line " .. i .. ": bad style")
              end
            end
          end
          shown = new
        end,
      }
    end,
    open_win = function(_, o)
      opened, opens, win_visible = o, opens + 1, o.visible ~= false
      return {
        is_open = function()
          return true
        end,
        is_visible = function()
          return win_visible
        end,
        show = function()
          win_visible = true
        end,
        hide = function()
          win_visible = false
        end,
        close = function() end,
      }
    end,
  },
}

-- Runs one turn of the resize poll: tasks[1] is parked in its sleep.
function tick()
  assert(coroutine.resume(tasks[1]))
end

-- Lets the last spawned task, a parked provider.usage fetch, finish.
function resume_fetch()
  assert(coroutine.resume(tasks[#tasks]))
end

-- Fires a host event for session s1.
function fire(event, data)
  data = data or {}
  data.session_id = data.session_id or "s1"
  handlers[event]({ data = data })
end

-- Repaints the way another plugin would, and returns the panel rows.
function refresh()
  handlers.SidebarRefresh({})
  return shown
end

-- Changes the git cache key, so the next render runs git again.
function touch()
  session.cost = (session.cost or 0) + 0.01
end

-- Appends {entry} to the sections list, the way a plugin layers the slot.
function layer(entry)
  maki.api.set_slot("sidebar.sections", function(prev, list)
    list = prev(list)
    list[#list + 1] = entry
    return list
  end)
end

function text(line)
  if type(line) == "string" then
    return line
  end
  local out = {}
  for _, span in ipairs(line) do
    out[#out + 1] = span[1]
  end
  return table.concat(out)
end

-- The first row containing {needle}, or nil.
function row(lines, needle)
  for i, line in ipairs(lines) do
    if text(line):find(needle, 1, true) then
      return line, i
    end
  end
end

function any(lines, needle)
  return row(lines, needle) ~= nil
end

-- Section titles in draw order, like "USAGE,FILES".
function heads(lines)
  local out = {}
  for _, line in ipairs(lines) do
    local title = text(line):match("▌ (%S+)")
    if title then
      out[#out + 1] = title
    end
  end
  return table.concat(out, ",")
end

-- The style of the first span whose text is exactly {needle}.
function style_of(lines, needle)
  for _, line in ipairs(lines) do
    if type(line) == "table" then
      for _, span in ipairs(line) do
        if span[1] == needle then
          return span[2]
        end
      end
    end
  end
end

function dump(lines)
  local out = {}
  for i, l in ipairs(lines) do
    out[#out + 1] = i .. ":" .. text(l)
  end
  return table.concat(out, " | ")
end
