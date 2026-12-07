# TODO

Every item waits on maki. Checked against maki 0.7.4.

## MCP section

Bring back an `MCP` section that lists the configured servers and their status (Connecting, Running, Disabled, Failed, NeedsAuth, as `/mcp` shows them).

Blocked on a maki Lua API that exposes MCP server status, such as `maki.mcp.status()`, plus an event when a status changes so the panel can redraw. Today `maki.api.get_tools()` never lists MCP tools, and `maki.agent.callable_tools(ctx)` needs a tool context and keeps a server's tools after it disconnects. Reading `maki.log` for handshakes was tried and dropped: it is slow on a large log and cannot tell a live server from a dead one.

When the API lands: add the section, grant the permission it needs in `plugin.toml`, add the status event to the redraw events, and document both in the README.

## Background down to the bottom row

Make `"auto"` the default `background`.

Blocked on a maki split option that reaches over the status bar row. Today maki takes the bottom row of the terminal for the status bar, across the full width, before it lays out splits (`maki-ui/src/app/view.rs`). A panel with a background therefore stops one row short of the bottom, and the status bar runs under it in the chat color. A float could reach that row, but it would cover the context and cost the status bar shows, and it would not reserve columns.

When the option lands: set it in `open_win`, change the `background` default to `"auto"`, raise `min_maki_version`, and update the README row.

## Terminal resize event

Replace the resize poll (`RESIZE_POLL_MS`) with an event.

Blocked on a maki autocmd that fires when the terminal is resized, such as `"TerminalResized"` with `data.cols` and `data.rows`. Today a window only gets `{ type = "resize" }` from `win:recv()` when its own drawn area changes. The panel has a fixed width and draws nothing while hidden, so it never sees the terminal get wider.

When the event lands: add it to the redraw events, delete the poll loop and `RESIZE_POLL_MS`, raise `min_maki_version`, and update the README paragraph on resizing.
