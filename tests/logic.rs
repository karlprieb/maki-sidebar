//! Drives the plugin's rendering against a fake `maki` global (tests/mock.lua).
//! The real host has no terminal in a test, so it draws at 80 columns, too narrow to
//! show anything. tests/plugin.rs covers the host wiring and this file the panel.

use mlua::Lua;

const MOCK: &str = include_str!("mock.lua");
const PLUGIN: &str = include_str!("../plugin/maki_sidebar.lua");

fn run(case: &str) {
    let lua = Lua::new();
    let load = lua
        .create_function(|lua, ()| lua.load(PLUGIN).set_name("maki_sidebar.lua").exec())
        .unwrap();
    lua.globals().set("load_plugin", load).unwrap();
    lua.load(MOCK).set_name("mock.lua").exec().unwrap();
    if let Err(e) = lua.load(case).set_name("case").exec() {
        panic!("{e}");
    }
}

const DIRTY: &str = r##"
    git_status = " M flake.lock\0 M home/karl/bee.nix\0A  home/karl/optional/rex.nix\0 M hosts/common/karl.nix\0 D result\0R  new.nix\0old.nix\0"
    git_shortstat = " 6 files changed, 102 insertions(+), 165 deletions(-)\n"
"##;

fn run_dirty(case: &str) {
    run(&format!("{DIRTY}\n{case}"));
}

#[test]
fn usage_header_bar_and_counters() {
    run(r##"
        load_plugin()
        local lines = shown
        local head = text(lines[1])
        assert(head:find("^ ▌ USAGE"), head)
        assert(utf8.len(head) == 36, "margin + content fills the split: " .. utf8.len(head))
        assert(head:find("─$"))
        assert(lines[2] == " ", "blank row after the title keeps its margin")

        local bar = lines[3]
        assert(text(bar):find("18%", 1, true), text(bar))
        -- spans[1] is the margin, so the bar starts at [2]; 35 columns minus "  18%"
        local filled = select(2, bar[2][1]:gsub("█", ""))
        assert(filled == math.floor(0.182 * 30), "bar filled: " .. filled)
        assert(select(2, bar[3][1]:gsub("█", "")) > 0, "bar has empty cells")
        assert(type(bar[3][2]) == "table" and bar[3][2].bg == "#1b1f29", "track paints a background")

        assert(text(lines[4]):find("182k / 1.0M tokens", 1, true), text(lines[4]))
        assert(any(lines, "in 620k  out 88k"))
        assert(any(lines, "cache 18.1M"))
        assert(any(lines, "cost $5.95"))
    "##);
}

#[test]
fn usage_hides_before_the_first_turn_and_survives_a_zero_window() {
    run(r##"
        session = { id = "s1", cwd = "/repo", status = "idle", context_size = 0, context_window = 0 }
        load_plugin()
        assert(not any(shown, "USAGE"), "no usage section before the first turn")
        assert(not any(shown, "context unknown"))

        session.usage = { input_tokens = 5, output_tokens = 999600 }
        refresh()
        assert(any(shown, "USAGE") and any(shown, "context unknown"), dump(shown))
        assert(any(shown, "out 1.0M"), "no 1000k: " .. dump(shown))
        assert(not any(shown, "cost"), "no cost row without a bill")
    "##);
}

#[test]
fn files_list_status_letters_and_diff_badges() {
    run_dirty(
        r##"
        load_plugin()
        local lines = shown
        local files = text(row(lines, "FILES"))
        assert(files:find("+102", 1, true) and files:find("-165", 1, true), files)
        assert(style_of(lines, "+102") == "tool_success" and style_of(lines, " -165") == "tool_error")
        assert(style_of(lines, "M") == "todo_in_progress")
        assert(style_of(lines, "A") == "tool_success")
        assert(style_of(lines, "D") == "tool_error")
        assert(diff_env and diff_env.LC_ALL == "C", "git diff runs untranslated")

        local first = row(lines, "flake.lock")
        assert(first[2][1] == "M" and first[3][1] == "  flake.lock", text(first))
        assert(row(lines, "rex.nix")[2][1] == "A")
        assert(row(lines, "result")[2][1] == "D")
        -- a rename shows the new path, and its source is not listed as a file
        assert(row(lines, "new.nix")[2][1] == "R")
        assert(not any(lines, "old.nix"))
        -- span styles must be [ui] names: syntax-only ones resolve to nothing
        for _, line in ipairs(lines) do
          for _, span in ipairs(type(line) == "table" and line or {}) do
            assert(type(span[2]) ~= "string" or not span[2]:find("^diff%."), span[2])
          end
        end
    "##,
    );
}

#[test]
fn long_file_list_is_cut_to_the_rows_left() {
    run(r##"
        rows = 20
        git_status = ""
        for i = 1, 30 do git_status = git_status .. " M file" .. i .. "\0" end
        load_plugin()
        assert(#shown <= rows - 1, "fits above the status bar: " .. #shown)
        assert(any(shown, "more"), "overflow marker")
    "##);
}

#[test]
fn raw_non_ascii_paths() {
    run(r##"
        git_status = "?? h\xc3\xa9llo world.txt\0"
        load_plugin()
        assert(any(shown, "h\xc3\xa9llo world.txt"), dump(shown))
        assert(style_of(shown, "??") == "status_dim")
    "##);
}

#[test]
fn untracked_rows_fit_the_width() {
    run(r##"
        git_status = "?? " .. string.rep("x", 80) .. "\0"
        load_plugin()
        local line = row(shown, "xxx")
        assert(utf8.len(text(line)) == 36, text(line))
    "##);
}

#[test]
fn failed_or_slow_git_status_hides_files() {
    run(r##"
        status_exit = 128 -- not a git repository
        git_shortstat = " 1 file changed, 1 insertion(+), 1 deletion(-)\n"
        load_plugin()
        assert(not any(shown, "FILES") and any(shown, "USAGE"), dump(shown))
        status_exit = "timeout"
        touch()
        refresh()
        assert(not any(shown, "FILES") and any(shown, "USAGE"), dump(shown))
    "##);
}

#[test]
fn unborn_repo_falls_back_to_the_index() {
    run(r##"
        unborn = true
        git_status = "A  new.txt\0"
        git_shortstat = " 1 file changed, 7 insertions(+), 2 deletions(-)\n"
        load_plugin()
        assert(text(row(shown, "FILES")):find("+7", 1, true), dump(shown))
        assert(diff_calls == 2, "tried HEAD then the index")
    "##);
}

#[test]
fn clean_tree_hides_files_until_something_changes() {
    run(r##"
        load_plugin()
        assert(not any(shown, "FILES") and not any(shown, "clean"), dump(shown))
        assert(any(shown, "USAGE"), "other sections still render")

        git_status, git_shortstat = " M changed.nix\0", " 1 file changed, 3 insertions(+), 1 deletion(-)\n"
        refresh()
        assert(not any(shown, "changed.nix"), "git waits for the cache key to move")
        touch()
        refresh()
        assert(any(shown, "FILES") and any(shown, "changed.nix"), dump(shown))
    "##);
}

#[test]
fn clean_tree_ahead_of_upstream_shows_files_with_push_badges() {
    run(r##"
        git_upstream = "0\t2\n"
        load_plugin()
        assert(style_of(shown, "↑2") == "accent", dump(shown))
        assert(any(shown, "clean"), dump(shown))

        git_upstream = "1\t0\n"
        touch()
        refresh()
        assert(style_of(shown, "↓1") == "accent", dump(shown))

        git_status, git_shortstat, git_upstream = " M a.nix\0", " 1 file changed, 3 insertions(+)\n", "1\t2\n"
        touch()
        refresh()
        assert(text(row(shown, "FILES")):find("+3 ↑2 ↓1", 1, true), dump(shown))

        git_status, git_shortstat, git_upstream = "", "", "0\t0\n"
        touch()
        refresh()
        assert(not any(shown, "FILES"), "in sync and clean hides FILES: " .. dump(shown))
    "##);
}

#[test]
fn context_bar_warns_as_the_window_fills() {
    run(r##"
        load_plugin()
        assert(style_of(shown, "  18%") == "tool_success")
        session.context_size = 750000
        refresh()
        assert(style_of(shown, "  75%") == "todo_in_progress", dump(shown))
        session.context_size = 950000
        refresh()
        local bar = row(shown, "95%")
        assert(bar[2][2] == "tool_error" and style_of(shown, "  95%") == "tool_error")
    "##);
}

#[test]
fn usage_badges_for_queue_and_compaction() {
    run(r##"
        session.queue = { count = 2 }
        load_plugin()
        assert(text(row(shown, "USAGE")):find("2 queued", 1, true), dump(shown))
        fire("AutoCompacting", { context_size = 900000, context_window = 1000000 })
        assert(text(row(shown, "USAGE")):find("2 queued compacting", 1, true), dump(shown))
        fire("SessionFocusChanged")
        assert(any(shown, "compacting"), "a tab switch does not end the compaction")
        fire("ToolStart", { tool = "bash" })
        assert(not any(shown, "compacting"), "work after it means it finished")
    "##);
}

#[test]
fn badges_show_usage_before_the_first_response() {
    run(r##"
        session = { id = "s1", cwd = "/repo", status = "working", queue = { count = 2 } }
        load_plugin()
        assert(any(shown, "2 queued"), dump(shown))
        session.queue.count = 0
        refresh()
        assert(not any(shown, "USAGE"))
        fire("AutoCompacting", { context_size = 0, context_window = 0 })
        assert(any(shown, "compacting"), dump(shown))
    "##);
}

#[test]
fn usage_shows_the_last_turn_and_its_error() {
    run(r##"
        load_plugin()
        assert(not any(shown, "last turn"))
        fire("TurnEnd", { reason = "max_tokens", cost = 0.12, list_cost = 0.4 })
        assert(any(shown, "last turn $0.12  list $0.40"), dump(shown))
        assert(style_of(shown, "stopped: max_tokens") == "todo_in_progress")

        fire("TurnEnd", { reason = "finished", cost = 0.3, list_cost = 0.3 })
        assert(any(shown, "last turn $0.30") and not any(shown, "list $"), dump(shown))
        assert(not any(shown, "stopped"))

        fire("TurnError", { message = "rate limited\nretry later" })
        assert(style_of(shown, "error: rate limited") == "tool_error", dump(shown))
        assert(not any(shown, "last turn"))
        fire("TurnEnd", { reason = "finished", cost = 0.1, session_id = "s2" })
        assert(any(shown, "error: rate limited"), "another session's turn keeps this one")
    "##);
}

#[test]
fn a_first_turn_error_shows_usage() {
    run(r##"
        session = { id = "s1", cwd = "/repo", status = "idle" }
        load_plugin()
        assert(not any(shown, "USAGE"))
        fire("TurnError", { message = "no api key" })
        assert(any(shown, "USAGE") and any(shown, "error: no api key"), dump(shown))
    "##);
}

#[test]
fn git_runs_once_per_cache_key() {
    run(r##"
        load_plugin()
        refresh()
        refresh()
        assert(git_runs == 1, git_runs)
        session.status = "idle"
        refresh()
        assert(git_runs == 2, git_runs)
    "##);
}

#[test]
fn transient_git_failure_retries_and_a_denial_latches() {
    run(r##"
        git_error = "git: temporary failure"
        load_plugin()
        assert(any(shown, "git off"), "says git off, not clean")
        git_error = nil
        touch()
        refresh()
        assert(not any(shown, "git off"), "a transient error is retried on the next key")

        git_error = "permission denied: 'run' not granted for this plugin"
        touch()
        refresh()
        assert(any(shown, "git off"))
        git_error = nil
        touch()
        refresh()
        assert(any(shown, "git off"), "a denial stays latched")
    "##);
}

#[test]
fn panel_width_is_an_option() {
    run(r##"
        load_plugin()
        assert(opened.split == "right" and opened.border == "none" and opened.focus == false)
        assert(opened.session == "s1" and opened.width == 36)
    "##);
    run(r##"
        OPTS = { width = 50 }
        cols = 146
        load_plugin()
        assert(opened.width == 50 and win_visible, "shown once the chat gets 96 columns")
        assert(utf8.len(text(shown[1])) == 50, text(shown[1]))
        cols = 138
        tick()
        assert(win_visible, "stays while the chat keeps 88 columns")
        cols = 137
        tick()
        assert(not win_visible, "the thresholds follow the width")
    "##);
}

#[test]
fn min_chat_moves_the_thresholds() {
    run(r##"
        OPTS = { min_chat = 60 }
        cols = 104
        load_plugin()
        assert(win_visible, "shown once the chat gets 68 columns")
        cols = 96
        tick()
        assert(win_visible, "stays while the chat keeps 60")
        cols = 95
        tick()
        assert(not win_visible)
    "##);
}

#[test]
fn docks_left_with_the_margin_on_the_chat_side() {
    run(r##"
        OPTS = { side = "left" }
        load_plugin()
        assert(opened.split == "left", opened.split)
        local head = text(shown[1])
        assert(head:find("^▌ USAGE") and utf8.len(head) == 35, head)
        assert(shown[2] == " ", "blank rows keep a cell")
    "##);
    run(r##"
        OPTS = { side = "top" }
        local ok, err = pcall(load_plugin)
        assert(not ok and tostring(err):find("side must be", 1, true), tostring(err))
    "##);
}

#[test]
fn sidebar_command_flips_the_panel() {
    run(r##"
        cols = 128 -- inside the hysteresis band: hidden at load
        load_plugin()
        assert(not win_visible)
        commands["/sidebar"]()
        assert(win_visible and any(shown, "USAGE"), "asked for, it shows wherever it would stay")
        tick()
        assert(win_visible)

        commands["/sidebar"]()
        assert(not win_visible)
        local runs = git_runs
        shown = {}
        touch()
        fire("TurnEnd")
        cols = 160
        tick()
        assert(not win_visible and #shown == 0 and git_runs == runs, "off does no work and ignores resizes")

        commands["/sidebar"]()
        assert(win_visible and any(shown, "USAGE"))

        cols = 100
        tick()
        commands["/sidebar"]()
        assert(not win_visible and flashed == "sidebar: shows at 124 terminal columns", tostring(flashed))
    "##);
}

#[test]
fn auto_background_fills_the_panel_and_keeps_span_colors() {
    run(r##"
        palette.background, palette.foreground, palette.comment = "#1e1e2e", "#cdd6f4", "#6c7086"
        OPTS = { background = "auto" }
        load_plugin()
        assert(#shown == rows - 1, "fills the height: " .. #shown)
        for i, line in ipairs(shown) do
          assert(type(line) == "table" and utf8.len(text(line)) == 36, i .. ": " .. text(line))
          for _, span in ipairs(line) do
            assert(type(span[2]) == "table" and span[2].bg, i .. ": unpainted span " .. span[1])
          end
        end
        local pct = style_of(shown, "  18%")
        assert(pct.fg == "fg:tool_success" and pct.bg == "#29293a", "named style keeps its fg over the blend")
        local bar = row(shown, "18%")
        assert(bar[3][2].bg == "#1b1f29", "the track keeps its own background")
        local label = style_of(shown, "USAGE ")
        assert(label.fg == "#6c7086" and label.bold, "header label takes the theme comment color")
    "##);
    run(r##"
        palette.background, palette.foreground = "default", "default" -- system theme
        OPTS = { background = "auto" }
        load_plugin()
        assert(shown[2] == " ", "auto paints nothing without hex theme colors")
    "##);
}

#[test]
fn background_takes_hex_theme_names_or_nothing() {
    run(r##"
        OPTS = { background = "#102030" }
        load_plugin()
        assert(shown[2][1][2].bg == "#102030")
    "##);
    run(r##"
        OPTS = { background = "#12" }
        local ok, err = pcall(load_plugin)
        assert(not ok and tostring(err):find("#rrggbb", 1, true), tostring(err))
    "##);
    run(r##"
        palette.current_line = "#313244"
        OPTS = { background = "selection" }
        load_plugin()
        assert(shown[2][1][2].bg == "#1b1f29", "a theme name resolves")
        assert(row(shown, "18%")[3][2].bg == "#313244", "the track moves off the panel color")
    "##);
    run(r##"
        OPTS = { background = "nope" }
        load_plugin()
        refresh()
        assert(shown[2] == " ", "an unknown name paints nothing")
        local n = 0
        for _, w in ipairs(warnings) do
          if w:find("nope", 1, true) then n = n + 1 end
        end
        assert(n == 1, "warns once: " .. n)
    "##);
    run(r##"
        palette.background, palette.foreground = "#1e1e2e", "#cdd6f4"
        load_plugin()
        assert(shown[2] == " ", "off by default, even when the theme could blend")
    "##);
}

#[test]
fn resize_poll_hides_and_shows_with_hysteresis() {
    run(r##"
        load_plugin()
        assert(win_visible and slept == 1000)
        cols = 124
        tick()
        assert(win_visible, "shown stays down to 124")
        cols = 123
        tick()
        assert(not win_visible, "hidden below 124")
        cols = 131
        tick()
        assert(not win_visible, "hidden stays until 132")
        cols = 132
        tick()
        assert(win_visible, "shown again at 132")
        assert(opens == 1, "the split was kept")
    "##);
}

#[test]
fn hidden_panel_builds_no_lines() {
    run(r##"
        cols = 100
        load_plugin()
        assert(opened.visible == false and not win_visible, "opens hidden, no flicker")
        assert(#shown == 0 and git_runs == 0 and usage_calls == 0, "no lines, git or fetch while hidden")
        fire("TurnEnd")
        assert(#shown == 0 and git_runs == 0)
        cols = 160
        tick()
        assert(win_visible and any(shown, "USAGE") and git_runs == 1, dump(shown))
    "##);
}

#[test]
fn resize_poll_redraws_only_on_a_size_change() {
    run(r##"
        load_plugin()
        shown = {}
        tick()
        assert(#shown == 0, "same size, no redraw")
        rows = 30
        tick()
        assert(#shown > 0, "new height, redraw")
    "##);
}

#[test]
fn reopens_on_focus_change_and_skips_without_a_session() {
    run(r##"
        load_plugin()
        current_session = "s2"
        handlers.SessionFocusChanged({ data = { session_id = "s2" } })
        assert(opens == 2 and opened.session == "s2")
        current_session = nil
        shown = {}
        handlers.SessionFocusChanged({ data = {} })
        assert(opens == 2 and #shown == 0, "no session, no split")
    "##);
}

#[test]
fn refreshes_on_metadata_events_only() {
    run(r##"
        load_plugin()
        for _, e in ipairs({ "TurnEnd", "ToolStart", "SessionStatusChanged", "SessionFocusChanged", "SessionCwdChanged", "ModelChanged", "SidebarRefresh" }) do
          shown = {}
          handlers[e]({ data = { session_id = "s1" } })
          assert(#shown > 0, e .. " redraws")
        end
    "##);
}

#[test]
fn no_listener_needs_session_read() {
    run(r##"
        load_plugin()
        -- TurnStart, ToolDone, TurnComplete and CompactionDone carry conversation
        -- content: listening would strip fields and warn on every turn
        for _, e in ipairs({ "TurnStart", "ToolDone", "TurnComplete", "CompactionDone", "InputChanged" }) do
          assert(handlers[e] == nil, e .. " must not be listened to")
        end
    "##);
}

#[test]
fn layered_sections_render_in_order_and_replace_by_id() {
    run(r##"
        layer({
          id = "branch",
          title = "BRANCH",
          badges = function() return { { "(main)", { fg = "comment" } } } end,
          draw = function(ctx) return { ctx.style("on " .. ctx.width .. " cols") } end,
        })
        load_plugin()
        assert(slot_capability and #slot_capability == 0, "any plugin may layer for free")
        assert(heads(shown) == "USAGE,BRANCH", heads(shown))
        assert(any(shown, "on 35 cols"), "ctx.width is net of the margin")
        assert(any(shown, "(main)"), "badges rendered")
        assert(not any(shown, "TOOLS"), "no built-in TOOLS block")

        layer({
          id = "wide",
          title = "WIDE",
          badges = function() return { { string.rep("x", 60), "accent" } } end,
          draw = function() return {} end,
        })
        refresh()
        local wide = text(row(shown, "WIDE"))
        assert(utf8.len(wide) == 36, "a long badge is cut to the width: " .. wide)

        layer({ id = "usage", title = "TOKENS", draw = function(ctx) return ctx.style("replaced") end })
        refresh()
        assert(heads(shown) == "TOKENS,BRANCH,WIDE", heads(shown))
        assert(any(shown, "replaced"), "a bare line is accepted as lines")
    "##);
}

#[test]
fn titleless_empty_and_broken_sections() {
    run(r##"
        layer({ id = "empty", title = "EMPTY", draw = function() return {} end })
        layer({ id = "bare", draw = function(ctx) return { ctx.style("bare body") } end })
        layer({ id = "boom", title = "BOOM", draw = function() error("kaboom") end })
        layer({ id = "badhide", title = "HIDE", hidden = function() error("x") end, draw = function(ctx) return ctx.style("still here") end })
        layer({ id = "badbadge", title = "BADGE", badges = function() error("x") end, draw = function(ctx) return ctx.style("badge body") end })
        layer({ id = "invalid", draw = "not a function" })
        maki.api.set_slot("sidebar.sections", function() error("broken layer") end)
        load_plugin()
        assert(heads(shown) == "USAGE,EMPTY,BOOM,HIDE,BADGE", heads(shown))
        local _, i = row(shown, "bare body")
        assert(shown[i - 1] == " " and shown[i - 2] == " ", "gap then body, no header")
        assert(not text(shown[i]):find("▌", 1, true))
        assert(any(shown, "error"), "a raising draw shows one error row")
        assert(any(shown, "still here") and any(shown, "badge body"), dump(shown))
    "##);
}

#[test]
fn malformed_lines_cost_one_error_row() {
    run(r##"
        rows = 200
        layer({ id = "plain", title = "PLAIN", draw = function() return { "one", "two" } end })
        layer({ id = "word", title = "WORD", draw = function() return "solo" end })
        layer({ id = "bad", title = "BAD", draw = function() return { { { 1 } } } end })
        layer({ id = "badstyle", title = "STYLE", draw = function() return { { { "x", 5 } } } end })
        layer({ id = "num", title = "NUM", draw = function() return 7 end })
        layer({ id = "badge", title = "BADGE", badges = function() return { 3 } end, draw = function() return "b" end })
        layer({ id = "title", title = 5, draw = function() return "t" end })
        layer({ id = "tools", title = "TOOLS" })
        layer({ id = "c", into = "tools", draw = function() return { 5 } end })
        load_plugin()
        assert(heads(shown) == "USAGE,PLAIN,WORD,BAD,STYLE,NUM,BADGE,TOOLS", heads(shown))
        assert(text(row(shown, "one")) == " one" and text(row(shown, "two")) == " two", "plain strings are lines")
        assert(any(shown, "solo"), "a bare string is one line")
        local errors = 0
        for _, l in ipairs(shown) do
          if text(l) == " error" then
            errors = errors + 1
          end
        end
        assert(errors == 4, "bad, badstyle, num and the contributor: " .. dump(shown))
        assert(text(row(shown, "BADGE")):find("^ ▌ BADGE ─"), "invalid badges are dropped")
    "##);
}

#[test]
fn lines_go_into_shared_sections() {
    run(r##"
        layer({ id = "tools", title = "TOOLS" })
        load_plugin()
        assert(not any(shown, "TOOLS"), "a section with no draw and no lines stays hidden")

        layer({ id = "ponytail", into = "tools", draw = function() return { { { "Ponytail: ", "status_dim" }, { "ultra", "accent" } } } end })
        layer({ id = "recap", into = "tools", draw = function(ctx) return ctx.style("recap 5m") end })
        layer({ id = "multi", into = "tools", draw = function(ctx) return { ctx.style("one"), ctx.style("two") } end })
        layer({ id = "boom", into = "tools", draw = function() error("nope") end })
        layer({ id = "lost", into = "nowhere", draw = function(ctx) return ctx.style("lost line") end })
        refresh()
        assert(heads(shown) == "USAGE,TOOLS", heads(shown))
        local _, pt = row(shown, "Ponytail: ultra")
        local _, recap = row(shown, "recap 5m")
        local _, two = row(shown, "two")
        assert(pt and recap and two and pt < recap and recap < two, "registration order: " .. dump(shown))
        assert(any(shown, "error"), "a raising contributor is contained")
        assert(not any(shown, "lost line"), "a line for a missing section is dropped")
    "##);
}

#[test]
fn limits_show_quota_bars_resets_and_plan() {
    run(r##"
        local now = 1700000000
        os.time = function() return now end
        provider_usage = { plan = "max", limits = {
          { label = "5-hour", percentage = 62, reset_at = (now + 2 * 3600 + 10 * 60) * 1000 },
          { label = "7-day", percentage = 95, reset_at = (now + 3 * 86400 + 4 * 3600) * 1000 },
          { label = "Extra usage", detail = "$2.33 spent" },
        } }
        load_plugin()
        assert(usage_slug == "anthropic", tostring(usage_slug))
        assert(heads(shown) == "USAGE,LIMITS", dump(shown))
        assert(style_of(shown, "max") == "status_dim", "plan badge")
        local reset = text(row(shown, "5-hour"))
        assert(reset:find("2h10m$") and utf8.len(reset) == 36, reset)
        assert(text(row(shown, "7-day")):find("3d4h$"), dump(shown))
        assert(style_of(shown, "  62%") == "tool_success")
        assert(style_of(shown, "  95%") == "tool_error")
        assert(text(row(shown, "Extra usage")):find("$2.33 spent$"), dump(shown))
        assert(not any(shown, "0%  "), "a limit with no percentage draws no bar")
    "##);
}

#[test]
fn limits_fetch_is_throttled_and_follows_the_provider() {
    run(r##"
        local now = 1700000000
        os.time = function() return now end
        load_plugin()
        assert(usage_calls == 1 and not any(shown, "LIMITS"), "no usage endpoint hides LIMITS")
        refresh()
        fire("TurnEnd", { reason = "finished", cost = 0.1 })
        assert(usage_calls == 1, "asks once per refresh window: " .. usage_calls)

        now = now + 300
        provider_usage = { limits = { { label = "5-hour", percentage = 10 } } }
        refresh()
        assert(usage_calls == 2 and any(shown, "LIMITS"), dump(shown))

        provider_usage = nil
        now = now + 300
        refresh()
        assert(usage_calls == 3 and any(shown, "5-hour"), "a nil answer keeps the last one")

        usage_error = "connection reset"
        now = now + 300
        refresh()
        assert(usage_calls == 4 and any(shown, "5-hour"), "a raising fetch keeps the last answer")
        local warned = row(warnings, "connection reset")
        assert(warned and warned:find("^sidebar: limits: "), "and logs why")
        usage_error = nil

        session.model = "openai/gpt-5"
        refresh()
        assert(usage_slug == "openai" and not any(shown, "LIMITS"), "another provider's quotas do not show")
        session.model = "anthropic/claude-sonnet-4-5"
        refresh()
        session.model = "openai/gpt-5"
        refresh()
        assert(usage_calls == 5, "each provider keeps its own refresh window: " .. usage_calls)
        session.model = "anthropic/claude-sonnet-4-5"
        refresh()
        assert(any(shown, "5-hour"), "switching back shows the kept answer at once")

        session.model = "local-model"
        refresh()
        assert(not any(shown, "LIMITS"), "a model with no provider shows no quotas")
    "##);
}

#[test]
fn limits_fetch_never_holds_the_redraw() {
    run(r##"
        provider_hang = true
        provider_usage = { limits = { { label = "5-hour", percentage = 10 } } }
        load_plugin()
        assert(usage_calls == 1 and any(shown, "USAGE"), "the panel draws while the fetch waits")
        assert(not any(shown, "LIMITS"))
        resume_fetch()
        assert(any(shown, "LIMITS") and any(shown, "5-hour"), "the answer repaints: " .. dump(shown))
    "##);
}

#[test]
fn inactive_files_runs_no_git() {
    run_dirty(
        r##"
        OPTS = { sections = "usage" }
        load_plugin()
        touch()
        refresh()
        assert(git_runs == 0 and diff_calls == 0, "unlisted FILES runs no git")
        assert(usage_calls == 0, "unlisted LIMITS fetches nothing")
    "##,
    );
    run_dirty(
        r##"
        layer({ id = "files", title = "MINE", draw = function(ctx) return ctx.style("mine") end })
        load_plugin()
        touch()
        refresh()
        assert(any(shown, "mine") and git_runs == 0, "replaced FILES runs no git")
    "##,
    );
}

#[test]
fn sections_option_sets_order_and_visibility() {
    run_dirty(
        r##"
        layer({ id = "tools", title = "TOOLS" })
        layer({ id = "line", into = "tools", draw = function(ctx) return ctx.style("x") end })
        OPTS = { sections = "tools, files" }
        load_plugin()
        assert(heads(shown) == "TOOLS,FILES", heads(shown))
    "##,
    );
    run_dirty(
        r##"
        OPTS = { sections = "nope,files,files" }
        load_plugin()
        assert(heads(shown) == "FILES", "unknown ids skipped, duplicates collapse: " .. heads(shown))
    "##,
    );
}
