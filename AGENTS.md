maki-sidebar is a maki Lua plugin, loaded through the maki pack system. It docks a session panel (usage and changed files) beside the chat, on the right unless `side` says left. Other plugins add sections through the `sidebar.sections` slot. The README is the canonical home for install, usage and options, and [docs/sections.md](docs/sections.md) for the section API.

## Code guidelines

- All plugin code lives in `plugin/maki_sidebar.lua`. No trivial comments, minimal bloat, no unnecessary state.
- Keep the tuning constants (`MAIN_MIN`, `SHOW_GAP`, `RESIZE_POLL_MS`, `MAX_*`) at the top of the file.
- User options are declared once, at the top level, with `maki.api.register_options`. A new option needs a `desc` and a README table row.
- Sections come from the slot on every render. There is no registry, so do not cache the gathered list.
- Every callback a section hands over (`draw`, `hidden`, `badges`) runs through `try`. A broken section from another plugin must cost one `error` row, never the panel.
- The slot is declared with `capability = {}`. Layers only hand over tables, and `draw` gets metadata `maki.session.read` gives any plugin. If `ctx` ever carries guarded data, price the slot and update `docs/sections.md`.
- A section that is not picked, or not visible, does no work. Git runs only while the built-in `FILES` is among the picked sections, and `maki.provider.usage` only while `LIMITS` is, at most every `LIMITS_REFRESH_S`, in its own task.
- maki's status bar already shows the mode, model, thinking level, fast flag, cwd and git branch, so there is no SESSION or branch section.
- Job output that arrives before `jobwait` keeps only a 20-line tail. Use git output that fits on one line (`status -z`, `diff --shortstat`) or pass `tail`.
- maki 0.7.4 exposes no MCP status to plugins, so there is no MCP section. Reading `maki.log` for handshakes was tried and dropped: it is slow on a large log and cannot tell a live server from a dead one. Add the section back once maki has an API for it.
- The panel redraws from autocmds and `/sidebar`, plus the resize poll, which redraws only when the terminal size changed. A hidden panel builds no lines. Do not add more timer or per-tool work without a measured need.

## Permissions and versions

- `plugin.toml` grants exactly what the code calls: `run` (`maki.fn.jobstart`). Check the `#[lua_fn(guard = ...)]` calls in maki-lua before you call a new API, and update the grant and the README together.
- `min_maki_version` is the release the tests run against, `0.7.4`. Raise it when the code starts to use a newer API.

## Testing

```
just check
just lint
just test
just fmt
just fmt-lua
```

Cheapest first. CI runs the same checks inside `nix develop` with `--locked` in `.github/workflows/plugin.yml`, plus `cargo fmt --check` and `stylua --check plugin/ tests/` (stylua v2.6.0 or newer, which reads `syntax = "Luau"` from `stylua.toml`).

The tests use two layers:

- `tests/plugin.rs` loads the package in the real `maki-lua` host with `PluginHost::load_package`, passing the repo root (passing `plugin/` fails with `PackageEmpty`). It grants only what `plugin.toml` requests. It acts as the UI for the first draw and loads `tests/fixtures/layer`, a package with no permissions, to prove a foreign layer runs. The host has no terminal in a test and draws at 80 columns, where the panel text is cut to nothing, so the panel content is covered by the second layer.
- `tests/logic.rs` runs the plugin source in a plain Luau state against the fake `maki` global in `tests/mock.lua`. It covers rendering, git parsing and caching, width and visibility, the options, `/sidebar`, and the slot. When the plugin starts to call a new maki API, add it to the mock in the same shape the host returns: the mock is the only `maki` in the repo, so `lua-language-server` types the plugin from it, and a stub with fewer parameters than the real API reports `redundant-parameter` on every real call.

Assert Lua-visible effects (the rows set on the buffer, the window options), not internals. A test should fail when the behavior it names breaks. Mutate the plugin briefly to confirm a new test can fail.

## Dependencies

- CI takes every tool (`rustc`, `cargo-nextest`, `stylua`) from the nix dev shell, so `flake.lock` pins the versions CI uses. `rust-toolchain.toml` pins the same Rust release for rustup users, so keep the two in step. Check `stylua --version` stays v2.6.0 or newer after `nix flake update`.
- CI pins third-party actions to commit SHAs with the version in a comment. Update the SHA and the comment together.

- The maki dev-dependencies in `Cargo.toml` pin one maki revision, the release the plugin targets (now `v0.7.4`). Keep every maki crate on the same rev.
- `Cargo.lock` pins the transitive registry crates too. A bare rev pin lets a newer transitive crate drift in and break the host build (`monty` did exactly that). To move the pin, set the new rev, copy that maki revision's own `Cargo.lock` over ours (`git show <rev>:Cargo.lock`), then run `just check` so cargo adds only this crate's own entries.

## Layout

- `plugin/` holds the plugin entry file.
- `plugin.toml` holds `min_maki_version` and the `[permissions]` request.
- `tests/` holds the host tests, the logic tests, the Lua mock and the layer fixture.
- `justfile` has the check, lint, test and fmt-lua recipes.
- `README.md` documents install, permissions, options and troubleshooting.
- `docs/sections.md` documents the section API for plugin authors. A change to the entry fields, `ctx`, the redraw events or the slot updates it.

## Docs

Follow the maki docs voice: plain words, no em-dashes, no contractions, state facts once.
