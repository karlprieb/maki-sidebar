-- Session sidebar: context bar, usage and changed files in a side split.
-- Docked rather than floating so it keeps its columns, and hidden when the terminal is narrow.

-- The panel hides once the chat would get fewer than `min_chat` columns (MAIN_MIN by default),
-- and comes back only when it gets SHOW_GAP more, so a terminal at the edge does not flicker.
local MAIN_MIN = 88
local SHOW_GAP = 8
-- maki has no resize event, and a hidden window reports none, so poll the terminal size.
local RESIZE_POLL_MS = 1000
local MAX_FILES = 20
-- context and limit bars turn yellow, then red, at these percentages
local WARN_PCT = 70
local FULL_PCT = 90
-- provider usage is a live fetch, so LIMITS asks again at most this often, and only on a redraw
local LIMITS_REFRESH_S = 300
-- "auto" background: the theme background moved this far toward the foreground, so it is a
-- little darker on a light theme and a little lighter on a dark one, even a near-black one.
local BG_BLEND = 0.06

local SLOT = "sidebar.sections"

local opts = maki.api.register_options({
  width = { default = 36, min = 10, desc = "Panel width in columns." },
  side = { default = "right", desc = 'Where the panel docks: "right" or "left".' },
  min_chat = { default = MAIN_MIN, min = 20, desc = "Columns the chat keeps. The panel hides below this." },
  -- off by default: maki draws its status bar under every split, so a tinted panel stops one row short
  background = { default = "", desc = 'Panel background: "" for none, "auto", a theme color name, or "#rrggbb".' },
  sections = {
    default = "",
    desc = "Comma-separated section ids in draw order. Unlisted sections are hidden. Empty draws every section.",
  },
})
if opts.side ~= "right" and opts.side ~= "left" then
  error('maki-sidebar: side must be "right" or "left", got "' .. opts.side .. '"', 0)
end
local HEX = "^#%x%x%x%x%x%x$"
if opts.background:sub(1, 1) == "#" and not opts.background:match(HEX) then
  error('maki-sidebar: background must be "#rrggbb", got "' .. opts.background .. '"', 0)
end

local prefs = {}
for id in opts.sections:gmatch("[^,%s]+") do
  prefs[#prefs + 1] = id
end

local win, buf, sid, git_key, git_files, git_stat
-- per session id: the data of the last TurnEnd or TurnError, and whether it is auto-compacting now
local last_turn, compacting = {}, {}
-- provider slug -> { at, usage }: the last maki.provider.usage answer for that provider
local limits = {}

-- One column stays empty on the chat side as a margin. Content is cut to CONTENT, so on
-- the left the last column stays empty on its own; on the right each row gets a leading space.
local CONTENT = opts.width - 1
local PAD = opts.side == "right" and " " or ""

-- Theme style names, resolved by the UI at paint time, so a live theme switch follows.
-- Span styles come from the theme's [ui] table; the syntax names like "diff.plus"
-- are for highlighted code only and resolve to nothing here.
local ACCENT = "accent"
local DIM = "status_dim"
local GREEN = "tool_success"
local RED = "tool_error"
local YELLOW = "todo_in_progress"
-- porcelain letters: M modified, A added, D deleted, R renamed, ?? untracked.
local STATUS = { M = YELLOW, A = GREEN, D = RED, R = ACCENT, ["??"] = DIM }

local function styled(text, style)
  return { { maki.ui.truncate_text(text, CONTENT).head, style or DIM } }
end

local function tokens(n)
  n = n or 0
  if n < 1000 then
    return tostring(n)
  end
  if n < 999500 then -- rounds to 1000k otherwise
    return ("%.0fk"):format(n / 1000)
  end
  return ("%.1fM"):format(n / 1000000)
end

-- "▌ LABEL ──────" with the rule filling whatever is left of the width. Badges sit
-- after the title, and the gap before the rule is added here so a badge never needs
-- to carry its own trailing space.
local function header(label, extra)
  -- span colors take hex or ANSI names, not theme names, so the theme color is looked up here
  local spans = { { "▌ ", ACCENT }, { label .. " ", { fg = maki.ui.theme_color("comment"), bold = true } } }
  local used = 2 + maki.ui.display_width(label) + 1
  for _, s in ipairs(extra or {}) do
    local text = maki.ui.truncate_text(s[1], math.max(0, CONTENT - used)).head
    if text == "" then
      break
    end
    spans[#spans + 1] = { text, s[2] }
    used = used + maki.ui.display_width(text)
  end
  if #spans > 2 and used < CONTENT then
    spans[#spans + 1] = { " ", DIM }
    used = used + 1
  end
  spans[#spans + 1] = { ("─"):rep(math.max(0, CONTENT - used)), DIM }
  return spans
end

local function status_style(code)
  return STATUS[code] or DIM
end

-- shortstat is one line: maki keeps only a 20-line tail of output that lands before jobwait.
local function shortstat(cwd, ref)
  -- C locale: git translates "insertions" and "deletions", which the parser matches.
  return maki.fn.jobstart(
    { "git", "--no-optional-locks", "diff", "--shortstat", ref },
    { cwd = cwd, stderr = false, env = { LC_ALL = "C" } }
  )
end

-- status and diff run side by side, so a render waits for the slower one only.
-- porcelain v1 with -z: NUL-separated, and paths are never C-quoted, so non-ASCII
-- and spaces show up as-is. A rename/copy emits "R  new\0old\0": the new path is the
-- entry itself, the old one is the next field.
local function git(cwd)
  local files = {}
  local id = maki.fn.jobstart(
    { "git", "--no-optional-locks", "status", "--porcelain", "-z" },
    { cwd = cwd, stderr = false }
  )
  local diff = shortstat(cwd, "HEAD")
  -- "behind\tahead" against the upstream; exits non-zero when the branch has none
  local upstream = maki.fn.jobstart(
    { "git", "--no-optional-locks", "rev-list", "--left-right", "--count", "@{u}...HEAD" },
    { cwd = cwd, stderr = false }
  )
  if id then
    local res = maki.fn.jobwait(id, 3000)
    if res and res.exit_code == 0 then
      local fields = maki.split(res.stdout or "", "\0", { plain = true })
      local i = 1
      while fields[i] do
        local entry = fields[i]
        if #entry > 3 then
          local code = entry:sub(1, 2)
          local letter = code == "??" and "??" or code:gsub("^[ ?]", ""):sub(1, 1)
          files[#files + 1] = { letter, entry:sub(4) }
          -- R and C carry the source path in the next field
          if code:find("[RC]") then
            i = i + 1
          end
        end
        i = i + 1
      end
    end
  end
  local added, removed = 0, 0
  local res = diff and maki.fn.jobwait(diff, 3000)
  -- `diff HEAD` errors in a repo with no commits yet: fall back to the index.
  if not (res and res.exit_code == 0) then
    diff = shortstat(cwd, "--cached")
    res = diff and maki.fn.jobwait(diff, 3000)
  end
  if res and res.exit_code == 0 then
    local out = res.stdout or ""
    added = tonumber(out:match("(%d+) insertion")) or 0
    removed = tonumber(out:match("(%d+) deletion")) or 0
  end
  local behind, ahead = 0, 0
  res = upstream and maki.fn.jobwait(upstream, 3000)
  if res and res.exit_code == 0 then
    local b, a = (res.stdout or ""):match("(%d+)%s+(%d+)")
    behind, ahead = tonumber(b) or 0, tonumber(a) or 0
  end
  return files, { added = added, removed = removed, ahead = ahead, behind = behind }
end

-- A denied `run` permission must not kill the render. Only a permission denial latches:
-- a transient git failure should be retried on the next turn, not disable it for good.
local git_denied

local function refresh_git(cwd)
  if git_denied then
    return {}, { added = 0, removed = 0, off = true }
  end
  local ok, files, stat = pcall(git, cwd)
  if not ok then
    if tostring(files):find("permission denied", 1, true) then
      git_denied = true
      maki.log.info("sidebar: git status off: " .. tostring(files))
    else
      maki.log.warn("sidebar: git failed: " .. tostring(files))
    end
    return {}, { added = 0, removed = 0, off = true }
  end
  return files, stat
end

local function visible(cols, shown)
  return cols >= opts.width + opts.min_chat + (shown and 0 or SHOW_GAP)
end

-- nil unless both are "#rrggbb": the system theme follows the terminal, which has no hex to blend.
local function blend(a, b, t)
  if not (a and b and a:match(HEX) and b:match(HEX)) then
    return nil
  end
  local out = "#"
  for i = 2, 6, 2 do
    local x, y = tonumber(a:sub(i, i + 1), 16), tonumber(b:sub(i, i + 1), 16)
    out = out .. ("%02x"):format(math.floor(x + (y - x) * t + 0.5))
  end
  return out
end

local bg_warned = false

-- Resolved on every draw, so a theme name follows a theme switch at the next redraw.
local function panel_bg()
  local v = opts.background
  if v == "" or v:sub(1, 1) == "#" then
    return v ~= "" and v or nil
  end
  if v == "auto" then
    return blend(maki.ui.theme_color("background"), maki.ui.theme_color("foreground"), BG_BLEND)
  end
  local color = maki.ui.theme_color(v)
  if not color and not bg_warned then
    bg_warned = true
    maki.log.warn('sidebar: background "' .. v .. '" is not a theme color')
  end
  return color
end

-- The track is the theme's surface color as a background, so the empty cells read as a
-- lighter strip instead of dark glyphs on the default background. Themes without a
-- `selection` palette entry fall back to the dim style alone.
local function track_style()
  local color = maki.ui.theme_color("selection")
  if not color or color == panel_bg() then -- the track must not vanish into the panel
    color = maki.ui.theme_color("current_line")
  end
  if color then
    return { bg = color, fg = color }
  end
  return DIM
end

local function bar(used, total, width)
  local n = math.min(width, math.floor(math.min(used, total) / total * width))
  return { { ("█"):rep(n), GREEN }, { ("█"):rep(width - n), track_style() } }
end

local function meter(used, total, width)
  local pct = math.floor(used * 100 / total)
  local color = pct >= FULL_PCT and RED or pct >= WARN_PCT and YELLOW or GREEN
  local label = ("%d%%"):format(pct)
  local row = bar(used, total, width - #label - 2)
  row[1][2] = color
  row[#row + 1] = { "  " .. label, color }
  return row
end

local function countdown(ms)
  local s = math.max(0, math.floor(ms / 1000) - os.time())
  if s >= 86400 then
    return ("%dd%dh"):format(s // 86400, s % 86400 // 3600)
  end
  if s >= 3600 then
    return ("%dh%dm"):format(s // 3600, s % 3600 // 60)
  end
  return ("%dm"):format(math.ceil(s / 60))
end

local function provider_of(s)
  return type(s.model) == "string" and s.model:match("^([^/]+)/") or nil
end

-- The fetch runs in its own task so a slow provider never holds the redraw, and its answer
-- repaints through SidebarRefresh. `at` is set first, so a failing provider is asked again
-- only after LIMITS_REFRESH_S, and a failed fetch keeps the last answer.
local function refresh_limits(slug)
  local mine = limits[slug]
  if mine and os.time() - mine.at < LIMITS_REFRESH_S then
    return
  end
  mine = { at = os.time(), usage = mine and mine.usage }
  limits[slug] = mine
  maki.async.spawn(function()
    local ok, usage = pcall(maki.provider.usage, slug)
    if not ok then
      maki.log.warn("sidebar: limits: " .. tostring(usage))
    elseif type(usage) == "table" then
      mine.usage = usage
      maki.api.exec_autocmds("SidebarRefresh")
    end
  end)
end

local function usage_for(s)
  local mine = limits[provider_of(s)]
  return mine and mine.usage or {}
end

local USAGE = {
  id = "usage",
  title = "USAGE",
  -- before the first response there is little to report: session.read() gives usage {} and
  -- no cost, so the block shows only for a badge or a turn result.
  hidden = function(ctx)
    local s, u = ctx.session, ctx.session.usage or {}
    return (u.input_tokens or 0) == 0
      and (u.output_tokens or 0) == 0
      and s.cost == nil
      and not last_turn[s.id]
      and not compacting[s.id]
      and (s.queue and s.queue.count or 0) == 0
  end,
  badges = function(ctx)
    local extra = {}
    local queued = ctx.session.queue and ctx.session.queue.count or 0
    if queued > 0 then
      extra[#extra + 1] = { ("%d queued"):format(queued), YELLOW }
    end
    if compacting[ctx.session.id] then
      extra[#extra + 1] = { (#extra > 0 and " " or "") .. "compacting", YELLOW }
    end
    return extra
  end,
  draw = function(ctx)
    local s = ctx.session
    local lines = {}
    -- context bar first: how full the window is colours every other number here
    local used, total = s.context_size, s.context_window
    if total and total > 0 and used then
      lines[#lines + 1] = meter(used, total, ctx.width)
      lines[#lines + 1] = ctx.style(("%s / %s tokens"):format(ctx.tokens(used), ctx.tokens(total)))
    else
      lines[#lines + 1] = ctx.style("context unknown")
    end
    local u = s.usage or {}
    lines[#lines + 1] = ctx.style(("in %s  out %s"):format(ctx.tokens(u.input_tokens), ctx.tokens(u.output_tokens)))
    local cache = (u.cache_read_input_tokens or 0) + (u.cache_creation_input_tokens or 0)
    if cache > 0 then
      lines[#lines + 1] = ctx.style(("cache %s"):format(ctx.tokens(cache)))
    end
    if s.cost then
      lines[#lines + 1] = ctx.style(("cost $%.2f"):format(s.cost))
    end
    local turn = last_turn[s.id]
    if turn and turn.message then
      lines[#lines + 1] = ctx.style("error: " .. tostring(turn.message):match("[^\n]*"), RED)
    elseif turn then
      local row = ("last turn $%.2f"):format(turn.cost or 0)
      if turn.list_cost and math.abs(turn.list_cost - (turn.cost or 0)) >= 0.005 then
        row = row .. ("  list $%.2f"):format(turn.list_cost)
      end
      lines[#lines + 1] = ctx.style(row)
      if turn.reason and turn.reason ~= "finished" then
        lines[#lines + 1] = ctx.style("stopped: " .. turn.reason, YELLOW)
      end
    end
    return lines
  end,
}

-- The provider's own quotas, the data behind /usage. A provider with no usage endpoint
-- answers nil, so the section stays hidden for API-key users.
local LIMITS = {
  id = "limits",
  title = "LIMITS",
  hidden = function(ctx)
    return #(usage_for(ctx.session).limits or {}) == 0
  end,
  badges = function(ctx)
    local plan = usage_for(ctx.session).plan
    return type(plan) == "string" and { { plan, DIM } } or nil
  end,
  draw = function(ctx)
    local lines = {}
    for _, l in ipairs(usage_for(ctx.session).limits) do
      -- shortcut: the countdown moves only on a redraw, so it can lag while the session is idle
      local right = type(l.reset_at) == "number" and countdown(l.reset_at) or tostring(l.detail or "")
      right = ctx.text(right, ctx.width).head
      local width = maki.ui.display_width(right)
      local label = ctx.text(tostring(l.label or ""), math.max(0, ctx.width - width - 1)).head
      local gap = math.max(0, ctx.width - maki.ui.display_width(label) - width)
      lines[#lines + 1] = { { label }, { (" "):rep(gap) .. right, DIM } }
      if type(l.percentage) == "number" then
        lines[#lines + 1] = meter(l.percentage, 100, ctx.width)
      end
    end
    return lines
  end,
}

local FILES = {
  id = "files",
  title = "FILES",
  -- nothing changed: drop the header and the "clean" row. git being unavailable
  -- still shows, so an empty list never reads as a clean tree by accident.
  hidden = function()
    local files, stat = git_files or {}, git_stat or {}
    return #files == 0 and not stat.off and (stat.ahead or 0) == 0 and (stat.behind or 0) == 0
  end,
  badges = function()
    local stat = git_stat or {}
    local extra = {}
    for _, b in ipairs({
      { "+", stat.added, GREEN },
      { "-", stat.removed, RED },
      { "↑", stat.ahead, ACCENT },
      { "↓", stat.behind, ACCENT },
    }) do
      if (b[2] or 0) > 0 then
        extra[#extra + 1] = { (#extra > 0 and " " or "") .. b[1] .. b[2], b[3] }
      end
    end
    return extra
  end,
  draw = function(ctx)
    local files = git_files or {}
    if #files == 0 then
      return { ctx.style(git_stat and git_stat.off and "git off" or "clean") }
    end
    local lines = {}
    local room = math.max(0, ctx.rows - 1) -- one row for the overflow marker
    for i = 1, math.min(#files, room, MAX_FILES) do
      local f = files[i]
      local path = maki.ui.truncate_text("  " .. f[2], ctx.width - maki.ui.display_width(f[1])).head
      lines[#lines + 1] = { { f[1], status_style(f[1]) }, { path } }
    end
    if #lines < #files then
      lines[#lines + 1] = ctx.style(("… %d more"):format(#files - #lines))
    end
    return lines
  end,
}

-- Other plugins add sections by layering the slot and appending to the list passing
-- through. There is no registry: the set is what the loaded plugins say on each render,
-- so an unloaded plugin's section leaves with its layer. The layer only hands over tables,
-- and draw gets the same metadata maki.session.read gives anyone, so layering is free.
local collect = maki.api.declare_slot(SLOT, function(list)
  return list
end, { capability = {} })

-- A later entry with a taken id replaces the earlier one in place. An entry with `into`
-- adds its lines to the end of that section's body instead of making a section.
local function gather()
  local list = collect({ USAGE, LIMITS, FILES })
  if type(list) ~= "table" then
    list = { USAGE, LIMITS, FILES }
  end
  local secs, index, extra = {}, {}, {}
  for _, s in ipairs(list) do
    if
      type(s) == "table"
      and type(s.id) == "string"
      and (s.title == nil or type(s.title) == "string")
      and (s.draw == nil or type(s.draw) == "function")
    then
      if type(s.into) == "string" then
        if s.draw then
          extra[s.into] = extra[s.into] or {}
          table.insert(extra[s.into], s)
        end
      elseif index[s.id] then
        secs[index[s.id]] = s
      else
        secs[#secs + 1] = s
        index[s.id] = #secs
      end
    end
  end
  if #prefs == 0 then
    return secs, extra
  end
  -- Unknown ids are skipped so a typo cannot blank the panel.
  local picked, seen = {}, {}
  for _, id in ipairs(prefs) do
    if index[id] and not seen[id] then
      seen[id] = true
      picked[#picked + 1] = secs[index[id]]
    end
  end
  return picked, extra
end

-- A line is a string or a list of { text, style? } spans, the shapes buf:set_lines takes.
-- Anything else from another plugin would make set_lines raise and freeze the panel.
local function is_line(line)
  if type(line) == "string" then
    return true
  end
  if type(line) ~= "table" then
    return false
  end
  for _, span in ipairs(line) do
    local style = type(span) == "table" and type(span[2])
    if
      type(span) ~= "table"
      or type(span[1]) ~= "string"
      or not (style == "nil" or style == "string" or style == "table")
    then
      return false
    end
  end
  return true
end

-- A draw function returns lines or one line, since ctx.style() returns a single line and
-- `return ctx.style(x)` must work. nil when the value is neither.
local function as_lines(value)
  if value == nil then
    return {}
  end
  if
    type(value) == "string" or (type(value) == "table" and type(value[1]) == "table" and type(value[1][1]) == "string")
  then
    value = { value }
  end
  if type(value) ~= "table" then
    return nil
  end
  for _, line in ipairs(value) do
    if not is_line(line) then
      return nil
    end
  end
  return value
end

-- Section callbacks come from other plugins and must not blank the whole panel.
local function try(label, fn, ctx)
  local ok, value = pcall(fn, ctx)
  if not ok then
    maki.log.warn("sidebar: " .. label .. ": " .. tostring(value))
  end
  return ok, value
end

local function lines_of(label, fn, ctx)
  local ok, value = try(label, fn, ctx)
  local lines = ok and as_lines(value)
  if ok and not lines then
    maki.log.warn("sidebar: " .. label .. ": not a line or a list of lines")
  end
  return lines or { styled("error") }
end

-- maki has no window background, so the panel paints its own: every span takes {bg} unless
-- it sets one, a named style keeps its colors through theme_style, and rows are padded to
-- the full width and height.
local function paint(lines, rows, bg)
  local named = {}
  for i = #lines + 1, rows do
    lines[i] = ""
  end
  for i, line in ipairs(lines) do
    local spans, used = {}, 0
    for _, span in ipairs(type(line) == "string" and { { line } } or line) do
      local style = span[2]
      if type(style) == "string" then
        named[style] = named[style] or maki.ui.theme_style(style) or {}
        style = named[style]
      end
      local s = {}
      for k, v in pairs(style or {}) do
        s[k] = v
      end
      s.bg = s.bg or bg
      spans[#spans + 1] = { span[1], s }
      used = used + maki.ui.display_width(span[1])
    end
    if used < opts.width then
      spans[#spans + 1] = { (" "):rep(opts.width - used), { bg = bg } }
    end
    lines[i] = spans
  end
  return lines
end

local function lines_for(rows)
  local s = maki.session.read({ session = sid })
  if not s then
    return { styled("no session") }
  end
  local secs, extra = gather()
  -- git runs only for an active FILES: not listed in `sections`, or replaced by a layer, means no git.
  -- shortcut: git runs only when status/cost/context move, so edits made outside
  -- maki stay hidden until the next change; poll it if that matters.
  local key = ("%s|%s|%s|%s"):format(s.status or "", s.cost or 0, s.context_size or 0, s.cwd or "")
  if key ~= git_key and table.find(secs, FILES) then
    git_key, git_files, git_stat = key, refresh_git(s.cwd)
  end
  local slug = provider_of(s)
  if slug and table.find(secs, LIMITS) then
    refresh_limits(slug)
  end
  local ctx = {
    session = s,
    width = CONTENT,
    rows = rows,
    style = styled,
    text = maki.ui.truncate_text,
    tokens = tokens,
    header = header,
    bar = bar,
    status_style = status_style,
  }
  local lines = {}
  for _, sec in ipairs(secs) do
    local contribs = extra[sec.id] or {}
    local hide = not sec.draw and #contribs == 0
    if not hide and sec.hidden then
      local ok, value = try(sec.id, sec.hidden, ctx)
      hide = ok and value
    end
    if not hide then
      if #lines > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = ""
      end
      if sec.title then
        local ok, badges = true, nil
        if sec.badges then
          ok, badges = try(sec.id, sec.badges, ctx)
          ok = ok and (badges == nil or is_line(badges))
        end
        lines[#lines + 1] = header(sec.title, ok and badges or nil)
        lines[#lines + 1] = ""
      end
      ctx.rows = rows - #lines
      local body = {}
      if sec.draw then
        body = lines_of(sec.id, sec.draw, ctx)
      end
      for _, contrib in ipairs(contribs) do
        ctx.rows = rows - #lines - #body
        for _, line in ipairs(lines_of(sec.id .. "/" .. contrib.id, contrib.draw, ctx)) do
          body[#body + 1] = line
        end
      end
      for _, line in ipairs(body) do
        lines[#lines + 1] = line
      end
    end
  end
  while #lines > rows do -- headers alone can outgrow a tiny split
    table.remove(lines)
  end
  local out = {}
  for i, line in ipairs(lines) do
    if type(line) == "string" then
      out[i] = line == "" and " " or PAD .. line -- a blank row still needs a cell, or the split shrinks
    else
      local spans = { { PAD } }
      for _, span in ipairs(line) do
        spans[#spans + 1] = span
      end
      out[i] = spans
    end
  end
  local bg = panel_bg()
  return bg and paint(out, rows, bg) or out
end

local function open(cur, shown)
  if win then
    win:close()
  end
  win, buf, sid, git_key, git_files, git_stat = nil, nil, cur, nil, nil, nil
  if not cur then
    return true
  end
  local ok, err = pcall(function()
    buf = maki.ui.buf({ scratch = true })
    win = maki.ui.open_win(buf, {
      split = opts.side,
      width = opts.width,
      border = "none",
      focus = false,
      visible = shown,
      session = cur,
    })
  end)
  if not ok then
    maki.log.info("sidebar unavailable: " .. tostring(err))
    win, buf = nil, nil
    return false
  end
  return true
end

-- Draw the focused session; opens a new split when the session changed. A hidden panel
-- skips the lines, git included, until it shows again. `asked` is /sidebar turning it on:
-- the lower hide threshold applies, so it shows anywhere it would stay.
local off = false

local function draw(asked)
  local cur = maki.session.current()
  local size = maki.ui.terminal_size()
  local want = not off and visible(size.cols, asked or (win ~= nil and win:is_visible()))
  if not win or not win:is_open() or cur ~= sid then
    if not open(cur, want) then
      return false -- no UI here, nothing to draw
    end
  end
  if not buf then
    return true -- open() leaves it nil when no session is focused
  end
  if want then
    buf:set_lines(lines_for(size.rows - 1)) -- maki's status bar takes the bottom row
  end
  if want ~= win:is_visible() then
    if want then
      win:show()
    else
      win:hide()
    end
  end
  return true
end

-- Event callbacks must not raise, so this only logs.
local function render(asked)
  local ok, alive = pcall(draw, asked)
  if ok then
    return alive
  end
  maki.log.warn("sidebar: " .. tostring(alive))
  return true
end

-- Only metadata-carrying events are subscribed. TurnStart, ToolDone, TurnComplete and
-- CompactionDone hold conversation content, which the host strips from a plugin without
-- `session_read` and warns about once per event, so they are not listed here.
--
-- TurnEnd has the round's usage and cost. ToolStart follows the response that billed
-- it, so a long turn updates as it goes. SessionStatusChanged covers /compact, which
-- fires no TurnEnd, and its new context size lands before the session goes idle.
-- SessionFocusChanged must rebind the session-owned window, SessionCwdChanged changes
-- the tree git is read from, ModelChanged changes the context window and the LIMITS
-- provider, and SidebarRefresh lets another plugin repaint.
-- TurnError and AutoCompacting feed the USAGE rows and badge.
maki.api.create_autocmd({
  "TurnEnd",
  "TurnError",
  "AutoCompacting",
  "ToolStart",
  "SessionStatusChanged",
  "SessionFocusChanged",
  "SessionCwdChanged",
  "ModelChanged",
  "SidebarRefresh",
}, {
  callback = function(ev)
    local data = ev.data or {}
    local id = data.session_id
    if id then
      if ev.event == "TurnEnd" or ev.event == "TurnError" then
        -- copied: the host shares `data` across callbacks
        last_turn[id] = { reason = data.reason, cost = data.cost, list_cost = data.list_cost, message = data.message }
      end
      -- the compaction runs inside the turn: the next tool, turn end or status change follows it
      if ev.event == "AutoCompacting" then
        compacting[id] = true
      elseif ev.event ~= "SessionFocusChanged" and ev.event ~= "SessionCwdChanged" and ev.event ~= "ModelChanged" then
        compacting[id] = nil
      end
    end
    render()
  end,
})

maki.api.register_command({
  name = "/sidebar",
  description = "Show or hide the sidebar",
  handler = function()
    off = win ~= nil and win:is_visible() -- flips what is on screen, even when the width hid it
    render(true)
    if not off and win and not win:is_visible() then
      maki.ui.flash(("sidebar: shows at %d terminal columns"):format(opts.width + opts.min_chat))
    end
  end,
})

-- First draw outside a callback: buf creation throws at a plugin's top level. Without a
-- UI there is nothing to resize, so the poll only runs once a draw worked.
maki.async.spawn(function()
  if not render() then
    maki.log.info("sidebar: no UI attached, not drawing")
    return
  end
  local last = maki.ui.terminal_size()
  while true do
    maki.async.sleep(RESIZE_POLL_MS)
    local size = maki.ui.terminal_size()
    if size.cols ~= last.cols or size.rows ~= last.rows then
      last = size
      render()
    end
  end
end)
