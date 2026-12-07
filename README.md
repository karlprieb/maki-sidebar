# maki-sidebar

A maki plugin that docks a session panel beside the chat, on the right by default. It shows:

- `USAGE`: a context bar, input, output and cache tokens, and cost.
- `FILES`: the files `git status` reports as changed, with the added and removed line counts.

A section with nothing to show is hidden. The panel hides when the chat would get fewer than `min_chat` columns, and shows again once the chat can get 8 more. With the defaults that is below 124 and at 132 terminal columns. The `/sidebar` command hides or shows the panel by hand.

The panel redraws when a turn ends and when a tool starts, so a long turn updates between model rounds. It also redraws when the session status changes, after `/compact`, on a tab switch, and after `/cd`. The plugin listens only to events that carry no conversation content, so it needs no permission to read the session. maki has no resize event, so the plugin checks the terminal size once a second and redraws only when it changed. A hidden panel does no work, git included, until it shows again.

## Install

Requires maki 0.7.4 or newer. In `init.lua`:

```lua
maki.pack.add({
  { src = "https://github.com/karlprieb/maki-sidebar", version = "main" },
})
```

The plugin requests one permission, `run`, to run `git status` and `git diff` for `FILES`. Without it, `FILES` shows `git off`.

## Configuration

Options go under `plugins["maki-sidebar"]` in `maki.setup`. The key is the package name, so it changes if you give `maki.pack.add` a different `name`:

```lua
maki.setup({
  plugins = {
    ["maki-sidebar"] = {
      width = 40,
      sections = "files,usage",
    },
  },
})
```

| Option | Default | Description |
| --- | --- | --- |
| `width` | `36` | Panel width in columns. At least 10. The show and hide points move with it. |
| `side` | `"right"` | Where the panel docks: `"right"` or `"left"`. Any other value fails the plugin load. |
| `min_chat` | `88` | Columns the chat keeps. The panel hides when the chat would get fewer. At least 20. |
| `sections` | `""` | Comma-separated section ids in draw order. Sections not listed are hidden, and unknown ids are skipped. Empty draws every section in the order it was added. |

A project `.maki/init.lua` can set its own values, since project settings override global ones.

## Command

`/sidebar` hides the panel when it is on screen and shows it when it is not. A panel you hide stays hidden, through resizes and tab switches, until you run `/sidebar` again. A panel the width hid shows as soon as the chat keeps `min_chat` columns, without the 8 extra the automatic show needs. When the terminal is narrower than that, maki flashes the width it needs.

## Adding sections

Other plugins, and your `init.lua`, add sections by layering the `sidebar.sections` slot. The layer calls `prev(list)` first, appends to the list, and returns it. Layering is free: it needs no permission.

```lua
maki.api.set_slot("sidebar.sections", function(prev, list)
  list = prev(list)
  list[#list + 1] = {
    id = "session",
    title = "SESSION",
    badges = function(ctx)
      return { { maki.fs.basename(ctx.session.cwd or "?"), { fg = "comment" } } }
    end,
    draw = function(ctx)
      return ctx.style(("%s · %s"):format(ctx.session.mode or "?", ctx.session.status or "?"))
    end,
  }
  return list
end)
```

An entry has these fields:

| Field | Description |
| --- | --- |
| `id` | Required. An entry with an id already in the list replaces that section in place. |
| `title` | Header text. Without it, the section has no header and draws its body only. |
| `draw(ctx)` | Returns a list of lines, or one line. A line is a string or a list of `{ text, style }` spans. |
| `badges(ctx)` | Returns spans drawn on the header after the title. |
| `hidden(ctx)` | Returns `true` to skip the section for this redraw. |
| `into` | The id of another section. The entry then adds its `draw` lines to the end of that section instead of making its own. An entry whose section is missing is dropped. |

A section without `draw` is a shared block: it shows only when an `into` entry adds lines to it.

`ctx` holds:

- `session`: the `maki.session.read()` table of the session the panel shows.
- `width`: the content width in columns. `rows`: the rows left below the header.
- The helpers the built-in sections use:

| Helper | Returns |
| --- | --- |
| `style(text, style?)` | One line, cut to the width, in `status_dim` or the style you name. |
| `text(text, width)` | `{ head, tail }`: `head` is the part of `text` that fits in `width` columns. This is `maki.ui.truncate_text`. |
| `tokens(n)` | A short count: `950`, `182k`, `1.2M`. `nil` counts as 0. |
| `header(label, badges?)` | A header line like the built-in ones: the label, the badge spans, and a rule to the width. |
| `bar(used, total, width)` | A line holding a bar `width` columns wide, filled to `used / total`. |
| `status_style(letter)` | The style for a git status letter such as `M`, `A`, `D`, `R` or `??`. |

The panel does not cut the lines a section returns. Build them with `ctx.style`, or cut long text with `ctx.text`, so a line fits in `ctx.width`.

A style is a theme `[ui]` name such as `"accent"` or `"tool_success"`, or a table such as `{ fg = "comment", bold = true }`. A `draw` that raises or returns something that is not a line draws one `error` row, and the rest of the panel still renders. Badges that raise or are not a line are dropped.

The panel redraws on its own events only. Fire `SidebarRefresh` when the data behind your section changes.

### The shared TOOLS block

By convention, a plugin that shows a short status line puts it in one shared block with the id `tools`, instead of making a section of its own. Each such plugin declares the block and adds its line with `into = "tools"`. An entry with an id already in the list replaces the earlier one in place, so the block shows once however many plugins declare it. Users can place it with `sections` like any other section.

The example declares the block, adds a line to it, and repaints when the line changes:

```lua
maki.api.set_slot("sidebar.sections", function(prev, list)
  list = prev(list)
  list[#list + 1] = { id = "tools", title = "TOOLS" }
  list[#list + 1] = {
    id = "ponytail",
    into = "tools",
    draw = function()
      return { { { "Ponytail: ", "status_dim" }, { require("plugins.ponytail").mode(), "accent" } } }
    end,
  }
  return list
end)

maki.api.create_autocmd("PonytailModeChanged", {
  callback = function()
    maki.api.exec_autocmds("SidebarRefresh")
  end,
})
```

## Troubleshooting

- The panel does not show. The terminal needs `width + min_chat + 8` columns for the panel to show on its own, 132 with the defaults. Lower `width` or `min_chat`, or run `/sidebar`, which shows it from `width + min_chat` columns. If you hid it with `/sidebar`, run `/sidebar` again.
- `FILES` shows `git off`. The plugin was not granted the `run` permission.
- `FILES` does not show. The tree is clean, or the session directory is not in a git repository.
- `FILES` misses an edit made outside maki. Git runs again when the session status, cost, context size or directory changes, so the edit shows after the next turn.
- A section shows `error`. Its `draw` raised or returned something that is not a line. The maki log holds a `sidebar: <id>: ...` warning with the cause.

## Development

```
just check
just lint
just test
just fmt
just fmt-lua
```

`tests/plugin.rs` loads the plugin in the real maki host with only the permissions `plugin.toml` grants, and checks the first draw and that the slot is free to layer. `tests/logic.rs` drives the panel against a fake `maki` global in `tests/mock.lua`, because the host in a test has no terminal and draws at 80 columns.
