//! Kmlens 桌面版（Linux/Wayland）：GTK4 + WebKitGTK 6.0 壳，内核 index.html 零改动。
//!
//! 桥接面（与 Android MainActivity 等价）：
//! - 注入 `window.KmlensHost` shim（pickFile / openExternalError / getRecents /
//!   openRecent / clearRecents），经 UserContentManager 消息桥回传宿主；
//!   `getRecents` 同步返回由 DocumentStart 注入的 `__kmlensRecents` 变量，
//!   宿主在最近文件变化后用 evaluate_javascript 刷新该变量。
//! - 宿主 → 内核：`__onKmlensFile(name, payload)`（`__onKmlensShapefile` /
//!   `__onKmlensCancel` 桌面端不触发）、`ERR(msg)` 提示；L2 栅格经
//!   evaluate_javascript 直接调页面主世界的 `L.imageOverlay` / `L.tileLayer`。
//! - 内核资产经自定义 `kmlens://app/` scheme 供相对路径 fetch 使用；
//!   L2 栅格经 `kmlens://raster/`（PNG）与 `kmlens://mbtiles/`（瓦片）供给。
//! - 文件对话框默认打开上次目录（最近文件推导）；`KMLENS_SHOT=<png>` 为
//!   截图模式（渲染完成后截可视区存 PNG 退出）。
//!
//! 线程模型：文件读取/ogr2ogr 在工作线程；结果经 `MainContext::invoke` 回主线程。
//! 主线程通过 `Application::default → active_window → child` 反查 WebView，
//! 避免跨线程持有 GObject；页面就绪前的 JS 调用进入 pending 队列，
//! `LoadEvent::Finished` 后统一放行。

mod codec;
mod convert;
mod qgis;
mod raster;
mod recents;
mod settings;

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

/// 打开对话框的过滤器模式（L0 + L1 + L2 + L3）。
const OPEN_PATTERNS: &[&str] = &[
    "*.kml", "*.kmz", "*.geojson", "*.json", "*.geojsonl", "*.ndjson", "*.jsonl",
    "*.gpkg", "*.gpx", "*.csv", "*.wkt", "*.shp", "*.shp.zip", "*.zip",
    "*.gml", "*.topojson", "*.esrijson", "*.tab", "*.mif", "*.mid",
    "*.sqlite", "*.db", "*.vrt",
    "*.tif", "*.tiff", "*.mbtiles",
    "*.qgs", "*.qgz",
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

    // 探针/截图模式用 NON_UNIQUE：不与已运行的主实例合并（否则本进程被远程激活后静默退出，探针失效）
    let mut app_flags = gio::ApplicationFlags::HANDLES_OPEN;
    if std::env::var("KMLENS_PROBE").is_ok() || std::env::var("KMLENS_SHOT").is_ok() {
        app_flags |= gio::ApplicationFlags::NON_UNIQUE;
    }
    let app = gtk::Application::builder()
        .application_id("com.kmlens.app")
        .flags(app_flags)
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
        Ok(product) => match product {
            convert::Product::Vector(loaded) => {
                println!("{}", loaded.payload);
                if let Some(note) = loaded.note {
                    eprintln!("{note}");
                }
            }
            other => {
                // 栅格/工程无文本载荷：输出 JSON 摘要供冒烟断言
                println!("{}", summarize(&other));
            }
        },
        Err(e) => {
            eprintln!("{e}");
            return glib::ExitCode::FAILURE;
        }
    }
    glib::ExitCode::SUCCESS
}

/// CLI 摘要（--convert 用于非矢量产物）：产物类型 + 名称 + 关键参数。
fn summarize(p: &convert::Product) -> String {
    match p {
        convert::Product::Vector(l) => serde_json::json!({
            "kind": "vector", "name": l.name,
            "features": convert::count_features(&l.payload),
        }).to_string(),
        convert::Product::Raster { name, layer, .. } => {
            let l = match layer {
                raster::RasterLayer::Image { url, bounds } => serde_json::json!({
                    "kind": "image", "name": name, "url": url, "bounds": bounds,
                }),
                raster::RasterLayer::Tiles { url, min_zoom, max_zoom, bounds } => serde_json::json!({
                    "kind": "tiles", "name": name, "url": url,
                    "minZoom": min_zoom, "maxZoom": max_zoom, "bounds": bounds,
                }),
                raster::RasterLayer::Wms { url, layers, crs, .. } => serde_json::json!({
                    "kind": "wms", "name": name, "url": url, "layers": layers, "crs": crs,
                }),
            };
            l.to_string()
        }
        convert::Product::Multi { items, .. } => serde_json::json!({
            "kind": "multi",
            "items": items.iter().map(|i| {
                let v: serde_json::Value = serde_json::from_str(&summarize(i)).unwrap_or_default();
                v
            }).collect::<Vec<_>>(),
        }).to_string(),
    }
}

fn build_ui(app: &gtk::Application) {
    let app_settings = settings::load();
    let webview = WebView::new();
    if let Ok(rgba) = gtk::gdk::RGBA::parse(BG_COLOR) {
        webview.set_background_color(&rgba);
    }
    apply_proxy(&webview, &app_settings);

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
    let shim = shim_js(
        &codec::json_quote(&recents::kernel_json()),
        app_settings.decorated,
        &settings::proxy_json_literal(&app_settings),
    );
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

    // 截图模式（KMLENS_SHOT=<png 绝对路径>）：喂入渲染完成后截可视区存 PNG 再退出，
    // 供 README/软件中心使用（本机无 xwd/grim，GNOME 截图 DBus 被会话安全层拒绝）；
    // KMLENS_SIDEBAR=1 时先展开图层侧栏再截图（验证侧栏让位布局用）
    if let Ok(shot) = std::env::var("KMLENS_SHOT") {
        if !shot.is_empty() {
            let shot_path = PathBuf::from(shot);
            if std::env::var("KMLENS_SIDEBAR").as_deref() == Ok("1") {
                push_js("typeof toggleSide === 'function' && toggleSide(true)".to_string());
            }
            // KMLENS_COORDMENU=1 时模拟右键在屏中偏右下弹出坐标菜单（验证渲染用，不触发复制）
            if std::env::var("KMLENS_COORDMENU").as_deref() == Ok("1") {
                push_js("typeof openCoordMenu === 'function' && openCoordMenu(22.541215, 114.058391, Math.round(window.innerWidth*0.62), Math.round(window.innerHeight*0.62))".to_string());
            }
            // KMLENS_SEARCH=1 时打开搜索浮层并预填坐标（验证渲染用，不触发跳转）
            if std::env::var("KMLENS_SEARCH").as_deref() == Ok("1") {
                push_js("if (typeof openSearch === 'function') { openSearch(); document.getElementById('searchin').value = '22.541215, 114.058391'; }".to_string());
            }
            // KMLENS_SEARCHCLICK=1 时程序化真实点击 🔍 按钮（走完整 onclick/stopPropagation 链路）
            if std::env::var("KMLENS_SEARCHCLICK").as_deref() == Ok("1") {
                push_js("var sb = document.getElementById('searchbtn'); if (sb) sb.click(); else window.__kmlensNoBtn = true;".to_string());
            }
            // POPZOOM 模式：弹窗等 mount 后才开、点击在其 +350ms——固定时刻会因启动时序漂移拍早；
            // 改为轮询内核放大态旗标 __kmlensLgReady 就绪后截图（60 次 = 15s 兜底），只截一次
            if std::env::var("KMLENS_POPZOOM").as_deref() == Ok("1") {
                let taken = std::rc::Rc::new(std::cell::Cell::new(false));
                let n = std::rc::Rc::new(std::cell::Cell::new(0u32));
                let (t2, n2, sp2) = (taken.clone(), n.clone(), shot_path.clone());
                glib::timeout_add_local(std::time::Duration::from_millis(250), move || {
                    if t2.get() { return glib::ControlFlow::Break; }
                    let c = n2.get() + 1;
                    n2.set(c);
                    if c > 60 {
                        t2.set(true);
                        take_screenshot(&sp2);
                        return glib::ControlFlow::Break;
                    }
                    let (t3, s3) = (t2.clone(), sp2.clone());
                    with_webview(|wv| {
                        wv.evaluate_javascript("window.__kmlensLgReady === true", None, None,
                            None::<&gio::Cancellable>,
                            move |res| {
                                if let Ok(v) = res {
                                    if v.to_string() == "true" && !t3.get() {
                                        t3.set(true);
                                        take_screenshot(&s3);
                                    }
                                }
                            });
                    });
                    glib::ControlFlow::Continue
                });
            } else {
                glib::timeout_add_local(std::time::Duration::from_millis(4500), move || {
                    take_screenshot(&shot_path);
                    glib::ControlFlow::Break
                });
            }
        }
    }

    // KMLENS_POPZOOM=1：程序化打开详情弹窗并真实点击 .kz 放大按钮
    //（走 popupopen 接线 + 文档级 capture 委托 + localStorage 持久化链路；独立于 SHOT 块，可与 PROBE/SHOT 组合）
    // 等待 L/map 就绪且数据已挂载（nodes.length>0）：clearAll 的 eachLayer 会移除已开弹窗，避免 mount 竞争
    if std::env::var("KMLENS_POPZOOM").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensPopLog = []; \
            try { localStorage.removeItem('kmlens_poplg'); } catch(e) {} \
            (function w(){ \
              if (!(typeof L !== 'undefined' && typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                          L.popup().setLatLng(map.containerPointToLatLng([300, 620])).setContent(\
                            '<div class=\"kpop\"><div class=\"khd\"><span class=\"kttl\">彈窗縮放驗證</span><button class=\"kz\" title=\"放大／縮小詳情框\">⤢</button></div>' + \
                            '<div>' + Array.apply(null, Array(30)).map(function(_, i){ return '驗證行 ' + (i + 1) + '：長內容應出現縱向滾動條，標題行 sticky 釘頂。'; }).join('<br>') + '</div></div>').openOn(map); \
                  window.__kmlensPopLog.push('opened'); \
                  setTimeout(function(){ var b = document.querySelector('.kpop .kz'); if (b) { b.click(); window.__kmlensPopLog.push('clicked'); \
                    var iv = setInterval(function(){ var c = document.querySelector('.leaflet-popup-content'); \
                      if (c && c.classList.contains('kpop-lg')) { window.__kmlensLgReady = true; clearInterval(iv); } }, 100); \
                    setTimeout(function(){ clearInterval(iv); }, 6000); } \
                    else { window.__kmlensPopLog.push('nobtn'); } }, 350); \
                } catch(e) { window.__kmlensPopLog.push('err:' + e); } \
              }, 700); \
            })();".to_string());
    }

    // KMLENS_FOLD=1：程序化点击「全折」→ 缓存重挂载重建树 → 断言折叠状态由 localStorage 恢复
    //（验证 R28 全折按钮 + 折叠持久化端到端链路）
    if std::env::var("KMLENS_FOLD").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensFoldLog = []; \
            try { localStorage.removeItem('kmlens_fold_v1'); } catch(e) {} \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 1)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var b = document.getElementById('tfold'); \
                  if (!b) { window.__kmlensFoldLog.push('nobtn'); return; } \
                  b.click(); \
                  window.__kmlensFoldLog.push('folded:' + document.querySelectorAll('#tree .tnode.closed').length + ':key:' + window.__kmlensDocKey); \
                  setTimeout(function(){ \
                    var r = (typeof __kmlensRemount === 'function') ? __kmlensRemount() : 'nofn'; \
                    window.__kmlensFoldLog.push('remount:' + r + ':closed:' + document.querySelectorAll('#tree .tnode.closed').length + ':key:' + window.__kmlensDocKey + ':feed:' + (window.__kmlensLastFeed ? window.__kmlensLastFeed.n : null)); \
                    setTimeout(function(){ \
                      var u = document.getElementById('tunfold'); \
                      if (u) u.click(); \
                      window.__kmlensFoldLog.push('unfolded:' + document.querySelectorAll('#tree .tnode.closed').length); \
                      window.__kmlensFoldReady = true; \
                    }, 700); \
                  }, 900); \
                } catch(e) { window.__kmlensFoldLog.push('err:' + e); } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_RELOAD=1：程序化真实点击 🔄 重新載入按钮（宿主重读链路 + 内核缓存兜底均可验证）
    // 等待数据挂载（nodes.length>0）后再点击，避免 mount 竞争
    if std::env::var("KMLENS_RELOAD").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensReloadLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var b = document.getElementById('reloadbtn'); \
                if (b) { b.click(); window.__kmlensReloadLog.push('clicked'); } \
                else { window.__kmlensReloadLog.push('nobtn'); } \
              }, 700); \
            })();".to_string());
    }

    // KMLENS_PROBE 且无 CLI 文件：connect_open 不会触发 deliver，8s 兜底起探针
    //（RELOAD 模式验证缓存兜底链路：默认示例由内核自行 fetch mount，不走宿主喂入）
    if std::env::var("KMLENS_PROBE").is_ok() {
        glib::timeout_add_local(std::time::Duration::from_millis(8000), move || {
            probe_kernel_state();
            glib::ControlFlow::Break
        });
    }

    let win = gtk::ApplicationWindow::builder()
        .application(app)
        .title("Kmlens")
        .default_width(1280)
        .default_height(860)
        .child(&webview)
        .build();
    // 无边框模式（设置菜单可切回；宿主持久化 settings.json）
    win.set_decorated(app_settings.decorated);

    // 全屏快捷键 F11（设置菜单里也有入口，经桥 toggleFullscreen）
    let ec = gtk::EventControllerKey::new();
    ec.connect_key_pressed(|_, key, _, _mods| {
        if key == gtk::gdk::Key::F11 {
            toggle_fullscreen();
            glib::Propagation::Stop
        } else {
            glib::Propagation::Proceed
        }
    });
    win.add_controller(ec);

    win.present();
}

// ============ 窗口与代理（R20） ============

/// 主线程反查应用窗口。
fn with_window<R>(f: impl FnOnce(&gtk::ApplicationWindow) -> R) -> Option<R> {
    let app = gio::Application::default()?.dynamic_cast::<gtk::Application>().ok()?;
    let win = app.active_window()?.downcast::<gtk::ApplicationWindow>().ok()?;
    Some(f(&win))
}

fn toggle_fullscreen() {
    let _ = with_window(|win| {
        if win.is_fullscreen() {
            win.unfullscreen();
        } else {
            win.fullscreen();
        }
    });
}

/// 代理只作用于 WebKitGTK network session（瓦片/资料请求），不改系统代理。
/// webkit6 crate 未绑定该 API，走 ffi（WebKitNetworkSession::set_proxy_settings，2.42+）。
fn apply_proxy(webview: &WebView, s: &settings::Settings) {
    use gtk::glib::translate::ToGlibPtr;
    let Some(session) = webview.network_session() else {
        eprintln!("[kmlens] network session 不可用，代理未应用");
        return;
    };
    unsafe {
        if s.proxy_on && !s.proxy_host.is_empty() && s.proxy_port > 0 {
            let uri = format!("http://{}:{}", s.proxy_host, s.proxy_port);
            let ps = webkit6::NetworkProxySettings::new(Some(&uri), &[]);
            webkit6::ffi::webkit_network_session_set_proxy_settings(
                session.to_glib_none().0,
                webkit6::ffi::WEBKIT_NETWORK_PROXY_MODE_CUSTOM,
                ps.to_glib_none().0,
            );
            eprintln!("[kmlens] 代理已应用：{uri}");
        } else {
            webkit6::ffi::webkit_network_session_set_proxy_settings(
                session.to_glib_none().0,
                webkit6::ffi::WEBKIT_NETWORK_PROXY_MODE_DEFAULT,
                std::ptr::null_mut(),
            );
        }
    }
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

// ============ 当前文件追踪（R27 重新載入） ============

/// 最近一次宿主喂入数据的来源路径与名称（🔄 重读磁盘用）。
/// 拖放/内置示例不经过宿主喂入链，不记录——内核按 __kmlensHostFed 标志自行走缓存重挂载兜底。
static CURRENT: OnceLock<Mutex<Option<(PathBuf, String)>>> = OnceLock::new();

fn record_current(path: &str, name: &str) {
    if path.is_empty() {
        return;
    }
    *CURRENT.get_or_init(|| Mutex::new(None)).lock().unwrap() =
        Some((PathBuf::from(path), name.to_string()));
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
            Ok(product) => deliver_product(product, persist),
            Err(e) => toast(&e),
        });
    });
}

fn deliver_product(product: convert::Product, persist: bool) {
    match product {
        convert::Product::Vector(loaded) => deliver(loaded, persist),
        convert::Product::Raster { name, layer, path, note } => {
            record_current(&path, &name);
            if persist && !path.is_empty() {
                recents::record(&path, &name);
                refresh_recents();
            }
            mount_raster(&name, &layer);
            probe_kernel_state();
            if let Some(n) = note {
                toast(&n);
            }
        }
        convert::Product::Multi { path, items, note } => {
            if persist {
                let stem = Path::new(&path)
                    .file_stem()
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_default();
                recents::record(&path, &stem);
                refresh_recents();
            }
            for item in items {
                deliver_product(item, false);
            }
            // 递归 items 会覆盖 CURRENT：恢复为工程主路径（刷新 = 重读工程整体重放）
            let stem = Path::new(&path)
                .file_stem()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            record_current(&path, &stem);
            if let Some(n) = note {
                toast(&n);
            }
        }
    }
}

/// L2 栅格挂载：直接调页面主世界的 L.imageOverlay / L.tileLayer（内核零改动）。
/// 同名旧叠层先移除；Image/Tiles 自动 fitBounds。
fn mount_raster(name: &str, layer: &raster::RasterLayer) {
    let name_js = codec::json_quote(name);
    let js = match layer {
        raster::RasterLayer::Image { url, bounds } => {
            let b = serde_json::to_string(bounds).unwrap_or_default();
            let url_js = codec::json_quote(url);
            format!(
                r#"(function(){{var m=(typeof map!=='undefined')?map:null;if(!m||!window.L)return;
window.__kmlensOverlays=window.__kmlensOverlays||{{}};
var prev=window.__kmlensOverlays[{name}];if(prev)m.removeLayer(prev);
var b={bounds};
var l=L.imageOverlay({url},b,{{opacity:0.85}});l.addTo(m);m.fitBounds(b);
window.__kmlensOverlays[{name}]=l;}})();"#,
                name = name_js, url = url_js, bounds = b
            )
        }
        raster::RasterLayer::Tiles { url, min_zoom, max_zoom, bounds } => {
            let url_js = codec::json_quote(url);
            let fit = bounds
                .map(|b| serde_json::to_string(&b).unwrap_or_default())
                .unwrap_or_else(|| "null".to_string());
            format!(
                r#"(function(){{var m=(typeof map!=='undefined')?map:null;if(!m||!window.L)return;
window.__kmlensOverlays=window.__kmlensOverlays||{{}};
var prev=window.__kmlensOverlays[{name}];if(prev)m.removeLayer(prev);
var l=L.tileLayer({url},{{minZoom:{min},maxZoom:{max},maxNativeZoom:{max},opacity:0.85}});
l.addTo(m);if({fit})m.fitBounds({fit});
window.__kmlensOverlays[{name}]=l;}})();"#,
                name = name_js, url = url_js, min = min_zoom, max = max_zoom, fit = fit
            )
        }
        raster::RasterLayer::Wms { url, layers, format, .. } => {
            let url_js = codec::json_quote(url);
            let layers_js = codec::json_quote(layers);
            let format_js = codec::json_quote(format);
            format!(
                r#"(function(){{var m=(typeof map!=='undefined')?map:null;if(!m||!window.L)return;
window.__kmlensOverlays=window.__kmlensOverlays||{{}};
var prev=window.__kmlensOverlays[{name}];if(prev)m.removeLayer(prev);
var l=L.tileLayer.wms({url},{{layers:{layers},format:{format},transparent:true,opacity:0.85}});
l.addTo(m);window.__kmlensOverlays[{name}]=l;}})();"#,
                name = name_js, url = url_js, layers = layers_js, format = format_js
            )
        }
    };
    push_js(js);
}

fn deliver(loaded: convert::Loaded, persist: bool) {
    record_current(&loaded.path, &loaded.name);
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
    // 只读一次：deliver 触发后，build_ui 的兜底定时器不再重复读数
    static PROBE_DONE: AtomicBool = AtomicBool::new(false);
    if PROBE_DONE.swap(true, Ordering::SeqCst) {
        return;
    }
    // POPZOOM/RELOAD 模式：弹窗/重载要等数据挂载后才发生（mount 竞争防护），读数延后到 6.5s
    let wait_ms = if std::env::var("KMLENS_POPZOOM").as_deref() == Ok("1")
        || std::env::var("KMLENS_RELOAD").as_deref() == Ok("1")
        || std::env::var("KMLENS_FOLD").as_deref() == Ok("1") { 6500 } else { 3000 };
    glib::timeout_add_local(std::time::Duration::from_millis(wait_ms), move || {
        with_webview(|wv| {
            wv.evaluate_javascript(
                "JSON.stringify({nodes: (typeof nodes!=='undefined')?nodes.length:-1, \
                 hasTime: (typeof hasTime!=='undefined')?hasTime:null, \
                 mapReady: (typeof map!=='undefined')&&map!==null, \
                 overlays: Object.keys(window.__kmlensOverlays||{}).length, \
                 search: (typeof openSearch!=='undefined') ? (function(){ \
                   var b = document.getElementById('searchbtn'); \
                   var m = document.getElementById('searchmask'); \
                   return { os: typeof openSearch, btn: !!b, oc: b ? typeof b.onclick : 'nobtn', hid: m ? m.hidden : 'nomask' }; \
                 })() : null, \
                 pop: (typeof map!=='undefined'&&map!==null) ? (function(){ \
                   var c = document.querySelector('.leaflet-popup-content'); \
                   var b = c ? c.querySelector('.kpop .kz') : null; \
                   var st = 'ERR'; try { st = localStorage.getItem('kmlens_poplg'); } catch(e) {} \
                   return { open: !!c, lg: c ? c.classList.contains('kpop-lg') : null, \
                            glyph: b ? b.textContent : null, stored: st, \
                            kz: document.querySelectorAll('.kz').length, \
                            inW: c ? c.style.width : null, \
                            compW: c ? getComputedStyle(c).width : null, \
                            offW: c ? c.offsetWidth : null, \
                            html: c ? c.innerHTML.slice(0, 160) : null, \
                            log: window.__kmlensPopLog || null }; \
                 })() : null, \
                 reload: (function(){ \
                   var d = document.getElementById('dsname'); \
                   return { ds: d ? d.textContent : null, \
                            fed: window.__kmlensHostFed === true, \
                            feed: !!(window.__kmlensLastFeed && window.__kmlensLastFeed.t), \
                            log: window.__kmlensReloadLog || null }; })(), \
                 fold: (function(){ \
                   var rec = 'ERR'; try { rec = localStorage.getItem('kmlens_fold_v1'); } catch(e) {} \
                   return { closed: document.querySelectorAll('#tree .tnode.closed').length, \
                            docKey: window.__kmlensDocKey || null, \
                            rec: rec ? rec.slice(0, 220) : rec, \
                            log: window.__kmlensFoldLog || null }; })()})",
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

/// 截图：Web 可视区 → PNG（KMLENS_SHOT 模式专用），完成后直接退出进程。
fn take_screenshot(path: &Path) {
    let path = path.to_path_buf();
    with_webview(|wv| {
        wv.snapshot(
            webkit6::SnapshotRegion::Visible,
            webkit6::SnapshotOptions::NONE,
            None::<&gio::Cancellable>,
            move |res| match res {
                Ok(tex) => match tex.save_to_png(&path) {
                    Ok(()) => {
                        eprintln!("[kmlens] 截图已保存：{}", path.display());
                        std::process::exit(0);
                    }
                    Err(e) => {
                        eprintln!("[kmlens] PNG 写入失败：{e}");
                        std::process::exit(1);
                    }
                },
                Err(e) => {
                    eprintln!("[kmlens] 截图失败：{e}");
                    std::process::exit(1);
                }
            },
        );
    });
}

/// 应用内截图（桥 exportSnapshot）：先快照到临时文件（不触碰 DOM，弹窗/详情框保留），
/// 再弹保存对话框；确认后落盘并提示，取消则删除临时文件。
fn export_snapshot() {
    let ts = glib::DateTime::now_local()
        .and_then(|d| d.format("%Y%m%d-%H%M%S"))
        .map(|s| s.as_str().to_string())
        .unwrap_or_else(|_| format!("{}", glib::monotonic_time()));
    let tmp = std::env::temp_dir().join(format!("kmlens-shot-{ts}.png"));
    with_webview(|wv| {
        wv.snapshot(
            webkit6::SnapshotRegion::Visible,
            webkit6::SnapshotOptions::NONE,
            None::<&gio::Cancellable>,
            move |res| match res {
                Ok(tex) => match tex.save_to_png(&tmp) {
                    Ok(()) => show_save_dialog(&tmp, &ts),
                    Err(e) => toast(&format!("截圖失敗：{e}")),
                },
                Err(e) => toast(&format!("截圖失敗：{e}")),
            },
        );
    });
}

/// 截图保存对话框（默认 Pictures 目录、Kmlens-截圖-<时间>.png），完成后清理临时文件。
#[allow(deprecated)] // 同 show_open_dialog：FileChooserNative 是 portal 兼容最稳通道
fn show_save_dialog(tmp: &Path, ts: &str) {
    let native = gtk::FileChooserNative::new(
        Some("保存截圖"),
        None::<&gtk::Window>,
        gtk::FileChooserAction::Save,
        Some("保存"),
        Some("取消"),
    );
    let fname = format!("Kmlens-截圖-{ts}.png");
    native.set_current_name(fname.as_str());    if let Ok(home) = std::env::var("HOME") {
        let pictures = PathBuf::from(home).join("Pictures");
        if pictures.is_dir() {
            native.set_current_folder(Some(&gio::File::for_path(pictures)));
        }
    }
    let filter = gtk::FileFilter::new();
    filter.set_name(Some("PNG 图片"));
    filter.add_pattern("*.png");
    native.add_filter(&filter);
    let tmp = tmp.to_path_buf();
    native.connect_response(move |native, resp| {
        match resp {
            gtk::ResponseType::Accept => {
                if let Some(file) = native.file() {
                    if let Some(dest) = file.path() {
                        match std::fs::copy(&tmp, &dest) {
                            Ok(_) => {
                                eprintln!("[kmlens] 截圖已保存：{}", dest.display());
                                toast("截圖已保存");
                            }
                            Err(e) => toast(&format!("截圖保存失敗：{e}")),
                        }
                    }
                }
            }
            _ => eprintln!("[kmlens] 截圖已取消"),
        }
        let _ = std::fs::remove_file(&tmp);
    });
    native.show();
}

// ============ 消息桥处理 ============

#[derive(serde::Deserialize)]
struct HostMsg {
    m: String,
    #[serde(default)]
    msg: Option<String>,
    #[serde(default)]
    uri: Option<String>,
    #[serde(default)]
    on: Option<i32>,
    #[serde(default)]
    host: Option<String>,
    #[serde(default)]
    port: Option<String>,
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
        "toggleFullscreen" => toggle_fullscreen(),
        "toggleDecorated" => {
            let _ = with_window(|win| {
                let nd = !win.is_decorated();
                win.set_decorated(nd);
                let mut s = settings::load();
                s.decorated = nd;
                settings::save(&s);
                eprintln!("[kmlens] 无边框模式：{}", if nd { "关" } else { "开" });
            });
        }
        "setProxy" => {
            let mut s = settings::load();
            s.proxy_on = msg.on == Some(1);
            s.proxy_host = msg.host.unwrap_or_default();
            s.proxy_port = msg.port.and_then(|p| p.parse().ok()).unwrap_or(0);
            settings::save(&s);
            let _ = with_webview(|wv| {
                apply_proxy(wv, &s);
                ()
            });
        }
        "exportSnapshot" => export_snapshot(),
        "reload" => {
            // 🔄 重新載入：宿主有来源路径则重读磁盘（外部修改生效）；
            // 无路径（拖放/内置示例）回推内核缓存重挂载。内核侧已按 __kmlensHostFed 预判来源。
            let cur = CURRENT.get_or_init(|| Mutex::new(None)).lock().unwrap().clone();
            match cur {
                Some((p, name)) if p.exists() => {
                    eprintln!("[kmlens] 重新載入：{}（{name}）", p.display());
                    push_js("typeof STATUS === 'function' && STATUS('重新載入中…')".to_string());
                    open_path_main(&p, false);
                }
                Some((p, _)) => toast(&format!("檔案不存在：{}", p.display())),
                None => {
                    push_js("typeof __kmlensRemount === 'function' && __kmlensRemount()".to_string());
                }
            }
        }
        "copyText" => {
            if let Some(t) = msg.msg {
                if let Some(disp) = gtk::gdk::Display::default() {
                    disp.clipboard().set_text(&t);
                }
            }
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
    filter.set_name(Some("地图数据（KML/KMZ/GeoJSON/GPKG/GPX/CSV/WKT/shp/GML/TopoJSON/SQLite/MapInfo/TIFF/MBTiles/QGIS 工程）"));
    for pat in OPEN_PATTERNS {
        filter.add_pattern(pat);
    }
    native.add_filter(&filter);
    let all = gtk::FileFilter::new();
    all.set_name(Some("所有文件"));
    all.add_pattern("*");
    native.add_filter(&all);
    // 默认打开目录：上一次打开文件的所在目录（最近文件推导，跨会话持久）
    if let Some(dir) = recents::last_dir() {
        native.set_current_folder(Some(&gio::File::for_path(dir)));
    }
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
    // L2 栅格供给通道（与内核资产同一 scheme，避免多 scheme 注册）
    if uri.starts_with("kmlens://raster/") || uri.starts_with("kmlens://mbtiles/") {
        let rest = uri.trim_start_matches("kmlens://");
        match raster::serve(rest) {
            Some((data, mime)) => {
                let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from(&data));
                req.finish(&stream, data.len() as i64, Some(mime.as_str()));
            }
            None => {
                let mut err = glib::Error::new(gio::IOErrorEnum::NotFound, "栅格资源不存在");
                req.finish_error(&mut err);
            }
        }
        return;
    }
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

fn shim_js(recents_json_literal: &str, decorated: bool, proxy_json_literal: &str) -> String {
    format!(
        r#"(function() {{
  window.__kmlensRecents = {recents};
  window.__kmlensDecorated = {decorated};
  window.__kmlensProxy = {proxy};
  var send = function(o) {{
    try {{ window.webkit.messageHandlers.kmlensHost.postMessage(o); }} catch (e) {{}}
  }};
  window.KmlensHost = {{
    pickFile: function() {{ send({{m:'pickFile'}}); }},
    openExternalError: function(msg) {{ send({{m:'openExternalError', msg:String(msg == null ? '' : msg)}}); }},
    getRecents: function() {{ return window.__kmlensRecents; }},
    openRecent: function(uri) {{ send({{m:'openRecent', uri:String(uri)}}); }},
    clearRecents: function() {{ send({{m:'clearRecents'}}); }},
    toggleFullscreen: function() {{ send({{m:'toggleFullscreen'}}); }},
    toggleDecorated: function() {{ send({{m:'toggleDecorated'}}); }},
    setProxy: function(on, host, port) {{
      send({{m:'setProxy', on:on ? 1 : 0,
             host:String(host == null ? '' : host), port:String(port == null ? '' : port)}});
    }},
    getProxy: function() {{ return window.__kmlensProxy; }},
    getDecorated: function() {{ return window.__kmlensDecorated; }},
    exportSnapshot: function() {{ send({{m:'exportSnapshot'}}); }},
    reload: function() {{ send({{m:'reload'}}); }},
    copyText: function(t) {{ send({{m:'copyText', msg:String(t == null ? '' : t)}}); }}
  }};
}})();"#,
        recents = recents_json_literal,
        decorated = decorated,
        proxy = proxy_json_literal
    )
}
