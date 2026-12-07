# Writing sidebar sections

The panel draws whatever sections the `sidebar.sections` slot hands it on each redraw. A plugin, or your `init.lua`, adds a section by layering that slot: the layer calls `prev(list)` first, appends its entries to the list, and returns it. Layering needs no permission.

## A first section

This section counts the turns since maki started. It keeps its count in a variable, updates it from its own autocmd, and asks the panel to repaint:

```lua
local turns = 0

maki.api.create_autocmd("TurnEnd", {
  callback = function()
    turns = turns + 1
    maki.api.exec_autocmds("SidebarRefresh")
  end,
})

maki.api.set_slot("sidebar.sections", function(prev, list)
  list = prev(list)
  list[#list + 1] = {
    id = "turns",
    title = "TURNS",
    hidden = function()
      return turns == 0
    end,
    draw = function(ctx)
      return ctx.style(("%d turns this run"):format(turns))
    end,
  }
  return list
end)
```

## Packaging

A section can live in your `init.lua`, or in a plugin of its own that other people install with `maki.pack.add`. Such a plugin needs two files:

```
plugin.toml
plugin/my_section.lua
```

```toml
min_maki_version = "0.7.4"

[permissions]
```

The `[permissions]` table stays empty unless your own code calls a guarded API. Load order does not matter: maki keeps a layer set before maki-sidebar declares the slot. When maki-sidebar is not installed, the layer never runs and raises no error.

## Entries

| Field | Description |
| --- | --- |
| `id` | Required string. An entry with an id already in the list replaces that section in place. |
| `title` | Header text. Without it, the section has no header and draws its body only. |
| `draw(ctx)` | Returns a list of lines, or one line. |
| `badges(ctx)` | Returns a line, a list of spans, drawn on the header after the title. Spans that do not fit are cut. |
| `hidden(ctx)` | Returns `true` to skip the section, its header and its `into` lines for this redraw. |
| `into` | The id of another section. The entry adds its `draw` lines to the end of that section instead of making its own. An entry whose section is missing is dropped. |

An entry whose `id` or `title` is not a string, or whose `draw` is not a function, is skipped. A section without `draw` is a shared block: it shows only when an `into` entry adds lines to it.

## Lines and styles

A line is a string, or a list of `{ text, style }` spans. A style is a theme `[ui]` name such as `"accent"` or `"tool_success"`, or a table such as `{ fg = "#6c7086", bold = true }`. Without a style, a span uses the default text color.

The `fg` and `bg` of a table take `"#rrggbb"`, an ANSI name such as `"red"`, or `"default"`. They do not take theme color names: `{ fg = "comment" }` draws in the default color. Look the color up with `maki.ui.theme_color("comment")` inside `draw`, so it follows a theme switch.

When the panel has a background, every span without its own `bg` takes it. A span that sets `bg` keeps its color.

The panel does not cut the lines a section returns. Build them with `ctx.style`, or cut long text with `ctx.text`, so a line fits in `ctx.width`.

## ctx

| Field | Description |
| --- | --- |
| `session` | The `maki.session.read()` table of the session the panel shows: `id`, `cwd`, `model`, `mode`, `status`, `usage`, `context_size`, `context_window`, `cost`, `title`, and more. `cost` and `context_window` are nil for a stored session. |
| `width` | The content width in columns: the panel width minus the margin. |
| `rows` | The rows left below the header. For an `into` entry, the rows left below the lines before it. It can be 0 or negative when the sections above filled the panel. |
| `style(text, style?)` | One line, cut to the width, in `status_dim` or the style you name. |
| `text(text, width)` | `{ head, tail }`: `head` is the part of `text` that fits in `width` columns. This is `maki.ui.truncate_text`. |
| `tokens(n)` | A short count: `950`, `182k`, `1.2M`. `nil` counts as 0. |
| `header(label, badges?)` | A header line like the built-in ones: the label, the badge spans, and a rule to the width. |
| `bar(used, total, width)` | A line holding a bar `width` columns wide, filled to `used / total`. |
| `status_style(letter)` | The style for a git status letter such as `M`, `A`, `D`, `R` or `??`. |

A long list should stop at `ctx.rows` and keep one row for a marker such as `… 4 more`, the way `FILES` does. Lines past the bottom of the panel are dropped.

## Order and visibility

Sections draw in the order the layers append them, after the built-in `USAGE`, `LIMITS` and `FILES`. To put a section first, insert it at the front: `table.insert(list, 1, entry)`. `into` lines follow the section's own lines, in the same order.

A user who sets the `sections` option sees only the ids it lists, in that order. Tell your users the id of your section, so they can add it.

A `draw` that returns `{}` still shows the header. Return `true` from `hidden` to drop the section.

## Keep callbacks cheap

`draw`, `hidden` and `badges` run on every redraw: when a turn ends or fails, when a tool starts, when the session status changes, when an automatic compaction starts, on a tab switch, after `/cd`, on a resize, and on every `SidebarRefresh`. They run only while the panel shows and the section is picked. A slow callback stalls the whole panel, so do not start jobs, wait on them or read files inside one. Fetch data from your own autocmds or commands, keep the result, and fire `SidebarRefresh` when it changes, as the first example does.

## The shared TOOLS block

By convention, a plugin that shows a short status line puts it in one shared block with the id `tools`, instead of making a section of its own. Each such plugin declares the block and adds its line with `into = "tools"`. An entry with an id already in the list replaces the earlier one in place, so the block shows once however many plugins declare it.

```lua
local focus = "off"

maki.api.set_slot("sidebar.sections", function(prev, list)
  list = prev(list)
  list[#list + 1] = { id = "tools", title = "TOOLS" }
  list[#list + 1] = {
    id = "focus",
    into = "tools",
    draw = function()
      return { { { "Focus: ", "status_dim" }, { focus, "accent" } } }
    end,
  }
  return list
end)

maki.api.register_command({
  name = "/focus",
  description = "Toggle focus mode",
  handler = function()
    focus = focus == "off" and "on" or "off"
    maki.api.exec_autocmds("SidebarRefresh")
  end,
})
```

## Errors

A `draw` that raises, or returns something that is not a line, draws one `error` row, and the rest of the panel still renders. A `hidden` that raises leaves the section shown. Badges that raise or are not a line are dropped. Each failure logs a `sidebar: <id>: ...` warning to the maki log.
