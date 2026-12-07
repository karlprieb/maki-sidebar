<h1 align="center">
  <img src="assets/banner.gif" alt="maki-sidebar" width="600">
</h1>

A maki plugin that docks a session panel beside the chat, on the right by default. It shows:

- `USAGE`: a context bar, input, output and cache tokens, and cost. The bar turns yellow at 70% of the context window and red at 90%. Below the cost come the cost of the last turn, with its list price when that differs, and why the turn stopped when it did not finish. A failed turn shows its error instead. The header shows how many prompts are queued, and `compacting` while maki compacts the context on its own.
- `LIMITS`: the provider's usage limits, the data behind `/usage`: a bar for each limit with the time until it resets, and the plan in the header. A provider with no usage endpoint, as with a plain API key, shows no `LIMITS`.
- `FILES`: the files `git status` reports as changed, with the added and removed line counts, and how many commits the branch is ahead (`↑`) and behind (`↓`) its upstream. A clean tree that is ahead or behind still shows `FILES`, with a `clean` row.

A section with nothing to show is hidden. The panel hides when the chat would get fewer than `min_chat` columns, and shows again once the chat can get 8 more. With the defaults that is below 124 and at 132 terminal columns. The `/sidebar` command hides or shows the panel by hand.

The panel redraws when a turn ends or fails and when a tool starts, so a long turn updates between model rounds. It also redraws when the session status changes, when an automatic compaction starts, after `/compact`, on a tab switch, and after `/cd`. The plugin listens only to events that carry no conversation content, so it needs no permission to read the session. maki has no resize event, so the plugin checks the terminal size once a second and redraws only when it changed. A hidden panel does no work, git included, until it shows again.

![maki-sidebar docked beside the chat](assets/screen.webp)

## Install

Requires maki 0.7.4 or newer. In `init.lua`:

```lua
maki.pack.add({
  { src = "https://github.com/karlprieb/maki-sidebar", version = "main" },
})
```

The plugin requests one permission, `run`, to run `git status`, `git diff` and `git rev-list` for `FILES`. Without it, `FILES` shows `git off`. `LIMITS` needs no permission. It asks the provider of the session's model for its usage, the same request `/usage` makes, at most once every 5 minutes and only when the panel redraws.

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
| `background` | `""` | The panel background. maki draws its status bar across the whole bottom row, under the panel, so a panel with a background stops one row short of the bottom. `"auto"` moves the theme background 6% toward the theme foreground: a little darker on a light theme, a little lighter on a dark one. A theme color name such as `"current_line"` is looked up on each redraw, and an unknown name draws no background and logs a warning. `"#rrggbb"` is used as is, and a malformed value fails the plugin load. `""` draws no background. Themes that follow the terminal colors, such as `system`, get no `"auto"` background. |
| `sections` | `""` | Comma-separated section ids in draw order. Sections not listed are hidden, and unknown ids are skipped. Empty draws every section in the order it was added. |

A project `.maki/init.lua` can set its own values, since project settings override global ones.

## Command

`/sidebar` hides the panel when it is on screen and shows it when it is not. A panel you hide stays hidden, through resizes and tab switches, until you run `/sidebar` again. A panel the width hid shows as soon as the chat keeps `min_chat` columns, without the 8 extra the automatic show needs. When the terminal is narrower than that, maki flashes the width it needs.

## Adding sections

Other plugins, and your `init.lua`, add sections by layering the `sidebar.sections` slot. Layering needs no permission. [docs/sections.md](docs/sections.md) shows a first section and covers the entry fields, `ctx` and its helpers, packaging a section as its own plugin, and the shared `TOOLS` block.

## Troubleshooting

- The panel does not show. The terminal needs `width + min_chat + 8` columns for the panel to show on its own, 132 with the defaults. Lower `width` or `min_chat`, or run `/sidebar`, which shows it from `width + min_chat` columns. If you hid it with `/sidebar`, run `/sidebar` again.
- `FILES` shows `git off`. The plugin was not granted the `run` permission.
- `FILES` does not show. The tree is clean and in step with its upstream, or the session directory is not in a git repository.
- `FILES` shows no `↑` or `↓`. The branch has no upstream, or is in step with it. The counts compare against the last fetch, so run `git fetch` to see new upstream commits.
- `LIMITS` does not show. The session's provider reports no usage, or the first answer has not arrived yet.
- `LIMITS` lags behind `/usage`. The plugin asks again at most every 5 minutes, and the reset times move only when the panel redraws.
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
