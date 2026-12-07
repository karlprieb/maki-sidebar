use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use maki_agent::session::StoredSession;
use maki_agent::tools::ToolRegistry;
use maki_lua::{PluginError, PluginHost, PluginPermissions, SessionRequest, Split, UiAction};
use serde_json::{Value, json};
use tokio::sync::mpsc::UnboundedReceiver;

const PLUGIN_NAME: &str = "maki-sidebar";
const WAIT: Duration = Duration::from_secs(10);

fn root() -> &'static Path {
    Path::new(env!("CARGO_MANIFEST_DIR"))
}

/// Grants exactly what plugin.toml requests, so a call the manifest does not
/// cover fails here as it would for a user.
fn manifest_permissions(root: &Path) -> PluginPermissions {
    let manifest: toml::Table = std::fs::read_to_string(root.join("plugin.toml"))
        .unwrap()
        .parse()
        .unwrap();
    let granted = manifest["permissions"]
        .as_table()
        .unwrap()
        .iter()
        .filter(|(_, v)| v.as_bool() == Some(true))
        .map(|(k, _)| k.as_str());
    PluginPermissions::from_approved(granted)
}

fn load(opts: Value) -> Result<PluginHost, PluginError> {
    let host = PluginHost::new(Arc::new(ToolRegistry::new())).unwrap();
    let Value::Object(opts) = opts else {
        panic!("opts must be an object")
    };
    host.load_package(
        PLUGIN_NAME,
        root(),
        manifest_permissions(root()),
        Arc::new(opts),
    )?;
    Ok(host)
}

fn next_action(rx: &mut UnboundedReceiver<UiAction>) -> UiAction {
    let deadline = Instant::now() + WAIT;
    loop {
        if let Ok(action) = rx.try_recv() {
            return action;
        }
        assert!(
            Instant::now() < deadline,
            "the plugin sent nothing to the UI"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn loads_with_manifest_permissions() {
    load(json!({ "sections": "usage,files" })).unwrap();
}

#[test]
fn rejects_bad_options() {
    for opts in [json!({ "sections": 3 }), json!({ "section": "usage" })] {
        assert!(load(opts.clone()).is_err(), "accepted {opts}");
    }
}

/// Answers the requests of the first draw the way the UI would. The split must dock
/// right without focus. A plugin holding no permission must see the slot priced at
/// nothing, or the host would skip its layers.
#[test]
fn first_draw_docks_right_and_the_slot_is_free() {
    let mut host = load(json!({})).unwrap();
    host.load_package(
        "layer",
        &root().join("tests/fixtures/layer"),
        PluginPermissions::from_approved([]),
        Default::default(),
    )
    .unwrap();
    let mut rx = host.take_ui_action_rx().unwrap();
    let sid = StoredSession::new("prov/model", "/tmp").id.to_string();
    let (mut docked, mut priced) = (false, false);
    while !(docked && priced) {
        match next_action(&mut rx) {
            UiAction::Session {
                req: SessionRequest::Current,
                reply_tx,
            } => reply_tx.send(Ok(json!(sid))).unwrap(),
            UiAction::Session {
                req: SessionRequest::Read { .. },
                reply_tx,
            } => reply_tx
                .send(Ok(json!({
                    "id": sid,
                    "cwd": root(),
                    "status": "idle",
                    "usage": {},
                    "context_size": 0,
                    "context_window": 0,
                })))
                .unwrap(),
            UiAction::OpenWin {
                session,
                config,
                focus,
                ..
            } => {
                assert_eq!(
                    session.map(|s| s.to_string()).as_deref(),
                    Some(sid.as_str())
                );
                assert!(matches!(config.split, Split::Right) && !focus);
                docked = true;
            }
            UiAction::Flash(msg) => {
                assert_eq!(msg, "sidebar.sections costs 0 permissions");
                priced = true;
            }
            _ => {}
        }
    }
}
