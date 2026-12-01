//! Kmlens 桌面版（Linux/Wayland）：GTK4 + WebKitGTK 6.0 壳，内核 index.html 零改动。
//!
//! 桥接面（与 Android MainActivity 等价）：
//! - 注入 `window.KmlensHost` shim（pickFile / openExternalError / getRecents /
//!   openRecent / clearRecents），经 UserContentManager 消息桥回传宿主；
//!   `getRecents` 同步返回由 DocumentStart 注入的 `__kmlensRecents` 变量，
//!   宿主在最近文件变化后用 evaluate_javascript 刷新该变量。
//! - 宿主 → 内核：`__onKmlensFile(name, payload)`（`__onKmlensShapefile` /
//!   `__onKmlensCancel` 桌面端不触发）、`ERR(msg)` 提示。
//! - 内核资产经自定义 `kmlens://app/` scheme 供相对路径 fetch 使用。
//!
//! 线程模型：文件读取/ogr2ogr 在工作线程；结果经 `MainContext::invoke` 回主线程。
//! 主线程通过 `Application::default → active_window → child` 反查 WebView，
//! 避免跨线程持有 GObject；页面就绪前的 JS 调用进入 pending 队列，
//! `LoadEvent::Finished` 后统一放行。

mod codec;
mod convert;
mod recents;

use gtk::gio;
use gtk::glib;
use gtk::prelude::*;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::sync::OnceLock;
use webkit6::prelude::*;
use webkit6::{LoadEvent, URISchemeRequest, UserContentInjectedFrames, UserScriptInjectionTime, WebView};

const SCHEME_PREFIX: &str = "kmlens://app/";
const KERNEL_ENTRY: &str = "kmlens://app/index.html";
const BG_COLOR: &str = "#0D1117";

/// 打开对话框的过滤器模式（L0 + L1）。
const OPEN_PATTERNS: &[&str] = &[
    "*.kml", "*.kmz", "*.geojson", "*.json", "*.geojsonl", "*.ndjson", "*.jsonl",
    "*.gpkg", "*.gpx", "*.csv", "*.wkt", "*.shp", "*.shp.zip", "*.zip",
    "*.gml", "*.topojson", "*.esrijson", "*.tab", "*.mif", "*.mid",
    "*.sqlite", "*.db", "*.vrt",
];

static READY: AtomicBool = AtomicBool::new(false);
static PENDING: OnceLock<Mutex<Vec<String>>> = OnceLock::new();

fn pending() -> &'static Mutex<Vec<String>> {
    PENDING.get_or_init(|| Mutex::new(Vec::new()))
}

fn main() -> glib::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();

    // CLI 转换模式：`kmlens --convert <file>` 输出内核载荷（无 GUI，供冒烟与管道使用）。
    if let Some(pos) = args.iter().position(|a| a == "--convert") {
        return match args.get(pos + 1) {
            Some(p) => run_convert_cli(Path::new(p)),
            None => {
                eprintln!("--convert 需要文件路径");
                glib::ExitCode::FAILURE
            }
        };
    }

    let app = gtk::Application::builder()
        .application_id("com.kmlens.app")
        .flags(gio::ApplicationFlags::HANDLES_OPEN)
        .build();

    app.connect_activate(|app| build_ui(app));
    app.connect_open(|app, files, _hint| {
        app.activate();
        for f in files {
            if let Some(p) = f.path() {
                open_path_main(&p, true);
            }
        }
    });
    app.run()
}

fn run_convert_cli(path: &Path) -> glib::ExitCode {
    match convert::load_file(path) {
        Ok(loaded) => {
            println!("{}", loaded.payload);
            if let Some(note) = loaded.note {
                eprintln!("{note}");
            }
            glib::ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("{e}");
            glib::ExitCode::FAILURE
        }
    }
}

fn build_ui(app: &gtk::Application) {
    let webview = WebView::new();
    if let Ok(rgba) = gtk::gdk::RGBA::parse(BG_COLOR) {
        webview.set_background_color(&rgba);
    }

    // 自定义 scheme：kmlens://app/<相对路径> → 内核资产
    let ctx = webview
        .web_context()
        .expect("WebView 未关联 WebContext");
    ctx.register_uri_scheme("kmlens", |req| serve_asset(req));

    // 消息桥：内核 postMessage → 宿主
    let ucm = webview
        .user_content_manager()
        .expect("WebView 未关联 UserContentManager");
    let _ = ucm.register_script_message_handler("kmlensHost", None::<&str>);
    ucm.connect_script_message_received(Some("kmlensHost"), |_, value| handle_host_message(value));

    // KmlensHost shim（DocumentStart 注入，getRecents 同步读 __kmlensRecents）
    let shim = shim_js(&codec::json_quote(&recents::kernel_json()));
    let script = webkit6::UserScript::new(
        &shim,
        UserContentInjectedFrames::AllFrames,
        UserScriptInjectionTime::Start,
        &[],
        &[],
    );
    ucm.add_script(&script);

    webview.load_uri(KERNEL_ENTRY);
    webview.connect_load_changed(|_, ev| {
        if ev == LoadEvent::Finished {
            flush_pending();
        }
    });

    let win = gtk::ApplicationWindow::builder()
        .application(app)
        .title("Kmlens")
        .default_width(1280)
        .default_height(860)
        .child(&webview)
        .build();
    win.present();
}

/// 主线程反查 WebView：default application → active window → child。
fn with_webview<R>(f: impl FnOnce(&WebView) -> R) -> Option<R> {
    let app = gio::Application::default()?.dynamic_cast::<gtk::Application>().ok()?;
    let win = app.active_window()?;
    let webview = win.child()?.downcast::<WebView>().ok()?;
    Some(f(&webview))
}

// ============ 宿主 → 内核 JS ============

fn push_js(expr: String) {
    if !READY.load(Ordering::SeqCst) {
        pending().lock().unwrap().push(expr);
        return;
    }
    run_js(&expr);
}

fn run_js(expr: &str) {
    let r = with_webview(|wv| {
        wv.evaluate_javascript(expr, None, None, None::<&gio::Cancellable>, |res| {
            if let Err(e) = res {
                eprintln!("[kmlens] JS 执行失败：{e}");
            }
        });
    });
    if r.is_none() {
        eprintln!("[kmlens] WebView 不可用，丢弃 JS");
    }
}

fn flush_pending() {
    let mut q = pending().lock().unwrap();
    for expr in q.drain(..) {
        run_js(&expr);
    }
    READY.store(true, Ordering::SeqCst);
}

/// 提示：stderr + 内核 ERR（状态条）。
fn toast(msg: &str) {
    eprintln!("[kmlens] {msg}");
    push_js(format!("typeof ERR === 'function' && ERR({})", codec::json_quote(msg)));
}

fn refresh_recents() {
    push_js(format!("window.__kmlensRecents = {}", codec::json_quote(&recents::kernel_json())));
}

// ============ 文件打开链路 ============

/// 主线程入口：工作线程读文件/转换，主线程喂内核。
fn open_path_main(path: &Path, persist: bool) {
    let path = path.to_path_buf();
    std::thread::spawn(move || {
        let res = convert::load_file(&path);
        glib::MainContext::default().invoke(move || match res {
            Ok(loaded) => deliver(loaded, persist),
            Err(e) => toast(&e),
        });
    });
}

fn deliver(loaded: convert::Loaded, persist: bool) {
    if persist {
        recents::record(&loaded.path, &loaded.name);
        refresh_recents();
    }
    push_js(format!(
        "window.__onKmlensFile({}, {})",
        codec::json_quote(&loaded.name),
        codec::json_quote(&loaded.payload)
    ));
    probe_kernel_state();
    if let Some(note) = loaded.note {
        toast(&note);
    }
}

/// 冒烟探针：`KMLENS_PROBE=1` 时，喂入 3 秒后读取内核全局状态（图层节点数、时间轴）
/// 打印到 stderr，用于无截图环境的自动化验证。
fn probe_kernel_state() {
    if std::env::var("KMLENS_PROBE").is_err() {
        return;
    }
    glib::timeout_add_local(std::time::Duration::from_millis(3000), move || {
        with_webview(|wv| {
            wv.evaluate_javascript(
                "JSON.stringify({nodes: (typeof nodes!=='undefined')?nodes.length:-1, \
                 hasTime: (typeof hasTime!=='undefined')?hasTime:null, \
                 mapReady: (typeof map!=='undefined')&&map!==null})",
                None,
                None,
                None::<&gio::Cancellable>,
                |res| match res {
                    Ok(v) => eprintln!("[kmlens] 内核状态: {}", v.to_string()),
                    Err(e) => eprintln!("[kmlens] 探针失败: {e}"),
                },
            );
        });
        glib::ControlFlow::Break
    });
}

// ============ 消息桥处理 ============

#[derive(serde::Deserialize)]
struct HostMsg {
    m: String,
    #[serde(default)]
    msg: Option<String>,
    #[serde(default)]
    uri: Option<String>,
}

fn handle_host_message(value: &javascriptcore6::Value) {
    let json = match value.to_json(0).map(|s| s.to_string()) {
        Some(j) => j,
        None => return,
    };
    let msg: HostMsg = match serde_json::from_str(&json) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("[kmlens] 桥消息解析失败：{e}（raw={json}）");
            return;
        }
    };
    match msg.m.as_str() {
        "pickFile" => show_open_dialog(),
        "openExternalError" => toast(msg.msg.as_deref().unwrap_or("未知错误")),
        "openRecent" => {
            if let Some(uri) = msg.uri {
                open_path_main(Path::new(&uri), false);
            }
        }
        "clearRecents" => {
            recents::clear();
            refresh_recents();
        }
        other => eprintln!("[kmlens] 未知桥方法：{other}"),
    }
}

#[allow(deprecated)] // FileChooserNative 系列自 4.10 弃用，但仍是 portal 兼容最稳的选文件通道
fn show_open_dialog() {
    let native = gtk::FileChooserNative::new(
        Some("打开地图数据文件"),
        None::<&gtk::Window>,
        gtk::FileChooserAction::Open,
        Some("打开"),
        Some("取消"),
    );
    let filter = gtk::FileFilter::new();
    filter.set_name(Some("地图数据（KML/KMZ/GeoJSON/GPKG/GPX/CSV/WKT/shp/GML/TopoJSON/SQLite/MapInfo）"));
    for pat in OPEN_PATTERNS {
        filter.add_pattern(pat);
    }
    native.add_filter(&filter);
    let all = gtk::FileFilter::new();
    all.set_name(Some("所有文件"));
    all.add_pattern("*");
    native.add_filter(&all);
    native.connect_response(|native, resp| {
        if resp == gtk::ResponseType::Accept {
            if let Some(file) = native.file() {
                if let Some(path) = file.path() {
                    open_path_main(&path, true);
                }
            }
        }
    });
    native.show();
}

// ============ 资产 scheme 服务 ============

fn assets_root() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("KMLENS_ASSETS") {
        let p = PathBuf::from(p);
        if p.join("index.html").is_file() {
            return Some(p);
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(bin) = exe.parent() {
            let candidates = [
                bin.join("assets/kmlens"),
                bin.parent().map(|d| d.join("share/kmlens")).unwrap_or_default(),
            ];
            for c in candidates {
                if c.join("index.html").is_file() {
                    return Some(c);
                }
            }
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        let c = cwd.join("assets/kmlens");
        if c.join("index.html").is_file() {
            return Some(c);
        }
    }
    None
}

fn content_type(rel: &str) -> &'static str {
    match rel.rsplit('.').next().unwrap_or("").to_ascii_lowercase().as_str() {
        "html" => "text/html; charset=utf-8",
        "js" => "application/javascript",
        "css" => "text/css",
        "json" => "application/json",
        "kml" => "application/vnd.google-earth.kml+xml",
        _ => "application/octet-stream",
    }
}

fn serve_asset(req: &URISchemeRequest) {
    let uri = req.uri().map(|s| s.to_string()).unwrap_or_default();
    let rel = match uri.strip_prefix(SCHEME_PREFIX) {
        Some(r) if !r.is_empty() && !r.contains("..") => r.to_string(),
        _ => return finish_error(req, "无效的内核路径"),
    };
    let root = match assets_root() {
        Some(r) => r,
        None => return finish_error(req, "内核资产目录未找到（检查 KMLENS_ASSETS）"),
    };
    let path = root.join(&rel);
    match std::fs::read(&path) {
        Ok(data) => {
            let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from(&data));
            req.finish(&stream, data.len() as i64, Some(content_type(&rel)));
        }
        Err(_) => finish_error(req, &format!("内核资产缺失：{rel}")),
    }
}

fn finish_error(req: &URISchemeRequest, msg: &str) {
    let mut err = glib::Error::new(gio::IOErrorEnum::NotFound, msg);
    req.finish_error(&mut err);
    eprintln!("[kmlens] {msg}");
}

// ============ KmlensHost shim ============

fn shim_js(recents_json_literal: &str) -> String {
    format!(
        r#"(function() {{
  window.__kmlensRecents = {recents};
  var send = function(o) {{
    try {{ window.webkit.messageHandlers.kmlensHost.postMessage(o); }} catch (e) {{}}
  }};
  window.KmlensHost = {{
    pickFile: function() {{ send({{m:'pickFile'}}); }},
    openExternalError: function(msg) {{ send({{m:'openExternalError', msg:String(msg == null ? '' : msg)}}); }},
    getRecents: function() {{ return window.__kmlensRecents; }},
    openRecent: function(uri) {{ send({{m:'openRecent', uri:String(uri)}}); }},
    clearRecents: function() {{ send({{m:'clearRecents'}}); }}
  }};
}})();"#,
        recents = recents_json_literal
    )
}
