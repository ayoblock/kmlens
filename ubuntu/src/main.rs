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

use gtk::gdk;
use gtk::gio;
use gtk::glib;
use gtk::prelude::*;
use std::path::{Path, PathBuf};
use std::cell::RefCell;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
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

// ============ R61：雙窗口註冊表 ============
// 每窗口一份內核運行態：JS 就緒隊列、當前文件路徑。橋消息帶來源窗口 id 路由，
// 視口同步（B2）以最近聚焦窗口（ACTIVE_WIN）為主從源。
struct WinEntry {
    id: u64,
    webview: glib::WeakRef<WebView>,
    path: Option<(PathBuf, String)>,
    ready: bool,
    pending: Vec<String>,
}

static WIN_SEQ: AtomicU64 = AtomicU64::new(0);
static ACTIVE_WIN: AtomicU64 = AtomicU64::new(0);
static SYNC_ON: AtomicBool = AtomicBool::new(false);
/// R62：分屏 pane B 的窗口 id（0 = 未分屏）。
static SPLIT_PANE: AtomicU64 = AtomicU64::new(0);
/// kmlens:// scheme 全局只注册一次（默认 WebContext 共享，重复注册覆盖告警）。
static SCHEME_REG: OnceLock<()> = OnceLock::new();

thread_local! {
    /// GTK 對象非 Send——窗口註冊表僅主線程訪問（glib 回調/timeout 均在主線程）。
    static WINS: RefCell<Vec<WinEntry>> = const { RefCell::new(Vec::new()) };
}

fn wins() -> &'static std::thread::LocalKey<RefCell<Vec<WinEntry>>> {
    &WINS
}

/// 目標窗口 id：聚焦窗口優先，退化取註冊表首窗（單窗場景恆等）。
fn active_win_id() -> u64 {
    let id = ACTIVE_WIN.load(Ordering::SeqCst);
    if id != 0 {
        return id;
    }
    wins().with(|ws| ws.borrow().first().map(|w| w.id).unwrap_or(0))
}

/// 按窗口 id 反查該窗當前文件路徑。
fn current_of(id: u64) -> Option<(PathBuf, String)> {
    wins().with(|ws| ws.borrow().iter().find(|w| w.id == id).and_then(|w| w.path.clone()))
}

/// 記錄窗口當前文件（原 CURRENT 單例 per-window 化）。
fn record_current(id: u64, path: &str, name: &str) {
    if path.is_empty() {
        return;
    }
    wins().with(|ws| {
        if let Some(w) = ws.borrow_mut().iter_mut().find(|w| w.id == id) {
            w.path = Some((PathBuf::from(path), name.to_string()));
        }
    });
}

fn main() -> glib::ExitCode {
    /* R72：WebKitGTK 2.52 DMABUF 渲染器 canvas 纹理失效缺陷——拖动底图后 preferCanvas
       要素在屏幕上消失（应用自带快照通道渲染正常、JS DOM/canvas 像素层健康，R71 LBLPAN
       探针实证），属 R31b「Shift 上拖黑屏」同族合成缺陷。禁用 DMABUF 渲染器回退共享内存
       路径（保留硬件合成，瓦片滚动性能基本不受影响）；KMLENS_KEEP_DMABUF=1 可保留排查。 */
    if std::env::var_os("KMLENS_KEEP_DMABUF").is_none() {
        std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");
    }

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

    app.connect_activate(|app| {
        let first = make_window(app);
        // R82 DECKEY 探针：宿主侧 Ctrl+Alt+B 路径（toggle_decorated）切换 + 落盘 + 镜像回推。
        // 键盘事件无法程序化注入，直接调同函数作代理：4s 翻转、5.5s 校验三态。
        if std::env::var("KMLENS_DECKEY").as_deref() == Ok("1") {
            glib::timeout_add_local(std::time::Duration::from_millis(4000), move || {
                toggle_decorated();
                glib::ControlFlow::Break
            });
            glib::timeout_add_local(std::time::Duration::from_millis(5500), move || {
                let saved = settings::load().decorated;
                let wst = with_window_win(first, |win| win.is_decorated());
                with_webview_win(first, |wv| {
                    wv.evaluate_javascript("String(window.__kmlensDecorated)", None, None,
                        None::<&gio::Cancellable>, move |res| {
                            if let Ok(v) = res {
                                eprintln!("[kmlens][probe] deckey: win_decorated={:?} settings.decorated={} mirror={}",
                                    wst, saved, v.to_string());
                            }
                        });
                });
                glib::ControlFlow::Break
            });
        }
        // R62/SPLIT 探针：单窗口分屏 + KMLENS_DROP/DROP2 各喂一 pane，驗證分屏路由與視口同步
        if std::env::var("KMLENS_DUAL").as_deref() == Ok("1")
            && std::env::var("KMLENS_SPLIT").as_deref() == Ok("1")
        {
            let pane_b = make_pane(app, first, false);
            if let Some(pb) = pane_b {
                if let Ok(p) = std::env::var("KMLENS_DROP2") {
                    if !p.is_empty() {
                        let path = PathBuf::from(&p);
                        if path.is_file() {
                            open_path_to(pb, &path, false);
                        }
                    }
                }
            }
            eprintln!("[kmlens] SPLIT 探针：pane {first}+{pane_b:?}");
            // 修復驗證①：openRecent 來源窗路由——主屏(openRecent) 餵 KMLENS_RECENT_FILE，
            // 断言 pane A docKey=recent 文件名、pane B 保持 DROP2 文件名
            if let Ok(p) = std::env::var("KMLENS_RECENT_FILE") {
                if !p.is_empty() {
                    push_js_to(first, format!("\
                        (function w(){{ \
                          if (typeof KmlensHost === 'undefined' || !KmlensHost.openRecent) {{ return setTimeout(w, 100); }} \
                          setTimeout(function(){{ KmlensHost.openRecent('{p}'); }}, 900); \
                        }})();"));
                }
            }
            // 修復驗證②③：pane B 側欄 ☰ 可展開（寫 localStorage 供 probe 讀）+ 反向同步
            // （pane B setView 獨特視角 → moveend → 宿主中繼 → pane A 跟隨）
            if let Some(pb) = pane_b {
                push_js_to(pb, "\
                    (function w(){ \
                      if (!(typeof map !== 'undefined' && map && document.getElementById('side'))) { return setTimeout(w, 100); } \
                      var s = document.getElementById('side'); \
                      toggleSide(true); \
                      var ok = !s.classList.contains('hide') && getComputedStyle(s).display !== 'none'; \
                      try { localStorage.setItem('__kmlensSplitSide', ok ? '1' : '0'); } catch(e) {} \
                      (function v(){ \
                        if (!window.__kmlensSync) { return setTimeout(v, 100); } \
                        setTimeout(function(){ map.setView([31.234, 121.456], 9, {animate:false}); }, 5000); \
                      })(); \
                    })();".to_string());
            }
            // 修復驗證④：退出分屏（KMLENS_EXIT_SPLIT=1 時 3s 後主屏點「退出分屏」）
            if std::env::var("KMLENS_EXIT_SPLIT").as_deref() == Ok("1") {
                push_js_to(first, "\
                    (function w(){ \
                      if (typeof KmlensHost === 'undefined' || !KmlensHost.exitSplit) { return setTimeout(w, 100); } \
                      setTimeout(function(){ KmlensHost.exitSplit(); window.__kmlensExitFired = true; }, 3000); \
                    })();".to_string());
            }
            // 同步鏈路：pane A 開同步 → fire moveend → 中繼到 pane B
            push_js_to(first, "\
                window.__kmlensDualLog = []; \
                (function w(){ \
                  if (!(typeof map !== 'undefined' && map && window.KmlensHost && KmlensHost.syncSet)) { return setTimeout(w, 120); } \
                  setTimeout(function(){ \
                    try { \
                      KmlensHost.syncSet(true); \
                      setTimeout(function(){ \
                        map.fire('moveend'); \
                        window.__kmlensDualReady = true; \
                      }, 600); \
                    } catch(e) { window.__kmlensDualLog.push('err:' + e); window.__kmlensDualReady = true; } \
                  }, 400); \
                })();".to_string());
        } else if std::env::var("KMLENS_DUAL").as_deref() == Ok("1") {
            let second = make_window(app);
            if let Ok(p) = std::env::var("KMLENS_DROP2") {
                if !p.is_empty() {
                    let pb = PathBuf::from(&p);
                    if pb.is_file() {
                        open_path_to(second, &pb, false);
                    }
                }
            }
            eprintln!("[kmlens] DUAL 探针：窗口 {first}+{second}");
            // 同步鏈路：第二窗（後 present=聚焦=主從源）開同步 → 500ms 後 fire moveend
            // → 宿主中繼 setView 到第一窗 → probe 讀兩窗 sync 視角對齊
            push_js_to(second, "\
                window.__kmlensDualLog = []; \
                (function w(){ \
                  if (!(typeof map !== 'undefined' && map && window.KmlensHost && KmlensHost.syncSet)) { return setTimeout(w, 120); } \
                  setTimeout(function(){ \
                    try { \
                      KmlensHost.syncSet(true); \
                      setTimeout(function(){ \
                        map.fire('moveend'); \
                        window.__kmlensDualReady = true; \
                      }, 600); \
                    } catch(e) { window.__kmlensDualLog.push('err:' + e); window.__kmlensDualReady = true; } \
                  }, 400); \
                })();".to_string());
        }
    });
    // R61：二次啟動遠程激活——聚焦窗無文件併入；已有文件則開新窗口（雙窗口對比入口 1）
    app.connect_open(|app, files, _hint| {
        app.activate();
        // R62：分屏态下喂最近聚焦的 pane（不开新窗口）
        let target = if SPLIT_PANE.load(Ordering::SeqCst) != 0 {
            active_win_id()
        } else if current_of(active_win_id()).is_none() {
            active_win_id()
        } else {
            make_window(app)
        };
        for f in files {
            if let Some(p) = f.path() {
                open_path_to(target, &p, true);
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

/// R61：創建一個主窗口（原 build_ui per-window 化），返回窗口 id。
/// 每窗口獨立 webview/UCM/橋閉包/探針 UserScript；文件投喂按 id 路由。
/// R62：构建一块地图视图（webview + 桥 + shim + 拖放 + 页面加载），
/// make_window 与 make_pane 共用。pane_b=true 加载 ?pane=b（内核 40a 收纳 chrome）。
fn make_view(_app: &gtk::Application, win_id: u64, pane_b: bool) -> WebView {
    let app_settings = settings::load();
    let webview = WebView::new();
    if let Ok(rgba) = gtk::gdk::RGBA::parse(BG_COLOR) {
        webview.set_background_color(&rgba);
    }
    apply_proxy(&webview, &app_settings);

    // 自定义 scheme：kmlens://app/<相对路径> → 内核资产（全局一次，共享 context）
    let ctx = webview
        .web_context()
        .expect("WebView 未关联 WebContext");
    if SCHEME_REG.set(()).is_ok() {
        ctx.register_uri_scheme("kmlens", |req| serve_asset(req));
    }

    // 消息桥：内核 postMessage → 宿主（閉包捕獲 win_id，路由到來源窗口）
    let ucm = webview
        .user_content_manager()
        .expect("WebView 未关联 UserContentManager");
    let _ = ucm.register_script_message_handler("kmlensHost", None::<&str>);
    ucm.connect_script_message_received(Some("kmlensHost"), move |_, value| {
        handle_host_message(value, win_id)
    });

    // KmlensHost shim（DocumentStart 注入，getRecents 同步读 __kmlensRecents）
    let shim = shim_js(
        &codec::json_quote(&recents::kernel_json()),
        app_settings.decorated,
        &settings::proxy_json_literal(&app_settings),
        &settings::sv_json_literal(&app_settings),
    );
    let script = webkit6::UserScript::new(
        &shim,
        UserContentInjectedFrames::AllFrames,
        UserScriptInjectionTime::Start,
        &[],
        &[],
    );
    ucm.add_script(&script);

    // R43：拖放打开——WebView 上挂 DropTarget（text/uri-list）。WebKit 内建 drop 目标
    // （拖 uri-list 会导航到 file://）与本目标竞争同一控件：本目标用 CAPTURE 阶段先于
    // WebKit 的 BUBBLE 阶段拿到 drop，接受文件后返回 true 阻断；非文件（纯文本等）返回
    // false 交回 WebKit 正常处理。GDK 内建反序列化器支持 text/uri-list → GdkFileList。
    let drop_formats = gdk::ContentFormatsBuilder::new()
        .add_type(gdk::FileList::static_type())
        .add_type(glib::Type::STRING)
        .add_mime_type("text/uri-list")
        .add_mime_type("text/plain;charset=utf-8")
        .build();
    // formats 為 construct-only 屬性（gtk4-rs 無 set_formats），用 builder 建構：
    // GdkFileList（GDK 內建 text/uri-list 反序列化目標）+ STRING 兜底 + 兩種 MIME。
    let drop = gtk::DropTarget::builder()
        .formats(&drop_formats)
        .actions(gdk::DragAction::COPY)
        .build();
    drop.set_propagation_phase(gtk::PropagationPhase::Capture);
    drop.connect_drop(move |_, value, _, _| {
        // 首选 GdkFileList（文件管理器拖放的 text/uri-list 会反序列化为此类型）；
        // 纯文本拖放（部分应用只提供 text/plain）兜底手工解析 uri-list。
        let paths = if let Ok(fl) = value.get::<gdk::FileList>() {
            fl.files().iter().filter_map(|f| f.path()).collect::<Vec<_>>()
        } else if let Ok(s) = value.get::<String>() {
            parse_uri_list(&s)
        } else {
            Vec::new()
        };
        let accepted = !paths.is_empty();
        if accepted {
            eprintln!("[kmlens] 拖放 {} 个文件", paths.len());
            for p in paths {
                open_path_to(win_id, &p, true);
            }
        }
        accepted
    });
    webview.add_controller(drop);

    // R43：内核 JS 控制台转发（探针/排查用——mount 中途异常不会体现在内核状态里，
    // FIT 假阴性 built:0 的定位依赖这里；DocumentStart 注入错误陷阱，正式运行不注入）
    if std::env::var("KMLENS_PROBE").is_ok() {
        let errtrap = webkit6::UserScript::new(
            "window.__kmlensErrs=[];\
             window.addEventListener('error',function(e){\
               try{window.__kmlensErrs.push((e.message||'error')+':'+(e.lineno||0))}catch(_){}}\
             );\
             window.addEventListener('unhandledrejection',function(e){\
               try{window.__kmlensErrs.push('rej:'+(e.reason&&e.reason.message||e.reason))}catch(_){}}\
             );\
             window.__kmlensTrace=[];\
             (function w(){ \
               if (typeof mount !== 'function' || typeof __onKmlensFile !== 'function'){ return setTimeout(w, 5); } \
               var om = mount, of = __onKmlensFile, ob = null, oa = null, obf = null; \
               try { ob = buildCheckedFolders; } catch(_){} \
               try { oa = applyTime; } catch(_){} \
               try { obf = buildFeature; } catch(_){} \
               mount = function(p){ try{window.__kmlensTrace.push('mount:'+p.feats.length)}catch(_){} return om(p); }; \
               __onKmlensFile = function(n,x){ try{window.__kmlensTrace.push('feed:'+n)}catch(_){} return of(n,x); }; \
               if (ob) { buildCheckedFolders = function(){ try{var sh=feats?feats.map(function(f){return f.shown?1:0}).join(''):'';var ck=nodes?nodes.filter(function(n){return n.parent}).map(function(n){return n.checked?1:0}).join(''):'';window.__kmlensTrace.push('bcf:sh:'+sh+':ck:'+ck+':y:'+year)}catch(_){} return ob(); }; } \
               if (oa) { applyTime = function(y){ var r = oa(y); try{window.__kmlensTrace.push('at:'+y+':sh:'+(feats?feats.map(function(f){return f.shown?1:0}).join(''):''))}catch(_){} return r; }; } \
               if (obf) { buildFeature = function(f){ var r; try{ var nf = (f.pendingEl && f.pendingEl.children) ? f.pendingEl.children.length : -1; window.__kmlensTrace.push('bf:'+f.name+':kids:'+nf+':sh:'+f.shown+':ck:'+f.folder.checked); }catch(_){} r = obf(f); try{ window.__kmlensTrace.push('bfR:'+(r?'fg':'null')); }catch(_){} return r; }; } \
             })();",
            UserContentInjectedFrames::AllFrames,
            UserScriptInjectionTime::Start,
            &[],
            &[],
        );
        ucm.add_script(&errtrap);
    }

    webview.connect_load_changed(move |_, ev| {
        if ev == LoadEvent::Finished {
            flush_pending(win_id);
        }
    });

    webview.load_uri(if pane_b {
        "kmlens://app/index.html?pane=b"
    } else {
        KERNEL_ENTRY
    });
    webview
}

/// R61：创建一个主窗口（窗口壳 + 焦点 + F11 + 注册 + 探针段），返回窗口 id。
/// 视图构建共用 make_view；每窗口独立 UCM/桥闭包/探针 UserScript；文件投喂按 id 路由。
fn make_window(app: &gtk::Application) -> u64 {
    let win_id = WIN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    let app_settings = settings::load();
    let webview = make_view(app, win_id, false);

    // R64 fix：窗口註冊提前——原在 make_window 尾部，导致其間所有push_js（KMLENS_SEARCH/BEAR/EDIT…
    // 探針）因 active_win_id()=0 被丟棄（R61 註冊表重構時的假陰性根源）
    let weak = glib::WeakRef::new();
    weak.set(Some(&webview));
    wins().with(|ws| {
        ws.borrow_mut().push(WinEntry {
            id: win_id,
            webview: weak,
            path: None,
            ready: false,
            pending: Vec::new(),
        });
    });

    // KMLENS_DROP=<文件绝对路径>：R43 拖放链路验证——GTK 无法程序化合成真实 DnD 事件，
    // 此探针直接调拖放共用入口 open_dropped_paths（与真实拖放同一函数），验证
    // open_path_main → deliver（含侧车注入）全链路；配 KMLENS_PROBE=1 读数。
    if let Ok(p) = std::env::var("KMLENS_DROP") {
        if !p.is_empty() {
            let pb = PathBuf::from(&p);
            if pb.is_file() {
                eprintln!("[kmlens] KMLENS_DROP 拖放链路探针：{p}");
                open_path_to(win_id, &pb, true);
            } else {
                eprintln!("[kmlens] KMLENS_DROP 文件不存在：{p}");
            }
        }
    }

    // KMLENS_QGIS=<qgz/qgs 绝对路径>：R44 工程链路探针——convert::load_file QGIS 分支
    // → Product::Multi → deliver_multi 合并挂载全链路（跨目录层解析/层序/可见性）
    if let Ok(p) = std::env::var("KMLENS_QGIS") {
        if !p.is_empty() {
            let pb = PathBuf::from(&p);
            if pb.is_file() {
                eprintln!("[kmlens] KMLENS_QGIS 工程链路探针：{p}");
                std::thread::spawn(move || {
                    let res = convert::load_file(&pb);
                    glib::MainContext::default().invoke(move || match res {
                        Ok(product) => deliver_product(product, false, win_id),
                        Err(e) => eprintln!("[kmlens] KMLENS_QGIS 失败：{e}"),
                    });
                });
            } else {
                eprintln!("[kmlens] KMLENS_QGIS 文件不存在：{p}");
            }
        }
    }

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

    // KMLENS_GEOMF=1：R46→R70 類型過濾探针——混合 fixture（2點/2線/2面）平鋪按鈕鏈路
    // s0→逐個點擊隱藏（面→線→點，斷言 off 計數）→全顯一鍵恢復；需配 KMLENS_DROP 喂 fixture。
    if std::env::var("KMLENS_GEOMF").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensGeomLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 6 && typeof geomFilter !== 'undefined')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                function snap(tag){ \
                  var c = {polygon:0,line:0,point:0,other:0}, s = {polygon:0,line:0,point:0,other:0}; \
                  feats.forEach(function(f){ var k = geomFilter[f.kind] !== undefined ? f.kind : 'other'; \
                    c[k]++; if (f.shown) s[k]++; }); \
                  var built = 0; feats.forEach(function(f){ if (f.fg) built++; }); \
                  var bs = document.getElementById('gfpoly'), bl = document.getElementById('gfline'), bt = document.getElementById('gfpt'); \
                  window.__kmlensGeomLog.push(tag + ':p' + s.polygon + '/' + c.polygon + ':l' + s.line + '/' + c.line + ':t' + s.point + '/' + c.point + ':b' + built + ':off' + GFK.filter(function(x){ return !geomFilter[x[1]]; }).length); \
                } \
                try { \
                  var cp = document.getElementById('gfpoly'), cl = document.getElementById('gfline'), ct = document.getElementById('gfpt'), \
                      fall = document.getElementById('gfall'); \
                  if (!cp || !cl || !ct || !fall) { window.__kmlensGeomLog.push('nobtn'); window.__kmlensGeomReady = true; return; } \
                  snap('s0'); \
                  cp.click(); snap('hideP'); \
                  cl.click(); snap('hidePL'); \
                  ct.click(); snap('hidePLT'); \
                  fall.click(); snap('restore'); \
                  window.__kmlensGeomReady = true; \
                } catch(e) { window.__kmlensGeomLog.push('err:' + e); window.__kmlensGeomReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_ALLRANGE=1：R67 41 節「資料全距無視時標全顯」探针——
    // s0（初始維持時間過濾，1-2 拍板）→ 點 presetdata 全顯（bypass=true 高亮 on）→
    // 拖動滑桿（noUi.set 直調=用戶 update 路徑）退出全顯並取消高亮（2-1 拍板）→
    // 再點恢復全顯。四步鏈路讀 shown/timeBypass/on/year/STATUS。
    if std::env::var("KMLENS_ALLRANGE").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensAllLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 5 && typeof hasTime !== 'undefined' && hasTime && typeof domain !== 'undefined')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensAllLog; \
                function snap(tag){ \
                  var shown = 0, built = 0; \
                  feats.forEach(function(f){ if (f.shown) shown++; if (f.fg) built++; }); \
                  var pd = document.getElementById('presetdata'); \
                  log.push(tag + ':s' + shown + '/' + feats.length + ':b' + built \
                    + ':bp' + (typeof timeBypass !== 'undefined' ? timeBypass : 'NA') \
                    + ':on' + (pd ? (pd.classList.contains('on') ? 1 : 0) : 'NA') \
                    + ':y' + (typeof year !== 'undefined' ? year : 'NA') \
                    + ':st' + (document.getElementById('count') ? document.getElementById('count').textContent.slice(0, 64) : '-')); \
                } \
                try { \
                  var pd = document.getElementById('presetdata'); \
                  if (!pd) { log.push('nobtn'); window.__kmlensAllReady = true; return; } \
                  snap('s0'); \
                  pd.click(); snap('all'); \
                  var sl = document.getElementById('slider'); \
                  if (sl && sl.noUiSlider) { sl.noUiSlider.set(domain.min); log.push('drag:noUi'); } \
                  else if (sl && sl._native) { sl._native.value = domain.min; sl._native.dispatchEvent(new Event('input')); log.push('drag:native'); } \
                  else log.push('drag:none'); \
                  snap('afterDrag'); \
                  pd.click(); snap('all2'); \
                  window.__kmlensAllReady = true; \
                } catch(e) { log.push('err:' + e); window.__kmlensAllReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_LBSYNC=1：R71 44 節「視口內標籤上限」探针——需配 KMLENS_DROP 喂千級 fixture（Ming zip）。
    // 鏈路：開標題（收斂 ≤LABEL_MAX）→ pan（moveend 重同步）→ 篩選掉全部點（tips→0）→ 全顯恢復（≤LIMIT）。
    if std::env::var("KMLENS_LBSYNC").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensLblLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 500 && document.getElementById('lblbtn'))) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensLblLog; \
                function snap(tag){ \
                  var tips = document.querySelectorAll('.kmlbl'); var vis = 0; \
                  for (var i=0;i<tips.length;i++){ var r = tips[i].getBoundingClientRect(); \
                    if (r.width>0 && r.height>0 && r.bottom>0 && r.right>0 && r.top<window.innerHeight && r.left<window.innerWidth) vis++; } \
                  log.push(tag + ':tips' + tips.length + ':vis' + vis + ':cap' + (typeof LABEL_MAX !== 'undefined' ? LABEL_MAX : 'NA') \
                    + ':ls' + (function(){ try { return localStorage.getItem('kmlens_label_v1'); } catch(e) { return 'E'; } })()); \
                } \
                try { \
                  var lb = document.getElementById('lblbtn'); \
                  if (!(typeof labelOn !== 'undefined' && labelOn)) lb.click(); \
                  snap('t0-on'); \
                  map.panBy([350,250],{animate:false}); \
                  setTimeout(function(){ snap('t1-pan'); \
                    var fp = document.getElementById('gfpt'); if (fp) fp.click(); \
                    setTimeout(function(){ snap('t2-hidePt'); \
                      var fall = document.getElementById('gfall'); if (fall) fall.click(); \
                      setTimeout(function(){ snap('t3-restore'); window.__kmlensLblReady = true; }, 700); }, 500); }, 600); \
                } catch(e) { log.push('err:' + e); window.__kmlensLblReady = true; } \
              }, 700); \
            })();".to_string());
    }

    // KMLENS_LABEL=1：R69 42 節「要素常顯名稱標籤」探针——需配 KMLENS_DROP 喂 fixture。
    // s0（殘留態歸零→off/tips0）→ 開（on/tips>0/off class 消失）→ 關（0）→ 再開（>0）。四步鏈路。
    if std::env::var("KMLENS_LABEL").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensLblLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 6 && document.getElementById('lblbtn'))) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensLblLog; \
                function snap(tag){ \
                  var built = 0; feats.forEach(function(f){ if (f.fg) built++; }); \
                  var lb = document.getElementById('lblbtn'); \
                  log.push(tag + ':on' + (typeof labelOn !== 'undefined' ? (labelOn ? 1 : 0) : 'NA') \
                    + ':tips' + document.querySelectorAll('.kmlbl').length \
                    + ':b' + built + ':cls' + (lb.classList.contains('off') ? 1 : 0) \
                    + ':ls' + (function(){ try { return localStorage.getItem('kmlens_label_v1'); } catch(e) { return 'E'; } })()); \
                } \
                try { \
                  var lb = document.getElementById('lblbtn'); \
                  if (typeof labelOn !== 'undefined' && labelOn) lb.click();   /* 殘留態歸零 */ \
                  /* 坑（R69 實證）：Leaflet DivOverlay.onRemove 走 _fadeAnimated 分支時 DOM 延遲 200ms 移除 */ \
                  /* （源碼 setTimeout(...,200)），同步 snap 必多計——四步鏈路每步異步等 350ms 再讀數 */ \
                  function step(fn){ setTimeout(fn, 350); } \
                  step(function(){ snap('s0'); lb.click(); \
                    step(function(){ snap('all'); lb.click(); \
                      step(function(){ snap('off2'); lb.click(); \
                        step(function(){ snap('all2'); window.__kmlensLblReady = true; }); }); }); }); \
                } catch(e) { log.push('err:' + e); window.__kmlensLblReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_SV=1：R80 45 節「街景服務」探针——樁模式零真實網絡（mapillary/fetch 樁；Google 免 Key 為真 iframe，
    // 斷言 src 屬性字符串而非網絡載入）。鏈路：s0 右鍵菜單兩行註冊（橋門控）
    // → s1 Google 入口開面板（tab 序 google 優先 + iframe src 含 maps/embed?pb + credit 提示在位）
    // → s2 切 Mapillary tab（stub fetch 命中最近影像）→ s3 關閉/重開（mly 入口 tab 序）
    // → s4 無 Token 降級（Mapillary 入口彈 Key 彈框）。
    if std::env::var("KMLENS_SV").as_deref() == Ok("1") || std::env::var("KMLENS_SV").as_deref() == Ok("2") {
        // KMLENS_SV=2：視覺驗證模式（配 KMLENS_SHOT）——只開 Google tab 到 s1b 即保持彈窗開啟
        if std::env::var("KMLENS_SV").as_deref() == Ok("2") {
            push_js("window.__kmlensSvKeep = true;".to_string());
        }
        push_js("\
            window.__kmlensSvLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 5 && typeof openStreetView === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensSvLog; \
                function gv(id){ return document.getElementById(id); } \
                function step(fn, ms){ setTimeout(fn, ms || 420); } \
                try { \
                  /* s0：右鍵菜單街景兩行（桌面橋門控存在） */ \
                  openCoordMenu(22.5469, 114.0546, 120, 120); \
                  var rows = coordMenu ? Array.prototype.map.call(coordMenu.querySelectorAll('button'), function(b){ return b.textContent; }) : []; \
                  log.push('s0:menu' + (coordMenu ? 1 : 0) + ':rows' + rows.length \
                    + ':gmly' + (rows.indexOf('Mapillary 街景') > -1 ? 1 : 0) \
                    + ':gg' + (rows.indexOf('Google 街景') > -1 ? 1 : 0)); \
                  if (coordMenu) closeCoordMenu(); \
                  step(function(){ \
                    /* 樁：Token + mapillary Viewer + graph fetch（鍵值全假；Google 免 Key 真 iframe 無需樁） */ \
                    window.__kmlensSvKeys = { mapillary: 'TESTTOK' }; \
                    try { window.__kmlensSvLsBak = localStorage.getItem('kmlens_svkeys'); } catch(e){} \
                    try { localStorage.setItem('kmlens_svkeys', JSON.stringify(window.__kmlensSvKeys)); } catch(e){} \
                    window.mapillary = { Viewer: function(opts){ \
                      window.__kmlensSvMly = { imageId: opts.imageId || null, token: !!opts.accessToken }; \
                      this.remove = function(){}; this.on = function(){}; } }; \
                    var realFetch = window.fetch; \
                    window.fetch = function(url){ \
                      if (String(url).indexOf('graph.mapillary.com') > -1) { \
                        return Promise.resolve({ json: function(){ return Promise.resolve({ data: [ \
                          { id: 'mlyimg1', computed_geometry: { coordinates: [114.0501, 22.5401] } }, \
                          { id: 'mlyimg2', computed_geometry: { coordinates: [114.0701, 22.5601] } } ] }); } }); } \
                      return realFetch.apply(this, arguments); }; \
                    window.__kmlensSvFetchRestore = function(){ window.fetch = realFetch; }; \
                    /* s1：Google 入口開面板——tab 序 google 優先 + 免 Key iframe 直建 */ \
                    openStreetView(22.5469, 114.0546, 'google'); \
                    var mk = gv('svmask'); \
                    var tg = gv('svtab-google'); \
                    var gf = gv('svcontent') ? gv('svcontent').querySelector('iframe') : null; \
                    log.push('s1:mask' + (mk && !mk.hidden ? 1 : 0) + ':tabs' + (gv('svtabs') ? gv('svtabs').children.length : -1) \
                      + ':gfirst' + (gv('svtabs') && gv('svtabs').children[0] === tg ? 1 : 0) \
                      + ':ifr' + (gf ? (String(gf.src).indexOf('google.com/maps/embed?origin=mfe&pb=!3m1!1sen!5m1!1sen!6m6!1m5!2m2!1d22.546900!2d114.054600!4f-0!5f1') > -1 ? 2 : 1) : 0) \
                      + ':credit' + (function(){ var cr = gv('svcredit'); return cr && !cr.hidden ? 1 : 0; })()); \
                    /* s1b：跳轉網頁版按鈕——樁 openExternal 攔截 URL（不真開瀏覽器），驗 pano 坐標拼接 */ \
                    var jb = gv('svjump'); \
                    if (window.KmlensHost) KmlensHost.openExternal = function(u){ window.__kmlensSvJump = u; }; \
                    if (jb) jb.click(); \
                    log.push('s1b:jump' + (String(window.__kmlensSvJump || '').indexOf('google.com/maps/@?api=1&map_action=pano&viewpoint=22.546900,114.054600') > -1 ? 2 : (jb ? 1 : 0))); \
                    if (window.__kmlensSvKeep) { window.__kmlensSvReady = true; return; } \
                    /* s2：切 Mapillary tab（stub fetch 命中最近影像 mlyimg1） */ \
                    var tm = gv('svtab-mly'); if (tm) tm.click(); \
                    step(function(){ \
                      var mo = window.__kmlensSvMly || {}; \
                      var er = gv('sverr'); \
                      log.push('s2:mly' + (mo.imageId || 'NA') + ':token' + (mo.token ? 1 : 0) \
                        + ':err' + (er && !er.hidden ? er.textContent.slice(0, 40) : 'none')); \
                      /* s3：關閉 → mly 入口重開（tab 序 mly 優先） */ \
                      var sx = gv('svx'); if (sx) sx.click(); \
                      step(function(){ \
                        var closed = mk ? mk.hidden : 'nomask'; \
                        openStreetView(22.5469, 114.0546, 'mly'); \
                        step(function(){ \
                          var reopened = mk ? !mk.hidden : false; \
                          var mfirst = (gv('svtabs') && gv('svtabs').children[0] && gv('svtabs').children[0].id === 'svtab-mly') ? 1 : 0; \
                          /* s4：無 Token 降級——清鍵後 mly 入口應彈 Key 設置彈框 */ \
                          window.__kmlensSvKeys = { mapillary: '' }; \
                          try { localStorage.removeItem('kmlens_svkeys'); } catch(e){} \
                          if (typeof svClose === 'function') svClose(); \
                          openStreetView(22.5469, 114.0546, 'mly'); \
                          step(function(){ \
                            var km = gv('svkeymask'); \
                            log.push('s3:close' + closed + ':reopen' + (reopened ? 1 : 0) + ':mfirst' + mfirst \
                              + ':nokey' + (km && !km.hidden ? 1 : 0)); \
                            if (window.__kmlensSvFetchRestore) window.__kmlensSvFetchRestore(); \
                            try { if (window.__kmlensSvLsBak === null) localStorage.removeItem('kmlens_svkeys'); else localStorage.setItem('kmlens_svkeys', window.__kmlensSvLsBak); } catch(e){} \
                            try { delete window.mapillary; } catch(e){} \
                            window.__kmlensSvReady = true; \
                          }, 450); \
                        }, 450); \
                      }, 500); \
                    }, 450); \
                  }, 400); \
                } catch(e) { log.push('err:' + e); window.__kmlensSvReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_WX=1：R87 47 節「氣溫」探針——樁 fetch 零真實網絡（Open-Meteo 樁）。
    // 鏈路：s0 右鍵菜單「查看氣溫」行註冊（橋門控）→ s1 彈框打開 + fetch URL 含 current/daily/3 天 + 卡片/署名
    // → s2 跳轉官網 URL 帶坐標 → s3 關閉彈框。
    if std::env::var("KMLENS_WX").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensWxLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length >= 5 && typeof wxOpen === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensWxLog; \
                function gv(id){ return document.getElementById(id); } \
                try { \
                  /* s0：右鍵菜單氣溫行（桌面橋門控存在） */ \
                  openCoordMenu(22.5469, 114.0546, 120, 120); \
                  var rows = coordMenu ? Array.prototype.map.call(coordMenu.querySelectorAll('button'), function(b){ return b.textContent; }) : []; \
                  log.push('s0:menu' + (coordMenu ? 1 : 0) + ':wx' + (rows.indexOf('查看氣溫') > -1 ? 1 : 0) + ':rows' + rows.length); \
                  /* R90：菜單順序——新增標註 < 查看氣溫 < Mapillary 街景 */ \
                  log.push('s0:ord' + (rows.indexOf('新增標註') > -1 && rows.indexOf('新增標註') < rows.indexOf('查看氣溫') && rows.indexOf('查看氣溫') < rows.indexOf('Mapillary 街景') ? 1 : 0)); \
                  /* R88：綁定斷言——IIFE 是否執行（touchCoordMenu 若拋錯會中斷氣溫綁定） */ \
                  var wxb = gv('wxjump'), xxb = gv('wxx'); \
                  log.push('s0:bind' + (wxb && typeof wxb.onclick === 'function' && xxb && typeof xxb.onclick === 'function' ? 1 : 0)); \
                  /* R91：Android 類門控——桌面 UA 不含 Android，html.kmlens-and 須缺席（防桌面被誤染） */ \
                  log.push('s0:and' + (document.documentElement.classList.contains('kmlens-and') ? 1 : 0)); \
                  if (coordMenu) closeCoordMenu(); \
                  /* 樁：Open-Meteo fetch + openExternal（零真實網絡） */ \
                  var realFetch = window.fetch; \
                  window.__kmlensWxUrl = null; \
                  window.fetch = function(url){ \
                    window.__kmlensWxUrl = String(url); \
                    return Promise.resolve({ ok: true, json: function(){ return Promise.resolve({ \
                      current: { temperature_2m: 26.4, apparent_temperature: 28.1, relative_humidity_2m: 71, \
                                 weather_code: 3, wind_speed_10m: 12.3, time: '2026-12-19T00:15' }, \
                      daily: { time: ['2026-12-19','2026-12-20','2026-12-21'], weather_code: [3,61,0], \
                               temperature_2m_max: [28,24,29], temperature_2m_min: [19,18,20] } \
                    }); } }); \
                  }; \
                  var wxRealOE = window.KmlensHost ? window.KmlensHost.openExternal : null; \
                  if (window.KmlensHost) KmlensHost.openExternal = function(u){ \
                    window.__kmlensWxJump = u; \
                    if (wxRealOE) { try { wxRealOE(u); } catch(e){ window.__kmlensWxJumpErr = String(e); } } \
                  }; \
                  /* s1：氣溫彈框——fetch URL/3 天卡片/署名/當前溫度 */ \
                  wxOpen(22.5469, 114.0546); \
                  setTimeout(function(){ \
                    var mk = gv('wxmask'); \
                    var url = String(window.__kmlensWxUrl || ''); \
                    log.push('s1:mask' + (mk && !mk.hidden ? 1 : 0) \
                      + ':url' + (url.indexOf('api.open-meteo.com/v1/forecast') > -1 \
                          && url.indexOf('forecast_days=3') > -1 \
                          && url.indexOf('daily=weather_code,temperature_2m_max,temperature_2m_min') > -1 ? 2 : 1) \
                      + ':days' + (gv('wxdays') ? gv('wxdays').children.length : -1) \
                      + ':ico' + (gv('wxdays') && gv('wxdays').querySelector('.wxico') ? 1 : 0) \
                      + ':now' + (gv('wxnow') ? gv('wxnow').textContent.slice(0, 12) : 'NA') \
                      + ':credit' + (gv('wxcredit') && String(gv('wxcredit').textContent).indexOf('CC BY 4.0') > -1 ? 1 : 0)); \
                    /* s2：跳轉官網——帶坐標 */ \
                    var jb = gv('wxjump'); if (jb) jb.click(); \
                    log.push('s2:jump' + (String(window.__kmlensWxJump || '').indexOf('windy.com/22.5469/114.0546?22.5469,114.0546,8') > -1 ? 2 : (jb ? 1 : 0))); \
                    /* s3：關閉彈框（x 按鈕） */ \
                    var xb = gv('wxx'); if (xb) xb.click(); \
                    log.push('s3:close' + (mk && mk.hidden ? 1 : 0)); \
                    /* s4（R88）：ESC 關閉——重新打開後派發 Escape，驗證 wxmask 隱藏 */ \
                    wxOpen(22.5469, 114.0546); \
                    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); \
                    log.push('s4:esc' + (mk && mk.hidden ? 1 : 0)); \
                    window.fetch = realFetch; \
                    window.__kmlensWxReady = true; \
                  }, 600); \
                } catch(e) { log.push('err:' + e); window.__kmlensWxReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // R92：KMLENS_OVL=1——多 KML 疊加探针（開關 + 追加喂入 + 圖層面板顯隱/移除 + 單 canvas）。
    // 鏈路：s0 兩按鈕在+開關持久化 → s1 開疊加 → s2 餵 A（註冊表 1）→ s3 餵 B（註冊表 2、
    // 虛擬根 kids=2、feats 合併、preferCanvas 仍在）→ s4 面板 2 行 → s5 隱藏首層 → s6 移除次層
    // → s7 關疊加。合成 KML 文本直接餵，不依賴 fixture 文件；讀數在 probe_kernel_state 的 ovl 段。
    if std::env::var("KMLENS_OVL").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensOvlLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof ovlRemountAll === 'function' && typeof __onKmlensFile === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensOvlLog; \
                function gv(id){ return document.getElementById(id); } \
                try { \
                  /* s0：兩按鈕 + 開關持久化鍵（去掉上一輪殘留態） */ \
                  try { localStorage.removeItem('kmlens_overlay_v1'); } catch(e){} \
                  ovlOn = false; ovlSyncBtn(); window.__ovlDocs = []; \
                  if (gv('ovlpanel')) gv('ovlpanel').hidden = true; \
                  log.push('s0:btn' + (!!gv('ovlbtn') && !!gv('lyrbtn') ? 1 : 0) + ':off' + (ovlOn ? 0 : 1)); \
                  /* s1：開疊加（真實點擊按鈕）→ 持久化 + on 態 */ \
                  gv('ovlbtn').click(); \
                  var ls = '?'; try { ls = localStorage.getItem('kmlens_overlay_v1'); } catch(e){} \
                  log.push('s1:on' + (ovlOn ? 1 : 0) + ':ls' + ls + ':cls' + (gv('ovlbtn').classList.contains('on') ? 1 : 0)); \
                  /* s2：餵 A（模板已有根 —— 註冊表空 → 常規單檔掛載分支） */ \
                  var ka = '<kml><Document><name>疊加A</name><Placemark><name>A1</name><Point><coordinates>114.01,22.51</coordinates></Point></Placemark><Placemark><name>A2</name><Point><coordinates>114.02,22.52</coordinates></Point></Placemark></Document></kml>'; \
                  __onKmlensFile('ovlA.kml', ka); \
                  log.push('s2:docs' + window.__ovlDocs.length + ':kids' + (root ? root.children.length : -1)); \
                  /* s3：餵 B（疊加開 + 註冊表 1 → push + ovlRemountAll 合併掛載） */ \
                  var kb = '<kml><Document><name>疊加B</name><Placemark><name>B1</name><Point><coordinates>114.03,22.53</coordinates></Point></Placemark></Document></kml>'; \
                  __onKmlensFile('ovlB.kml', kb); \
                  log.push('s3:docs' + window.__ovlDocs.length + ':kids' + (root ? root.children.length : -1) + ':feats' + (typeof feats !== 'undefined' && feats ? feats.length : -1) + ':canvas' + (map.options.preferCanvas ? 1 : 0) + ':key' + window.__kmlensDocKey); \
                  /* s4：打開圖層面板 → 2 行 */ \
                  gv('lyrbtn').click(); \
                  log.push('s4:panel' + (gv('ovlpanel').hidden ? 0 : 1) + ':rows' + gv('ovllist').children.length); \
                  /* s5：隱藏首層（👁）→ 註冊表.checked=false + 頂層節點 unchecked */ \
                  gv('ovllist').children[0].querySelector('.ovleye').click(); \
                  log.push('s5:chk' + (window.__ovlDocs[0].checked === false ? 1 : 0)); \
                  /* s6：移除次層（✕）→ 註冊表 1 + 面板 1 行 */ \
                  gv('ovllist').children[0].querySelector('.ovlrm').click(); \
                  log.push('s6:docs' + window.__ovlDocs.length + ':rows' + gv('ovllist').children.length); \
                  /* s7：關疊加 → 持久化 + off 態 */ \
                  gv('ovlbtn').click(); \
                  var ls2 = '?'; try { ls2 = localStorage.getItem('kmlens_overlay_v1'); } catch(e){} \
                  log.push('s7:off' + (ovlOn ? 0 : 1) + ':ls' + ls2); \
                  window.__kmlensOvlReady = true; \
                } catch(e) { log.push('err:' + e); window.__kmlensOvlReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_BRIDGE=1：R75 橋鏈路探针——內核 send → 宿主落盤 → 內核讀回（+宿主側文件校驗）。
    // 產因：R73 setSvKeys 字段錯位（shim 發 json、宿主讀 keys）逃過全部既有探针（無一觸橋）。
    // 鏈路：s1 setSvKeys+setProxy 發送 → s2 getProxy/getSvKeys 讀回（注入態重載後新值）。
    // 宿主側在讀數打印處追加 settings.json 落盤校驗（配 KMLENS_STATE_DIR 沙箱）。
    if std::env::var("KMLENS_BRIDGE").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensBridgeLog = []; \
            (function w(){ \
              if (!(typeof KmlensHost !== 'undefined' && KmlensHost && typeof KmlensHost.setSvKeys === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensBridgeLog; \
                try { \
                  KmlensHost.setSvKeys(JSON.stringify({ mapillary: 'BRIDGEMLY' })); \
                  log.push('sent:sv'); \
                  KmlensHost.setProxy(1, '127.0.0.1', '7899'); \
                  log.push('sent:proxy'); \
                  setTimeout(function(){ \
                    var p = (KmlensHost.getProxy && KmlensHost.getProxy()) || null; \
                    log.push('proxy:' + JSON.stringify(p)); \
                    log.push('sv:' + JSON.stringify(typeof svKeysGet === 'function' ? svKeysGet() : 'nofn')); \
                    window.__kmlensBridgeReady = true; \
                  }, 600); \
                } catch(e) { log.push('err:' + e); window.__kmlensBridgeReady = true; } \
              }, 400); \
            })();".to_string());
    }

    // KMLENS_SVREAL=1：R76→R80 街景真網診斷探针（非樁！讀真實 Token/真網 iframe）。
    // R80 起無百度：開 Google 免 Key iframe（輪詢 sverr/iframe 在位 ≤14s；跨域無法探知
    // 載入成敗，僅記 iframe src 在位）→ 切 Mapillary tab 記 sverr/fetch 結果。
    if std::env::var("KMLENS_SVREAL").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensSvRealLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && feats && feats.length >= 5 && typeof openStreetView === 'function' && typeof svKeysGet === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensSvRealLog; \
                var k = svKeysGet(); \
                log.push('keys:m' + (k.mapillary ? k.mapillary.length : 'NA')); \
                try { \
                  openStreetView(22.5469, 114.0546, 'google'); \
                  log.push('open:ok:tabs' + (document.getElementById('svtabs') ? document.getElementById('svtabs').children.length : -1) \
                    + ':mask' + (function(){ var m = document.getElementById('svmask'); return m && !m.hidden ? 1 : 0; })()); \
                  var t0 = Date.now(); \
                  var ticks = 0; \
                  (function poll(){ \
                    ticks++; \
                    try { \
                      if (ticks <= 3) log.push('poll:t' + ticks); \
                      var er = document.getElementById('sverr'); \
                      var errOn = er && !er.hidden; \
                      if (errOn || Date.now() - t0 > 14000 || ticks > 40){ \
                        var tab = (document.querySelector('#svtabs button') || {}).textContent || 'NA'; \
                        var gf = document.querySelector('#svcontent iframe'); \
                        log.push('gg:tab' + tab + ':ifr' + (gf && String(gf.src).indexOf('google.com/maps/embed') > -1 ? 1 : 0) \
                          + ':ticks' + ticks \
                          + ':err' + (errOn ? er.textContent.slice(0, 60) : 'none')); \
                        var tm = document.getElementById('svtab-mly'); \
                        if (tm) tm.click(); \
                        setTimeout(function(){ \
                          var er2 = document.getElementById('sverr'); \
                          log.push('mly:err' + (er2 && !er2.hidden ? er2.textContent.slice(0, 60) : 'none')); \
                          window.__kmlensSvRealReady = true; \
                        }, 8000); \
                      } else setTimeout(poll, 400); \
                    } catch(pe) { log.push('pollerr:' + pe); window.__kmlensSvRealReady = true; } \
                  })(); \
                } catch(e) { log.push('err:' + e); window.__kmlensSvRealReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_MEAS=1：R47 测量探针——📏 开浮窗 → 地图 fire 3 点 → 断言橢球總計与 GeographicLib
    // 期望一致、明里单位换算（/576）、複製 CSV、Esc 退出后取点失效。链路含非模态浮窗开合。
    // KMLENS_MEAS=2：视觉验证模式——开浮窗 + 取 3 点后保持开启（配 KMLENS_SHOT 截图）。
    if matches!(std::env::var("KMLENS_MEAS").as_deref(), Ok("1") | Ok("2")) {
        let keep_open = std::env::var("KMLENS_MEAS").as_deref() == Ok("2");
        let mut js = String::from("\
            window.__kmlensMeasLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && document.getElementById('measurebtn') && typeof GeographicLib !== 'undefined')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensMeasLog; \
                try { \
                  document.getElementById('measurebtn').click(); \
                  log.push('open:' + (document.getElementById('mmeasdlg').classList.contains('on') ? '1' : '0')); \
                  var pts = [[22.543,114.058],[23.02,113.76],[23.10,113.26]]; \
                  pts.forEach(function(p){ map.fire('click', {latlng: L.latLng(p[0], p[1])}); }); \
                  log.push('pts:' + window.__kmlensMeasGet().length); \
                  var totKm = parseFloat(document.getElementById('mtotal').textContent); \
                  log.push('km:' + document.getElementById('mtotal').textContent + ':' + document.getElementById('mtotalu').textContent); \
                  var exp = 0, geod = GeographicLib.Geodesic.WGS84; \
                  for (var i = 1; i < pts.length; i++) exp += geod.Inverse(pts[i-1][0], pts[i-1][1], pts[i][0], pts[i][1]).s12; \
                  log.push('errKm:' + (Math.abs(totKm * 1000 - exp) / exp).toFixed(8)); \
                  var mu = document.getElementById('munit'); mu.value = '里（明）'; mu.dispatchEvent(new Event('change')); \
                  var li = parseFloat(document.getElementById('mtotal').textContent); \
                  log.push('li:' + document.getElementById('mtotal').textContent + ':' + document.getElementById('mtotalu').textContent + ':errLi:' + (Math.abs(li - exp / 576) / (exp / 576)).toFixed(8)); \
                  document.getElementById('mcopy').click(); \
                  setTimeout(function(){ \
                    log.push('csv:' + String(window.__kmlensMeasCsv || '').slice(0, 140)); ");
        if !keep_open {
            js.push_str("\
                    document.dispatchEvent(new KeyboardEvent('keydown', {key: 'Escape'})); \
                    log.push('closed:' + (!document.getElementById('mmeasdlg').classList.contains('on') ? '1' : '0')); \
                    map.fire('click', {latlng: L.latLng(22.6, 114.1)}); \
                    log.push('ptsAfterEsc:' + window.__kmlensMeasGet().length); ");
        }
        js.push_str("\
                    window.__kmlensMeasReady = true; \
                  }, 500); \
                } catch(e) { log.push('err:' + e); window.__kmlensMeasReady = true; } \
              }, 500); \
            })();");
        push_js(js);
    }

    // KMLENS_SEARCH=1：R48 搜索修复探针——直接 dump parseCoordQuery 对用户样例
    //（Unicode 负号/全形逗号）的解析；UI 链路验证 −座標 出「座標」行、'999, 999' 座標形
    // 垃圾被 gate 拦截提示格式（不跌入天地图）。全程离线无网络请求。
    if std::env::var("KMLENS_SEARCH").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensSearchLog = []; \
            (function w(){ \
              if (!(document.getElementById('searchbtn') && typeof parseCoordQuery === 'function' && typeof doSearch === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensSearchLog; \
                try { \
                  ['\\u22122.131751, \\u221278.105376', '14.85\\u00B0S\\uFF0C64.48\\u00B0W', '-2.131751, -78.105376', '121.5, 31.2', '999, 999'].forEach(function(q){ \
                    var c = parseCoordQuery(q); \
                    log.push('parse:' + q + ' -> ' + (c ? c.lat.toFixed(6) + ',' + c.lng.toFixed(6) + (c.swapped ? ':sw' : '') : 'null')); \
                  }); \
                  openSearch(); \
                  document.getElementById('searchin').value = '\\u22122.131751, \\u221278.105376'; \
                  doSearch(); \
                  var rows = document.getElementById('searchlist').children; \
                  log.push('rowU:' + rows.length + ':' + (rows.length ? rows[0].textContent.slice(0, 44) : '')); \
                  document.getElementById('searchin').value = '999, 999'; \
                  doSearch(); \
                  var tip = document.getElementById('searchtip'); \
                  log.push('gate:' + (tip.hidden ? 'hidden' : tip.textContent.slice(0, 44)) + ':' + document.getElementById('searchlist').children.length); \
                  closeSearch(); \
                  /* R49：藍點信息框鏈路——點搜索行跳轉建藍點 → 點藍點開 popup → 複製 → 標註 */ \
                  document.getElementById('searchin').value = '22.541215, 114.058391'; \
                  doSearch(); \
                  document.getElementById('searchlist').children[0].click(); \
                  setTimeout(function(){ \
                    var layers = searchMarks.getLayers(); \
                    log.push('mk:' + layers.length + ':onmap:' + (map.hasLayer(searchMarks) ? '1' : '0')); \
                    layers[0].fire('click'); \
                    setTimeout(function(){ \
                      var pv = document.querySelector('.leaflet-popup-content .spop'); \
                      log.push('pop:' + (pv ? '1' : '0') + ':' + (pv ? pv.querySelector('.spc').textContent : '')); \
                      document.querySelector('.leaflet-popup-content [data-act=\"copy\"]').click(); \
                      log.push('copy:' + (window.__kmlensSearchCopy || '')); \
                      document.querySelector('.leaflet-popup-content [data-act=\"note\"]').click(); \
                      log.push('note:' + (document.getElementById('notemask').hidden ? 'closed' : 'open') + ':' + document.getElementById('notecoord').textContent.slice(0, 46)); \
                      document.getElementById('noteno').click(); \
                      layers[0].fire('click');   /* 重開 popup 供 KMLENS_SHOT 視覺確認 */ \
                      window.__kmlensSearchReady = true; \
                    }, 400); \
                  }, 1300); \
                } catch(e) { log.push('err:' + e); window.__kmlensSearchReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_BLUE=1：R64 搜索蓝标可见性探针——挂载完成后（clearAll 已执行）程序化搜索跳转，
    // 断言 searchMarks 图层组仍在地图上（map.hasLayer），而非仅数 getLayers() 假阳性
    if std::env::var("KMLENS_BLUE").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensBlueLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof doSearch === 'function' && \
                    typeof nodes !== 'undefined' && nodes.length > 0 && document.getElementById('searchin'))) \
                { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var log = window.__kmlensBlueLog; \
                  log.push('before:' + (searchMarks && map.hasLayer(searchMarks) ? '1' : '0')); \
                  document.getElementById('searchin').value = '22.541215, 114.058391'; \
                  doSearch(); \
                  var rows = document.getElementById('searchlist').children; \
                  log.push('rows:' + rows.length); \
                  rows[0].click(); \
                  setTimeout(function(){ \
                    log.push('after1:' + (searchMarks && map.hasLayer(searchMarks) ? '1' : '0') + \
                             ':mk:' + searchMarks.getLayers().length); \
                    /* 二次场景：clearAll 摘掉 searchMarks 后再搜索（用户：开新文件后蓝标消失） */ \
                    clearAll(); \
                    log.push('postClear:' + (searchMarks && map.hasLayer(searchMarks) ? '1' : '0')); \
                    document.getElementById('searchin').value = '22.541215, 114.058391'; \
                    doSearch(); \
                    document.getElementById('searchlist').children[0].click(); \
                    setTimeout(function(){ \
                      log.push('after2:' + (searchMarks && map.hasLayer(searchMarks) ? '1' : '0') + \
                               ':mk:' + searchMarks.getLayers().length); \
                      window.__kmlensBlueReady = true; \
                    }, 500); \
                  }, 500); \
                } catch(e) { window.__kmlensBlueLog.push('err:' + e); window.__kmlensBlueReady = true; } \
              }, 300); \
            })();".to_string());
    }

    // KMLENS_EDIT=1：R50 编辑探针（配 KMLENS_DROP 喂 geomf_mixed.kml）——
    // ①点要素弹窗 .kc 复制坐标（marker 自身零偏移）②.ke 编辑 Placemark 名称/描述 → editsCur + 桥
    // ③标注拖动改位（setLatLng+dragend → notesCur 更新 + saveNotes 桥）④绘制线（✏️→採點→命名）→
    // drawn pseudo feat 注入 feats + persistEdits。全程程序化，覆盖 E1+E2 核心链路。
    if std::env::var("KMLENS_EDIT").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensEditLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats.length >= 6 && document.getElementById('drawbtn') && feats[0].fg)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                var log = window.__kmlensEditLog; \
                try { \
                  feats[0].fg.openPopup(); \
                  setTimeout(function(){ \
                    var kc = document.querySelector('.leaflet-popup-content .kc'); \
                    log.push('kc:' + (kc ? '1' : '0') + ':dbg:' + JSON.stringify(window.__kmlensPopDbg)); \
                    if (kc) kc.click(); \
                    log.push('copy:' + (window.__kmlensPopCopyVal || '') + ':' + JSON.stringify(window.__kmlensPopCopy)); \
                    var ke = document.querySelector('.leaflet-popup-content .ke'); \
                    log.push('ke:' + (ke ? (ke.style.display === 'none' ? 'hidden' : '1') : '0')); \
                    if (ke && ke.style.display !== 'none'){ \
                      ke.click(); \
                      var mask = document.getElementById('notemask'); \
                      log.push('dlg:' + (mask.hidden ? 'closed' : 'open') + ':prefill:' + document.getElementById('notetitle').value.slice(0, 20)); \
                      document.getElementById('notetitle').value = '探針編輯名稱'; \
                      document.getElementById('notesave').click(); \
                      log.push('edit:' + (typeof editsCur !== 'undefined' ? Object.keys(editsCur || {}).length : -1) +
                               ':ttl:' + ((document.querySelector('.leaflet-popup-content .kttl') || {}).textContent || '') +
                               ':k0:' + (editsCur && Object.keys(editsCur)[0] || '') +
                               ':fk:' + (typeof featKeyOf === 'function' ? featKeyOf(feats[0]) : '?')); \
                    } \
                    log.push('saved:' + (window.__kmlensEditsSaved === true ? '1' : '0')); \
                    openNoteDlg(22.6, 114.1); \
                    document.getElementById('notetitle').value = '探針標註'; \
                    document.getElementById('notesave').click(); \
                    setTimeout(function(){ \
                      feats[0].fg.openPopup(); \
                      log.push('retitle:' + (document.querySelector('.leaflet-popup-content .kttl') || {}).textContent); \
                      var mk = null; annots.eachLayer(function(l){ mk = l; }); \
                      mk.setLatLng([22.7, 114.2]); \
                      mk.fire('dragend'); \
                      var last = notesCur[notesCur.length - 1]; \
                      log.push('drag:' + last.lat.toFixed(3) + ',' + last.lng.toFixed(3) + ':saved:' + (window.__kmlensNotesSaved === true ? '1' : '0')); \
                      document.getElementById('drawbtn').click(); \
                      var db = document.getElementById('drawbar'); \
                      log.push('bar:' + (db.classList.contains('on') ? '1' : '0')); \
                      db.querySelector('[data-dk=line]').click(); \
                      map.fire('click', {latlng: L.latLng(22.55, 114.0)}); \
                      map.fire('click', {latlng: L.latLng(22.60, 114.05)}); \
                      map.fire('dblclick', {}); \
                      setTimeout(function(){ \
                        var mask2 = document.getElementById('notemask'); \
                        log.push('drawDlg:' + (mask2.hidden ? 'closed' : 'open') + ':' + document.getElementById('notecoord').textContent.slice(0, 30)); \
                        document.getElementById('notetitle').value = '探針繪製線'; \
                        document.getElementById('notesave').click(); \
                        setTimeout(function(){ \
                          var dn = feats.filter(function(f){ return f.drawn; }); \
                          log.push('drawn:' + dn.length + ':' + (dn[0] ? dn[0].kind + ':' + dn[0].name + ':shown:' + dn[0].shown : '') + ':cur:' + (drawnCur || []).length + ':saved:' + (window.__kmlensEditsSaved === true ? '1' : '0')); \
                          if (dn[0] && dn[0].fg) dn[0].fg.openPopup();   /* 開繪製要素 popup 供 KMLENS_SHOT 視覺確認 */ \
                          window.__kmlensEditReady = true; \
                        }, 500); \
                      }, 400); \
                    }, 500); \
                  }, 400); \
                } catch(e) { log.push('err:' + e); window.__kmlensEditReady = true; } \
              }, 600); \
            })();".to_string());
    }

    // KMLENS_NOTE=1：程序化打开标注对话框 → 填标题/描述 → 提交 → 断言 marker + localStorage + 桥调用
    //（验证 R29 标注全链路；captureNote 会真实写入本机 gscratchpad）
    if std::env::var("KMLENS_NOTE").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensNoteLog = []; \
            try { localStorage.removeItem('kmlens_notes_v1'); } catch(e) {} \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0 && typeof openNoteDlg === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  openNoteDlg(22.541215, 114.058391); \
                  window.__kmlensNoteLog.push('dlg:' + (document.getElementById('notemask').hidden ? 'hidden' : 'open') + ':coord:' + document.getElementById('notecoord').textContent.slice(0, 30)); \
                  document.getElementById('notetitle').value = '探針標註'; \
                  document.getElementById('notedesc').value = 'R29 標註鏈路驗證'; \
                  document.getElementById('notesave').click(); \
                  window.__kmlensNoteLog.push('saved'); \
                  window.__kmlensNoteReady = true; \
                } catch(e) { window.__kmlensNoteLog.push('err:' + e); window.__kmlensNoteReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_NOTE=2：側車往返驗證——CLI 文件 + 預置 <file>.notes.json → 斷言側車恢復（pre:1）
    // → 對話框新增一條 → 斷言 post:2/cur:2（宿主落盤後 shell 端再驗側車 JSON 內容）
    if std::env::var("KMLENS_NOTE").as_deref() == Ok("2") {
        push_js("\
            window.__kmlensNoteLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0 && typeof openNoteDlg === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var pre = (typeof annots !== 'undefined' && annots) ? annots.getLayers().length : -1; \
                  window.__kmlensNoteLog.push('pre:' + pre); \
                  openNoteDlg(22.551215, 114.068391); \
                  document.getElementById('notetitle').value = '側車新增'; \
                  document.getElementById('notesave').click(); \
                  var post = (typeof annots !== 'undefined' && annots) ? annots.getLayers().length : -1; \
                  window.__kmlensNoteLog.push('post:' + post + ':cur:' + (typeof notesCur !== 'undefined' && notesCur ? notesCur.length : -1)); \
                  window.__kmlensNoteReady = true; \
                } catch(e) { window.__kmlensNoteLog.push('err:' + e); window.__kmlensNoteReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_NOTE=3：刪除標註 + 側車權威驗證——場景 A（預置側車 2 條）：真實打開彈窗點擊 🗑 刪 1 條
    // → deleteNote 刪剩餘 → 側車落盤 0 條；場景 B（無側車文件）：pre:0（權威空，不回退 localStorage）
    if std::env::var("KMLENS_NOTE").as_deref() == Ok("3") {
        push_js("\
            window.__kmlensNoteLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0 && typeof deleteNote === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var pre = (typeof annots !== 'undefined' && annots) ? annots.getLayers().length : -1; \
                  window.__kmlensNoteLog.push('pre:' + pre); \
                  if (pre > 0) { \
                    annots.getLayers()[0].openPopup(); \
                    var btn = document.querySelector('.leaflet-popup .kdel'); \
                    window.__kmlensNoteLog.push('btn:' + (btn ? 'yes:' + btn.getAttribute('data-knid') : 'no')); \
                    if (btn) btn.click(); \
                    window.__kmlensNoteLog.push('after1:' + annots.getLayers().length + ':cur:' + notesCur.length); \
                    while (notesCur.length > 0) deleteNote(notesCur[0].id); \
                    window.__kmlensNoteLog.push('after2:' + annots.getLayers().length + ':cur:' + notesCur.length); \
                  } else { \
                    window.__kmlensNoteLog.push('empty-authoritative'); \
                  } \
                  window.__kmlensNoteReady = true; \
                } catch(e) { window.__kmlensNoteLog.push('err:' + e); window.__kmlensNoteReady = true; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_EXT=1：視窗四至驗證——setView 已知中心/級別 → 點擊 ⛶ 打開浮層 → 斷言四值與
    // getBounds 一致 → 置 bearing 45 後重填，斷言 bbox 隨旋轉變化 + 四角坐標非對稱（旋轉生效）
    if std::env::var("KMLENS_EXT").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensExtLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof window.__kmlensExtFill === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var disp = function(id){ var el = document.getElementById(id); return el ? getComputedStyle(el).display : null; }; \
                  window.__kmlensExtLog.push('init:' + disp('extmask')); \
                  map.setView([22.55, 114.06], 11); \
                  setTimeout(function(){ \
                    var csv0 = window.__kmlensExtFill(); \
                    document.getElementById('extbtn').click(); \
                    var shown = !document.getElementById('extmask').hidden; \
                    var n0 = document.getElementById('extn').textContent; \
                    window.__kmlensExtLog.push('open:' + shown + ':n:' + n0 + ':disp:' + disp('extmask') + ':csv:' + csv0); \
                    map.setBearing(45); \
                    setTimeout(function(){ \
                      var csv45 = window.__kmlensExtFill(); \
                      window.__kmlensExtLog.push('rot:csv:' + csv45); \
                      var b0 = csv0.split(','), b1 = csv45.split(','); \
                      var grown = (parseFloat(b1[0]) > parseFloat(b0[0])) && (parseFloat(b1[2]) < parseFloat(b0[2])); \
                      window.__kmlensExtLog.push('grown:' + grown + ':nw:' + document.getElementById('extnw').textContent); \
                      document.getElementById('extcopyn').click(); \
                      setTimeout(function(){ \
                        window.__kmlensExtLog.push('tipN:' + document.getElementById('exttip').textContent.slice(0, 24)); \
                        document.getElementById('extcopyc').click(); \
                        setTimeout(function(){ \
                          window.__kmlensExtLog.push('tipC:' + document.getElementById('exttip').textContent.slice(0, 24)); \
                          document.getElementById('extx').click(); \
                          setTimeout(function(){ \
                            window.__kmlensExtLog.push('closed:' + disp('extmask')); \
                            window.__kmlensExtReady = shown && grown && disp('extmask') === 'none'; \
                          }, 300); \
                        }, 400); \
                      }, 400); \
                    }, 500); \
                  }, 400); \
                } catch(e) { window.__kmlensExtLog.push('err:' + e); window.__kmlensExtReady = false; } \
              }, 500); \
            })();".to_string());
    }

    // KMLENS_NOTEDLG=1：仅打开标注对话框不提交（对话框视觉验证用，配 SHOT）
    if std::env::var("KMLENS_NOTEDLG").as_deref() == Ok("1") {
        push_js("\
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof nodes !== 'undefined' && nodes && nodes.length > 0 && typeof openNoteDlg === 'function')) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                openNoteDlg(22.541215, 114.058391); \
                document.getElementById('notetitle').value = '福田口岸'; \
                document.getElementById('notedesc').value = '過境口岸，工作日早高峰人流密集。'; \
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

    // KMLENS_FIT=1：R30 挂载可见性验证——<open>0</open> 折叠資料夾的要素也應构建並進入 fitAll 邊界
    // 配合 CLI 喂入含 <open>0</open> 資料夾的測試 KML（測點 22.541215,114.058391）
    // R43 補：built 讀數改輪詢（每 300ms 最多 12 次）——R3 懶渲染建層晚於掛載完成時，
    // 原單次 +500ms 讀數會在系統負載高時讀到 built:0 假陰性（A/B 對照 0.20.2 deb 同樣 1/3 綠）
    if std::env::var("KMLENS_FIT").as_deref() == Ok("1") {
        push_js("\
            window.__kmlensFitLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof feats !== 'undefined' && feats && feats.length > 0)) { return setTimeout(w, 120); } \
              var tries = 0; \
              (function r(){ \
                try { \
                  var built = 0; feats.forEach(function(f){ if (f.fg) built++; }); \
                  if (built < feats.length && tries < 12) { tries++; return setTimeout(r, 300); } \
                  var ll = L.latLng(22.541215, 114.058391); \
                  var inB = map.getBounds().contains(ll); \
                  var closed = document.querySelectorAll('#tree .tnode.closed').length; \
                  var errs = (window.__kmlensErrs || []).slice(0, 5).join('|') || 'none'; \
                  var layerN = (root && root.group) ? root.group.getLayers().length : -1; \
                  var trace = (window.__kmlensTrace || []).join(' > ') || 'none'; \
                  var diag = 'y:' + (typeof year !== 'undefined' ? year : '?') \
                    + ':d:' + (typeof domain !== 'undefined' ? domain.min + '-' + domain.max : '?') \
                    + ':ck:' + nodes.filter(function(n){ return n !== root; }).map(function(n){ return n.checked ? 1 : 0; }).join('') \
                    + ':sh:' + feats.map(function(f){ return f.shown ? 1 : 0; }).join('') \
                    + ':tb:' + feats.map(function(f){ return f.tb; }).join(',') \
                    + ':layerN:' + layerN + ':trace:' + trace; \
                  window.__kmlensFitLog.push('total:' + feats.length + ':built:' + built + ':closed:' + closed + ':inBounds:' + inB + ':tries:' + tries + ':errs:' + errs + ':' + diag); \
                  window.__kmlensFitReady = (built === feats.length) && inB; \
                } catch(e) { window.__kmlensFitLog.push('err:' + e); window.__kmlensFitReady = false; } \
              })(); \
            })();".to_string());
    }

    // KMLENS_BEAR=1：R31 姿態驗證——setBearing(45)+setPitch(30) → 斷言回讀 → 真實點擊 🧭 復位 → 斷言歸零
    // KMLENS_BEAR=2：僅置傾斜姿態不復位（配 KMLENS_SHOT 截圖視覺驗證用）
    if matches!(std::env::var("KMLENS_BEAR").as_deref(), Ok("1") | Ok("2")) {
        let full = std::env::var("KMLENS_BEAR").as_deref() == Ok("1");
        let js = if full { "\
            window.__kmlensBearLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof map.getBearing === 'function' && typeof feats !== 'undefined' && feats.length > 0)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  var c = map.getContainer(); \
                  window.dispatchEvent(new KeyboardEvent('keydown', {key: 'Shift', bubbles: true})); \
                  c.dispatchEvent(new WheelEvent('wheel', {deltaY: 3, cancelable: true, bubbles: true})); \
                  var b1 = map.getBearing(); \
                  c.dispatchEvent(new WheelEvent('wheel', {deltaY: 0, deltaX: 3, cancelable: true, bubbles: true})); \
                  var b2 = map.getBearing(); \
                  window.__kmlensBearLog.push('wheelY:' + Math.round(b1) + ':wheelX:' + Math.round(b2)); \
                  window.dispatchEvent(new KeyboardEvent('keyup', {key: 'Shift', bubbles: true})); \
                  map.setBearing(45); \
                  setTimeout(function(){ \
                    window.__kmlensBearLog.push('set:' + Math.round(map.getBearing())); \
                    var nb = document.getElementById('northbtn'); \
                    if (nb) nb.click(); else window.__kmlensBearLog.push('nobtn'); \
                    setTimeout(function(){ \
                      window.__kmlensBearLog.push('reset:' + Math.round(map.getBearing()) + ':p:' + Math.round(map.getPitch())); \
                      window.__kmlensBearReady = Math.abs(map.getBearing()) < 0.5 && Math.abs(b1) >= 4 && Math.abs(b2 - b1) >= 4; \
                    }, 1000); \
                  }, 300); \
                } catch(e) { window.__kmlensBearLog.push('err:' + e); window.__kmlensBearReady = false; } \
              }, 500); \
            })();".to_string() } else { "\
            window.__kmlensBearLog = []; \
            (function w(){ \
              if (!(typeof map !== 'undefined' && map && typeof map.getBearing === 'function' && typeof feats !== 'undefined' && feats.length > 0)) { return setTimeout(w, 120); } \
              setTimeout(function(){ \
                try { \
                  map.setBearing(45); \
                  window.__kmlensBearLog.push('vis:b:' + Math.round(map.getBearing())); \
                  window.__kmlensBearReady = true; \
                } catch(e) { window.__kmlensBearLog.push('err:' + e); } \
              }, 500); \
            });".to_string() };
        push_js(js);
    }

    // KMLENS_PROBE 且无 CLI 文件：connect_open 不会触发 deliver，8s 兜底起探针
    //（RELOAD 模式验证缓存兜底链路：默认示例由内核自行 fetch mount，不走宿主喂入）
    if std::env::var("KMLENS_PROBE").is_ok() {
        glib::timeout_add_local(std::time::Duration::from_millis(8000), move || {
            probe_kernel_state(win_id);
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

    // R61：焦點追蹤——最近聚焦窗口為視口同步主從源與 push_js 默認目標
    let fc = gtk::EventControllerFocus::new();
    fc.connect_enter(move |_| {
        ACTIVE_WIN.store(win_id, Ordering::SeqCst);
    });
    win.add_controller(fc);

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

    // R82：无边框快捷键 Ctrl+Alt+B（设置菜单里也有入口，经 toggle_decorated 同语义）
    let ec2 = gtk::EventControllerKey::new();
    ec2.connect_key_pressed(|_, key, _, mods| {
        let want = mods.contains(gtk::gdk::ModifierType::CONTROL_MASK)
            && mods.contains(gtk::gdk::ModifierType::ALT_MASK);
        if want && key == gtk::gdk::Key::b {
            toggle_decorated();
            glib::Propagation::Stop
        } else {
            glib::Propagation::Proceed
        }
    });
    win.add_controller(ec2);

    win.present();
    win_id
}

// ============ 窗口与代理（R20） ============

/// R62：分屏——当前窗口内左右双视图（GTK Paned），pane B 加载 ?pane=b（chrome 收纳）。
/// 视口同步复用 R61 中继（syncView 转发，主從源 = 最近聚焦的 pane）。
/// inherit=true 时 pane B 继承 pane A 当前文件（persist=false 不重复记最近列表）。
fn make_pane(app: &gtk::Application, src_id: u64, inherit: bool) -> Option<u64> {
    use gtk::prelude::*;
    if SPLIT_PANE.load(Ordering::SeqCst) != 0 {
        eprintln!("[kmlens] 已分屏，忽略再次分屏请求");
        return None;
    }
    let pane_id = WIN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    let pane_b = make_view(app, pane_id, true);

    // 焦点：per 視圖（分屏時最近點擊的 pane 為視口同步主從源）
    let fc = gtk::EventControllerFocus::new();
    fc.connect_enter(move |_| {
        ACTIVE_WIN.store(pane_id, Ordering::SeqCst);
    });
    pane_b.add_controller(fc);

    // WINS 註冊（與雙窗口同一張表，probe/deliver/中繼天然復用）
    let weak = glib::WeakRef::new();
    weak.set(Some(&pane_b));
    wins().with(|ws| {
        ws.borrow_mut().push(WinEntry {
            id: pane_id,
            webview: weak,
            path: None,
            ready: false,
            pending: Vec::new(),
        });
    });

    // GtkPaned 組裝：pane A webview 移入 paned 左側，pane B 掛右側
    let pane_a = with_webview_win(src_id, |w| w.clone())?;
    let win = with_window_win(src_id, |w| w.clone())?;
    let half = (win.width() / 2).max(240);
    // gtk_paned_set_start_child 要求 child 无父——先解绑窗口 child，否则 assertion 失败
    // 且 pane A 被 set_child(paned) unparent 后销毁（WebProcess 随之释放）
    win.set_child(None::<&gtk::Widget>);
    let paned = gtk::Paned::new(gtk::Orientation::Horizontal);
    paned.set_start_child(Some(&pane_a));
    paned.set_end_child(Some(&pane_b));
    paned.set_position(half);
    win.set_child(Some(&paned));
    SPLIT_PANE.store(pane_id, Ordering::SeqCst);

    // 繼承 pane A 當前文件（同文件同步分屏起步；pane B 換文件：拖放 / 懸浮 📂 / CLI）
    if inherit {
        if let Some((path, _)) = current_of(src_id) {
            open_path_to(pane_id, &path, false);
        }
    }
    eprintln!("[kmlens] 分屏：pane {src_id}+{pane_id}");
    Some(pane_id)
}

/// R61：按窗口 id 反查窗口（webview → widget 上溯）。
fn with_window_win<R>(id: u64, f: impl FnOnce(&gtk::ApplicationWindow) -> R) -> Option<R> {
    with_webview_win(id, |wv| {
        use gtk::prelude::WidgetExt;
        wv.ancestor(gtk::ApplicationWindow::static_type())
            .and_then(|o| o.downcast::<gtk::ApplicationWindow>().ok())
            .map(|win| f(&win))
    }).flatten()
}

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

/// R82：Ctrl+Alt+B 无边框切换（宿主侧入口）。
/// 与桥 toggleDecorated（内核菜单发起）同语义：切窗口 + 落盘 settings.decorated；
/// 区别在镜像方向——桥路径由内核本地翻转 __kmlensDecorated（R76），宿主发起路径必须
/// 回推镜像，否则设置菜单「無邊框模式 ✓」状态陈旧（R76 教训反向场景）。
fn toggle_decorated() {
    let _ = with_window(|win| {
        let nd = !win.is_decorated();
        win.set_decorated(nd);
        let mut s = settings::load();
        s.decorated = nd;
        settings::save(&s);
        push_js(format!("window.__kmlensDecorated = {nd};"));
        eprintln!("[kmlens] 无边框模式：{}", if nd { "关" } else { "开" });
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

/// 主线程反查 WebView：按窗口 id（R61 雙窗口路由）。
fn with_webview_win<R>(id: u64, f: impl FnOnce(&WebView) -> R) -> Option<R> {
    let wv = wins().with(|ws| {
        let ws = ws.borrow();
        let entry = ws.iter().find(|w| w.id == id)?;
        entry.webview.upgrade()
    })?;
    Some(f(&wv))
}

/// 主线程反查 WebView：聚焦窗口（兼容語義，單窗場景恆等原行為）。
fn with_webview<R>(f: impl FnOnce(&WebView) -> R) -> Option<R> {
    with_webview_win(active_win_id(), f)
}

// ============ 宿主 → 内核 JS（R61：按窗口路由） ============

/// 推送到聚焦窗口。
fn push_js(expr: String) {
    push_js_to(active_win_id(), expr);
}

/// 推送到指定窗口；未就緒先入該窗隊列（原全局 READY/PENDING per-window 化）。
fn push_js_to(id: u64, expr: String) {
    let queued = wins().with(|ws| {
        let mut ws = ws.borrow_mut();
        let Some(entry) = ws.iter_mut().find(|w| w.id == id) else {
            eprintln!("[kmlens] 目標窗口 {id} 不存在，丟棄 JS");
            return true; // 丟棄（視為已處理）
        };
        if entry.ready {
            false
        } else {
            entry.pending.push(expr.clone());
            true
        }
    });
    if !queued {
        run_js_on(id, &expr);
    }
}

fn run_js_on(id: u64, expr: &str) {
    let r = with_webview_win(id, |wv| {
        wv.evaluate_javascript(expr, None, None, None::<&gio::Cancellable>, |res| {
            if let Err(e) = res {
                eprintln!("[kmlens] JS 执行失败：{e}");
            }
        });
    });
    if r.is_none() {
        eprintln!("[kmlens] 窗口 {id} WebView 不可用，丢弃 JS");
    }
}

fn flush_pending(id: u64) {
    let q = wins().with(|ws| {
        let mut ws = ws.borrow_mut();
        let Some(entry) = ws.iter_mut().find(|w| w.id == id) else {
            return Vec::new();
        };
        entry.ready = true;
        std::mem::take(&mut entry.pending)
    });
    for expr in q {
        run_js_on(id, &expr);
    }
}

/// 提示：stderr + 内核 ERR（状态条）。
fn toast(msg: &str) {
    eprintln!("[kmlens] {msg}");
    push_js(format!("typeof ERR === 'function' && ERR({})", codec::json_quote(msg)));
}

// ============ 当前文件追踪（R27 重新載入；R61 per-window 化，見頂部 WinEntry.path） ============

/// R32：標註側車路徑 —— `<file 去最後擴展名>.notes.json`（foo.kml → foo.notes.json）
fn sidecar_json_path(p: &Path) -> PathBuf {
    let mut pb = p.to_path_buf();
    pb.set_extension("notes.json");
    pb
}

/// R50/E1+E2：編輯側車路徑 —— `<file>.edits.json`（edits 屬性覆寫 + drawn 繪製要素）。
/// 桌面端專用（用戶拍板不與 Android 對齊；Android 無 saveEdits 橋，內核守衛自然跳過）。
fn sidecar_edits_path(p: &Path) -> PathBuf {
    let mut pb = p.to_path_buf();
    pb.set_extension("edits.json");
    pb
}

/// R50：讀取編輯側車。驗 JSON 物件、限 1MB；返回整個物件文本（內核消費 edits/drawn 兩字段）。
/// 無側車 / 超限 / 解析失敗 / 非物件 → None。
fn read_sidecar_edits(path: &str) -> Option<String> {
    if path.is_empty() {
        return None;
    }
    let sp = sidecar_edits_path(Path::new(path));
    let raw = std::fs::read_to_string(&sp).ok()?;
    if raw.is_empty() || raw.len() > 1_048_576 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_str(&raw).ok()?;
    if !v.is_object() {
        return None;
    }
    serde_json::to_string(&v).ok()
}

/// R32：讀取側車標註。驗 JSON、限 1MB、只回傳 `notes` 數組的序列化文本（內核按數組消費）。
/// 無側車 / 空文件 / 超限 / 解析失敗 / notes 非數組 → None（內核回退 localStorage）。
fn read_sidecar_notes(path: &str) -> Option<String> {
    if path.is_empty() {
        return None;
    }
    let sp = sidecar_json_path(Path::new(path));
    let raw = std::fs::read_to_string(&sp).ok()?;
    if raw.is_empty() || raw.len() > 1_048_576 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_str(&raw).ok()?;
    let notes = v.get("notes")?;
    if !notes.is_array() {
        return None;
    }
    serde_json::to_string(notes).ok()
}

fn refresh_recents() {
    push_js(format!("window.__kmlensRecents = {}", codec::json_quote(&recents::kernel_json())));
}

// ============ 文件打开链路 ============

/// 主线程入口：工作线程读文件/转换，主线程喂内核（R61：目標窗口路由）。
fn open_path_main(path: &Path, persist: bool) {
    open_path_to(active_win_id(), path, persist);
}

fn open_path_to(win_id: u64, path: &Path, persist: bool) {
    let path = path.to_path_buf();
    std::thread::spawn(move || {
        let res = convert::load_file(&path);
        glib::MainContext::default().invoke(move || match res {
            Ok(product) => deliver_product(product, persist, win_id),
            Err(e) => toast(&e),
        });
    });
}

/// R43：解析拖放 uri-list（text/uri-list 格式：\r\n 分隔的 URI，# 开头为注释行）。
/// 只取 file:// 本地路径（glib::filename_from_uri 负责 percent-decode 与 host 段处理），
/// 非 file:// URI 忽略。
fn parse_uri_list(text: &str) -> Vec<PathBuf> {
    text.split('\n')
        .map(|l| l.trim_end_matches('\r').trim())
        .filter(|l| !l.is_empty() && !l.starts_with('#') && l.starts_with("file://"))
        .filter_map(|l| glib::filename_from_uri(l).ok().map(|(p, _)| p))
        .collect()
}

/// R43：拖放/探针共用入口——按路径列表逐个走对话框同款打开链路
/// （open_path_main → convert::load_file → deliver，含侧车标注注入与最近文件记录）。
fn open_dropped_paths(paths: &[PathBuf]) {
    for p in paths {
        open_path_main(p, true);
    }
}

fn deliver_product(product: convert::Product, persist: bool, win_id: u64) {
    match product {
        convert::Product::Vector(loaded) => deliver(loaded, persist, win_id),
        convert::Product::Raster { name, layer, path, note } => {
            record_current(win_id, &path, &name);
            if persist && !path.is_empty() {
                recents::record(&path, &name);
                refresh_recents();
            }
            mount_raster(win_id, &name, &layer);
            probe_kernel_state(win_id);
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
            deliver_multi(&path, &items, win_id);
            if let Some(n) = note {
                toast(&n);
            }
        }
    }
}

/// R44：QGIS 工程 Multi 产物单次注入——矢量层合成 `__onKmlensMulti` 多文档合并挂载
/// （内核 mountDocs：各层根挂虚拟根下，一次建树/时间轴/fitAll；checked=false 层不建层），
/// 栅格/WMS 层即时 mount_raster（叠加通道，与矢量互不干扰）。
/// 侧车 notes 权威序：工程侧车（`<proj>.notes.json`）优先，无则合并子文档侧车
/// （合并后保存写工程侧车；子文档侧车文件保留但不再读取）。
/// 单次 evaluateJavascript 注入保时序（与 deliver 同款约定）。
fn deliver_multi(proj_path: &str, items: &[convert::Product], win_id: u64) {
    let mut docs: Vec<String> = Vec::new();
    let mut src_js: Vec<String> = Vec::new();   /* R59 3y：每層 __kmlensSetSrc 注入串 */
    let mut merged_notes: Vec<serde_json::Value> = Vec::new();
    for item in items {
        match item {
            convert::Product::Vector(loaded) => {
                if let Some(s) = read_sidecar_notes(&loaded.path) {
                    if let Ok(serde_json::Value::Array(arr)) = serde_json::from_str::<serde_json::Value>(&s) {
                        merged_notes.extend(arr);
                    }
                }
                /* R59 3y：每層來源路徑注入（跟隨 __onKmlensMulti 同串，mountDocs 建樹後命中層節點） */
                src_js.push(format!(
                    "window.__kmlensSetSrc && window.__kmlensSetSrc({}, {})",
                    codec::json_quote(&loaded.name),
                    codec::json_quote(&loaded.path)
                ));
                docs.push(format!(
                    "{{name:{},text:{},checked:{}}}",
                    codec::json_quote(&loaded.name),
                    codec::json_quote(&loaded.payload),
                    loaded.checked
                ));
            }
            convert::Product::Raster { name, layer, path, .. } => {
                record_current(win_id, path, name);
                mount_raster(win_id, name, layer);
            }
            convert::Product::Multi { .. } => {} /* 嵌套工程不存在，容错忽略 */
        }
    }
    let stem = Path::new(proj_path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    if !docs.is_empty() {
        let sidecar_lit = match read_sidecar_notes(proj_path) {
            Some(s) => s,
            None => serde_json::to_string(&merged_notes).unwrap_or_else(|_| "[]".to_string()),
        };
        // R50：編輯側車注入（工程）——工程側車優先；無則合併子文檔（edits 物件合併後者勝、drawn 串接）
        let mut merged_edits = serde_json::Map::new();
        let mut merged_drawn: Vec<serde_json::Value> = Vec::new();
        for item in items {
            if let convert::Product::Vector(loaded) = item {
                if let Some(s) = read_sidecar_edits(&loaded.path) {
                    if let Ok(serde_json::Value::Object(m)) = serde_json::from_str::<serde_json::Value>(&s) {
                        if let Some(serde_json::Value::Object(e)) = m.get("edits") {
                            for (k, v) in e { merged_edits.insert(k.clone(), v.clone()); }
                        }
                        if let Some(serde_json::Value::Array(d)) = m.get("drawn") {
                            merged_drawn.extend(d.clone());
                        }
                    }
                }
            }
        }
        let edits_lit = match read_sidecar_edits(proj_path) {
            Some(s) => s,
            None => serde_json::to_string(&serde_json::Value::Object(serde_json::Map::from_iter([
                ("edits".to_string(), serde_json::Value::Object(merged_edits)),
                ("drawn".to_string(), serde_json::Value::Array(merged_drawn)),
            ]))).unwrap_or_else(|_| "{}".to_string()),
        };
        push_js_to(win_id, format!(
            "window.__kmlensSidecarNotes = {}; window.__kmlensSidecarEdits = JSON.parse({}); window.__onKmlensMulti([{}], {}); {}",
            sidecar_lit,
            codec::json_quote(&edits_lit),
            docs.join(","),
            codec::json_quote(&stem),
            src_js.join("; ")
        ));
    }
    // 恢复 CURRENT 为工程主路径（saveNotes 写工程侧车；🔄 重读工程整体重放）
    record_current(win_id, proj_path, &stem);
    probe_kernel_state(win_id);
}

/// L2 栅格挂载：直接调页面主世界的 L.imageOverlay / L.tileLayer（内核零改动）。
/// 同名旧叠层先移除；Image/Tiles 自动 fitBounds。
fn mount_raster(win_id: u64, name: &str, layer: &raster::RasterLayer) {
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
var U={url};var opts={{minZoom:{min},maxZoom:{max},maxNativeZoom:{max},opacity:0.85}};
try{{
  var l;
  if(U.indexOf('{{q}}')>=0){{
    /* Bing quadkey：L.Util.template 只认 z/x/y，q 需自展开（R44b） */
    var Q=L.TileLayer.extend({{getTileUrl:function(c){{
      var q='',x=c.x,y=c.y;
      for(var i=c.z;i>0;i--){{var d=1<<(i-1);q+=((x&d?1:0)+(y&d?2:0));}}
      return L.Util.template(this._url,{{q:q,s:this._getSubdomain(c)}});
    }}}});
    l=new Q(U,opts);
  }} else {{
    l=L.tileLayer(U,opts);
  }}
  l.addTo(m);if({fit})m.fitBounds({fit});
  window.__kmlensOverlays[{name}]=l;
}}catch(e){{}}}})();"#,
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
    push_js_to(win_id, js);
}

fn deliver(loaded: convert::Loaded, persist: bool, win_id: u64) {
    record_current(win_id, &loaded.path, &loaded.name);
    if persist {
        recents::record(&loaded.path, &loaded.name);
        refresh_recents();
    }
    // R32/R33：側車標註隨投喂注入（同一 evaluateJavascript 內先於 __onKmlensFile，時序保證）。
    // R33 側車權威化：磁盤文件必注入——有側車=其 notes，無/非法=空數組（刪除側車 JSON 後重開即為空）；
    // 內核按 __kmlensHostFed 區分宿主鏈（側車權威）與 fetch 示例/拖放鏈（localStorage 回退）
    let sidecar_lit = match read_sidecar_notes(&loaded.path) {
        Some(s) => format!("JSON.parse({})", codec::json_quote(&s)),
        None => "[]".to_string(),
    };
    // R50：編輯側車注入——有側車=其內容，無/非法={}（刪除側車後重開即清空，權威化同 notes）
    let edits_lit = match read_sidecar_edits(&loaded.path) {
        Some(s) => format!("JSON.parse({})", codec::json_quote(&s)),
        None => "{}".to_string(),
    };
    push_js_to(win_id, format!(
        "window.__kmlensSidecarNotes = {}; window.__kmlensSidecarEdits = {}; window.__onKmlensFile({}, {}); window.__kmlensSetSrc && window.__kmlensSetSrc({}, {})",
        sidecar_lit,
        edits_lit,
        codec::json_quote(&loaded.name),
        codec::json_quote(&loaded.payload),
        codec::json_quote(&loaded.name),
        codec::json_quote(&loaded.path)   /* R59 3y：來源路徑注入（未命中節點名時內核落根節點兜底） */
    ));
    probe_kernel_state(win_id);
    if let Some(note) = loaded.note {
        toast(&note);
    }
}

/// 冒烟探针：`KMLENS_PROBE=1` 时，喂入 3 秒后读取内核全局状态（图层节点数、时间轴）
/// 打印到 stderr，用于无截图环境的自动化验证。
fn probe_kernel_state(win_id: u64) {
    if std::env::var("KMLENS_PROBE").is_err() {
        return;
    }
    // 只读一次：deliver 触发后，build_ui 的兜底定时器不再重复读数
    static PROBE_DONE: AtomicBool = AtomicBool::new(false);
    if PROBE_DONE.swap(true, Ordering::SeqCst) {
        return;
    }
    // POPZOOM/RELOAD 模式：弹窗/重载要等数据挂载后才发生（mount 竞争防护），读数延后到 6.5s
    // PDIAG 分 5 檔每檔 1s + 滾輪驗證，讀數延後到 11s
    let wait_ms = if std::env::var("KMLENS_PDIAG").as_deref() == Ok("1") { 11000 }
        else if std::env::var("KMLENS_PDIAG").as_deref() == Ok("2") { 8000 }
        // R62 fix：DUAL/SPLIT 探针的鏈路有多步延時，必須讓 KMLENS_PROBE_WAIT 生效
        else if std::env::var("KMLENS_DUAL").as_deref() == Ok("1")
            || std::env::var("KMLENS_SPLIT").as_deref() == Ok("1") {
            std::env::var("KMLENS_PROBE_WAIT").ok().and_then(|v| v.parse().ok()).unwrap_or(6500)
        }
        else if std::env::var("KMLENS_POPZOOM").as_deref() == Ok("1")
        || std::env::var("KMLENS_RELOAD").as_deref() == Ok("1")
        || std::env::var("KMLENS_FOLD").as_deref() == Ok("1")
        || std::env::var("KMLENS_FIT").as_deref() == Ok("1")
        || std::env::var("KMLENS_BEAR").as_deref() == Ok("1")
        || std::env::var("KMLENS_BEAR").as_deref() == Ok("2")
        || matches!(std::env::var("KMLENS_NOTE").as_deref(), Ok("1") | Ok("2") | Ok("3"))
        || std::env::var("KMLENS_EXT").as_deref() == Ok("1")
        || std::env::var("KMLENS_MEAS").as_deref() == Ok("1")
        || std::env::var("KMLENS_GEOMF").as_deref() == Ok("1")
        || std::env::var("KMLENS_ALLRANGE").as_deref() == Ok("1")
        || std::env::var("KMLENS_LABEL").as_deref() == Ok("1")
        || std::env::var("KMLENS_LBSYNC").as_deref() == Ok("1")
        || std::env::var("KMLENS_SV").as_deref() == Ok("1")
        || std::env::var("KMLENS_WX").as_deref() == Ok("1")
        || std::env::var("KMLENS_OVL").as_deref() == Ok("1")
        || std::env::var("KMLENS_DECKEY").as_deref() == Ok("1")
        || std::env::var("KMLENS_SEARCH").as_deref() == Ok("1")
        || std::env::var("KMLENS_EDIT").as_deref() == Ok("1")
        || std::env::var("KMLENS_QGIS").as_deref().map(|v| !v.is_empty()).unwrap_or(false) {
            std::env::var("KMLENS_PROBE_WAIT").ok().and_then(|v| v.parse().ok()).unwrap_or(6500)
        } else { 3000 };
    glib::timeout_add_local(std::time::Duration::from_millis(wait_ms), move || {
        // R61：DUAL 模式逐窗读数（內核狀態#id），單窗保持原「内核状态:」格式
        let dual = std::env::var("KMLENS_DUAL").as_deref() == Ok("1")
            || std::env::var("KMLENS_SPLIT").as_deref() == Ok("1");
        let targets: Vec<u64> = if dual {
            wins().with(|ws| ws.borrow().iter().map(|w| w.id).collect())
        } else {
            vec![win_id]
        };
        for pid in targets {
        with_webview_win(pid, |wv| {
            wv.evaluate_javascript(
                "JSON.stringify({nodes: (typeof nodes!=='undefined')?nodes.length:-1, \
                 built: (typeof feats!=='undefined'&&feats)?feats.filter(function(f){return !!f.fg;}).length:-1, \
                 rootKids: (typeof root!=='undefined'&&root)?root.children.length:-1, \
                 docKey: (typeof window.__kmlensDocKey!=='undefined')?window.__kmlensDocKey:null, \
                 hasTime: (typeof hasTime!=='undefined')?hasTime:null, \
                 mapReady: (typeof map!=='undefined')&&map!==null, \
                 overlays: Object.keys(window.__kmlensOverlays||{}).length, \
                 ovUrls: Object.keys(window.__kmlensOverlays||{}).map(function(k){return String(window.__kmlensOverlays[k]._url||'').slice(0,46);}), \
                 leftbar: (function(){ \
                   return { mbt: !!document.getElementById('mbtbtn'), \
                            wms: !!document.getElementById('wmsbtn'), \
                            bar: !!document.getElementById('leftbar'), \
                            fn: typeof window.__kmlensMbtiles }; })(), \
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
                 /* R59 3y：樹頂行 title（root 有子時 root.el=null，採 root.children[0].el） */
                 treetitle: (function(){ \
                   try { var rt = (typeof root !== 'undefined') ? root : null; \
                     if (!rt) return null; \
                     var row = (rt.children && rt.children.length && rt.children[0].el) ? rt.children[0].el : rt.el; \
                     if (!row) return null; \
                     var t = row.querySelector('.tname'); return t ? t.title : null; } catch(e){ return 'err:' + e; } })(), \
                 fold: (function(){ \
                   var rec = 'ERR'; try { rec = localStorage.getItem('kmlens_fold_v1'); } catch(e) {} \
                   return { closed: document.querySelectorAll('#tree .tnode.closed').length, \
                            docKey: window.__kmlensDocKey || null, \
                            rec: rec ? rec.slice(0, 220) : rec, \
                            log: window.__kmlensFoldLog || null }; })(), \
                 pdiag: (function(){ \
                   return { ready: window.__kmlensPdiagReady === true, \
                            log: window.__kmlensPdiagLog || null }; })(), \
                 ext: (function(){ \
                   var csv = null, csvC = null; \
                   try { csv = window.__kmlensExtCsv || null; csvC = window.__kmlensExtCsvC || null; } catch(e) {} \
                   return { hidden: document.getElementById('extmask') ? document.getElementById('extmask').hidden : null, \
                            csv: csv, csvC: csvC, \
                            ready: window.__kmlensExtReady === true, \
                            log: window.__kmlensExtLog || null }; })(), \
                 bear: (function(){ \
                   var b = null, p = null; \
                   try { if (typeof map !== 'undefined' && map && map.getBearing) { b = map.getBearing(); p = map.getPitch(); } } catch(e) {} \
                   return { bearing: (b == null) ? null : Math.round(b * 10) / 10, \
                            pitch: (p == null) ? null : Math.round(p * 10) / 10, \
                            off: (function(){ var n = document.getElementById('northbtn'); return n ? n.classList.contains('off') : null; })(), \
                            ready: window.__kmlensBearReady === true, \
                            log: window.__kmlensBearLog || null }; })(), \
                 fit: (function(){ \
                   var built = -1, total = -1; \
                   try { if (typeof feats !== 'undefined') { total = feats.length; built = 0; feats.forEach(function(f){ if (f.fg) built++; }); } } catch(e) {} \
                   var inB = null; \
                   try { if (typeof map !== 'undefined' && map && typeof L !== 'undefined') inB = map.getBounds().contains(L.latLng(22.541215, 114.058391)); } catch(e) {} \
                   return { total: total, built: built, inBounds: inB, \
                            ready: window.__kmlensFitReady === true, \
                            log: window.__kmlensFitLog || null }; })(), \
                 note: (function(){ \
                   var arr = []; \
                   try { var all = JSON.parse(localStorage.getItem('kmlens_notes_v1') || '{}'); \
                         arr = all[window.__kmlensDocKey || ''] || []; } catch(e) {} \
                   var markers = 0; \
                   try { if (typeof annots !== 'undefined' && annots) annots.eachLayer(function(){ markers++; }); } catch(e) {} \
                   return { dlgHidden: document.getElementById('notemask') ? document.getElementById('notemask').hidden : null, \
                            count: arr.length, markers: markers, \
                            first: arr.length ? { t: arr[0].title, lat: arr[0].lat, d: !!arr[0].desc } : null, \
                            log: window.__kmlensNoteLog || null }; })(), \
                 geom: (function(){ \
                   var bp = document.getElementById('gfpoly'), bl = document.getElementById('gfline'), bt = document.getElementById('gfpt'); \
                   return { btn: !!(bp && bl && bt), \
                            offCount: (typeof GFK !== 'undefined' && typeof geomFilter !== 'undefined') ? GFK.filter(function(x){ return !geomFilter[x[1]]; }).length : null, \
                            ready: window.__kmlensGeomReady === true, \
                            log: window.__kmlensGeomLog || null }; })(), \
                 allr: (function(){ \
                   var pd = document.getElementById('presetdata'); \
                   return { btn: !!pd, hidden: pd ? pd.hidden : null, \
                            on: pd ? pd.classList.contains('on') : null, \
                            ready: window.__kmlensAllReady === true, \
                            log: window.__kmlensAllLog || null }; })(), \
                 label: (function(){ \
                   var lb = document.getElementById('lblbtn'); \
                   return { btn: !!lb, on: (typeof labelOn !== 'undefined') ? labelOn : null, \
                            tips: document.querySelectorAll('.kmlbl').length, \
                            ready: window.__kmlensLblReady === true, \
                            log: window.__kmlensLblLog || null }; })(), \
                 meas: (function(){ \
                   var d = document.getElementById('mmeasdlg'); \
                   return { btn: !!document.getElementById('measurebtn'), \
                            open: d ? d.classList.contains('on') : null, \
                            total: document.getElementById('mtotal') ? document.getElementById('mtotal').textContent : null, \
                            unit: document.getElementById('mtotalu') ? document.getElementById('mtotalu').textContent : null, \
                            pts: window.__kmlensMeasGet ? window.__kmlensMeasGet().length : -1, \
                            hasGet: typeof window.__kmlensMeasGet, \
                            unitSel: document.getElementById('munit') ? document.getElementById('munit').value : null, \
                            rows: document.getElementById('mtabb') ? document.getElementById('mtabb').children.length : -1, \
                            errs: (window.__kmlensErrs || []).slice(-6), \
                            csv: window.__kmlensMeasCsv || null, \
                            ready: window.__kmlensMeasReady === true, \
                            log: window.__kmlensMeasLog || null }; })(), \
                 blue: (function(){ \
                   return { ready: window.__kmlensBlueReady === true, \
                            log: window.__kmlensBlueLog || null }; })(), \
                 searchfix: (function(){ \
                   var tip = document.getElementById('searchtip'); \
                   return { btn: !!document.getElementById('searchbtn'), \
                            rows: document.getElementById('searchlist') ? document.getElementById('searchlist').children.length : -1, \
                            tip: tip ? (tip.hidden ? null : tip.textContent) : null, \
                            ready: window.__kmlensSearchReady === true, \
                            log: window.__kmlensSearchLog || null }; })(), \
                 editfix: (function(){ \
                   return { btn: !!document.getElementById('drawbtn'), \
                            popCopy: window.__kmlensPopCopyVal || null, \
                            editsN: (typeof editsCur !== 'undefined' && editsCur) ? Object.keys(editsCur).length : -1, \
                            drawnN: (typeof drawnCur !== 'undefined' && drawnCur) ? drawnCur.length : -1, \
                            featsDrawn: (typeof feats !== 'undefined' && feats) ? feats.filter(function(f){ return f.drawn; }).length : -1, \
                            saved: window.__kmlensEditsSaved === true, \
                            notesSaved: window.__kmlensNotesSaved === true, \
                            errs: (window.__kmlensErrs || []).slice(-6), \
                            ready: window.__kmlensEditReady === true, \
                            log: window.__kmlensEditLog || null }; })(), \
                 side: (function(){ try { return localStorage.getItem('__kmlensSplitSide'); } catch(e){ return null; } })(), \
                 sv: (function(){ \
                   var mk = document.getElementById('svmask'), km = document.getElementById('svkeymask'); \
                   return { mask: mk ? !mk.hidden : 'nomask', kmask: km ? !km.hidden : 'nomask', \
                            tabs: document.getElementById('svtabs') ? document.getElementById('svtabs').children.length : -1, \
                            menuRow: (function(){ try { return typeof svKeysGet === 'function' \
                              ? svKeysGet() : 'nofn'; } catch(e){ return 'err'; } })(), \
                            ready: window.__kmlensSvReady === true, \
                            log: window.__kmlensSvLog || null }; })(), \
                 wx: (function(){ \
                   var mk = document.getElementById('wxmask'); \
                   return { mask: mk ? !mk.hidden : 'nomask', \
                            ready: window.__kmlensWxReady === true, \
                            done: window.__kmlensWxDone === true, \
                            log: window.__kmlensWxLog || null }; })(), \
                 ovl: (function(){ \
                   var ob = document.getElementById('ovlbtn'), lb = document.getElementById('lyrbtn'); \
                   return { btn: !!ob && !!lb, \
                            on: (typeof ovlOn !== 'undefined') ? ovlOn : null, \
                            docs: (typeof window.__ovlDocs !== 'undefined' && window.__ovlDocs) ? window.__ovlDocs.length : -1, \
                            rows: document.getElementById('ovllist') ? document.getElementById('ovllist').children.length : -1, \
                            kids: (typeof root !== 'undefined' && root) ? root.children.length : -1, \
                            preferCanvas: (typeof map !== 'undefined' && map) ? !!map.options.preferCanvas : null, \
                            ready: window.__kmlensOvlReady === true, \
                            log: window.__kmlensOvlLog || null }; })(), \
                 svreal: (function(){ \
                   return { ready: window.__kmlensSvRealReady === true, \
                            errs: (window.__kmlensErrs || []).slice(-6), \
                            log: window.__kmlensSvRealLog || null }; })(), \
                 bridge: (function(){ \
                   return { ready: window.__kmlensBridgeReady === true, \
                            log: window.__kmlensBridgeLog || null }; })(), \
                 sync: (function(){ \
                   var c = (typeof map!=='undefined'&&map)?map.getCenter():null; \
                   return { on: window.__kmlensSync === true, \
                            lat: c ? c.lat : null, lng: c ? c.lng : null, \
                            z: (typeof map!=='undefined'&&map)?map.getZoom():null, \
                            b: (typeof map!=='undefined'&&map&&typeof map.getBearing==='function')?map.getBearing():null }; })()})",
                None,
                None,
                None::<&gio::Cancellable>,
                move |res| match res {
                    Ok(v) => {
                        if dual { eprintln!("[kmlens] 内核状态#{pid}: {}", v.to_string()); }
                        else { eprintln!("[kmlens] 内核状态: {}", v.to_string()); }
                        // KMLENS_BRIDGE：宿主側落盤校驗（settings.json 應含探针寫入的橋值）
                        if std::env::var("KMLENS_BRIDGE").as_deref() == Ok("1") {
                            let s = settings::load();
                            eprintln!("[kmlens] 橋落盤校驗: proxyOn={} proxyHost={} proxyPort={} svMapillary={}",
                                s.proxy_on, s.proxy_host, s.proxy_port,
                                if s.sv_mapillary.is_empty() { "空" } else { &s.sv_mapillary });
                        }
                    }
                    Err(e) => eprintln!("[kmlens] 探针失败: {e}"),
                },
            );
        });
        }
        // R76：SVREAL 跟讀——一次性讀數與真網慢鏈路（冷啟動+輪詢 14s+切 tab 8s）持續競態，
        // 每 4s 重讀 svreal 直到 ready（最多 15 次）。
        if std::env::var("KMLENS_SVREAL").as_deref() == Ok("1") {
            let cnt = std::rc::Rc::new(std::cell::Cell::new(0u32));
            let done = std::rc::Rc::new(std::cell::Cell::new(false));
            let (cnt2, done2) = (cnt.clone(), done.clone());
            glib::timeout_add_local(std::time::Duration::from_millis(4000), move || {
                let c = cnt2.get() + 1;
                cnt2.set(c);
                let done3 = done2.clone();
                let _ = with_webview_win(win_id, |wv| {
                    wv.evaluate_javascript(
                        "JSON.stringify({ready: window.__kmlensSvRealReady === true, log: window.__kmlensSvRealLog || []})",
                        None,
                        None,
                        None::<&gio::Cancellable>,
                        move |res| match res {
                            Ok(v) => {
                                let s = v.to_string();
                                eprintln!("[kmlens] SVREAL跟讀#{}: {}", c, s);
                                if s.contains("\"ready\":true") { done3.set(true); }
                            }
                            Err(e) => eprintln!("[kmlens] SVREAL跟讀失敗: {e}"),
                        },
                    );
                });
                if done.get() || c >= 15 { glib::ControlFlow::Break } else { glib::ControlFlow::Continue }
            });
        }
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
    lat: Option<f64>,
    #[serde(default)]
    lng: Option<f64>,
    #[serde(default)]
    z: Option<f64>,
    #[serde(default)]
    b: Option<f64>,
    #[serde(default)]
    uri: Option<String>,
    #[serde(default)]
    on: Option<i32>,
    #[serde(default)]
    host: Option<String>,
    #[serde(default)]
    port: Option<String>,
    #[serde(default)]
    key: Option<String>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    page: Option<String>,
    #[serde(default)]
    json: Option<String>,
}

fn handle_host_message(value: &javascriptcore6::Value, win_id: u64) {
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
        "pickFile" => show_open_dialog(win_id),
        "openExternalError" => toast(msg.msg.as_deref().unwrap_or("未知错误")),
        "openExternal" => {
            // R80：街景面板「跳轉網頁版」——僅放行 http/https 交系統默認瀏覽器（防任意 scheme）
            let url = msg.msg.as_deref().unwrap_or("");
            if url.starts_with("https://") || url.starts_with("http://") {
                match std::process::Command::new("xdg-open").arg(url).spawn() {
                    Ok(_) => eprintln!("[kmlens] openExternal: {url}"),
                    Err(e) => {
                        eprintln!("[kmlens] openExternal 失敗: {e}");
                        toast(&format!("無法打開瀏覽器：{e}"));
                    }
                }
            } else {
                eprintln!("[kmlens] openExternal 拒絕非 http(s) URL：{url}");
            }
        }
        "openRecent" => {
            if let Some(uri) = msg.uri {
                // R62 fix：來源窗路由（原走 open_path_main → active_win_id，分屏時落副屏）
                open_path_to(win_id, Path::new(&uri), false);
            }
        }
        "clearRecents" => {
            recents::clear();
            refresh_recents();
        }
        "toggleFullscreen" => {
            let _ = with_window_win(win_id, |win| {
                if win.is_fullscreen() { win.unfullscreen(); } else { win.fullscreen(); }
            });
        }
        "toggleDecorated" => {
            let _ = with_window_win(win_id, |win| {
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
            let _ = with_webview_win(win_id, |wv| {
                apply_proxy(wv, &s);
                ()
            });
        }
        "setSvKeys" => {
            // R73：街景 Key 持久化（settings.json；內核同步更新 __kmlensSvKeys 本地態）
            let raw = match msg.json.as_deref() {
                Some(k) if !k.is_empty() => k.to_string(),
                _ => {
                    eprintln!("[kmlens] setSvKeys 缺 json，已跳過");
                    return;
                }
            };
            if raw.len() > 8192 {
                eprintln!("[kmlens] setSvKeys 超限（>8KB），已跳過");
                return;
            }
            let v: serde_json::Value = match serde_json::from_str::<serde_json::Value>(&raw) {
                Ok(v) if v.is_object() => v,
                _ => {
                    eprintln!("[kmlens] setSvKeys JSON 校驗失敗，已跳過");
                    return;
                }
            };
            let mut s = settings::load();
            s.sv_mapillary = v.get("mapillary").and_then(|x| x.as_str()).unwrap_or("").to_string();
            settings::save(&s);
            eprintln!(
                "[kmlens] 街景 Key 已保存（Mapillary {}）",
                if s.sv_mapillary.is_empty() { "未配置" } else { "已配置" }
            );
        }
        "exportSnapshot" => export_snapshot(),
        "reload" => {
            // 🔄 重新載入：宿主有来源路径则重读磁盘（外部修改生效）；
            // 无路径（拖放/内置示例）回推内核缓存重挂载。内核侧已按 __kmlensHostFed 预判来源。
            let cur = current_of(win_id);
            match cur {
                Some((p, name)) if p.exists() => {
                    eprintln!("[kmlens] 重新載入：{}（{name}）", p.display());
                    push_js_to(win_id, "typeof STATUS === 'function' && STATUS('重新載入中…')".to_string());
                    open_path_to(win_id, &p, false);
                }
                Some((p, _)) => toast(&format!("檔案不存在：{}", p.display())),
                None => {
                    push_js_to(win_id, "typeof __kmlensRemount === 'function' && __kmlensRemount()".to_string());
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
        // R29：标注同步 gscratchpad（契约 scratchpad-capture v1.2，CLI 通道、mode=append 自动建档）
        "captureNote" => {
            let (key, title, page, text) = match (&msg.key, &msg.title, &msg.page, &msg.msg) {
                (Some(k), Some(t), Some(p), Some(x)) => (k.clone(), t.clone(), p.clone(), x.clone()),
                _ => {
                    eprintln!("[kmlens] captureNote 缺参数（key/title/page/msg）");
                    return;
                }
            };
            // 工作线程执行 CLI（实例运行时走 D-Bus 转发，通常毫秒级；未运行时落盘也快，仍不占 UI 线程）
            std::thread::spawn(move || {
                if text.contains('\0') || text.len() > 1_048_576 {
                    eprintln!("[kmlens] captureNote 正文校验失败（NUL 或 >1MB），已跳过");
                    return;
                }
                let res = std::process::Command::new("gscratchpad")
                    .arg("--capture-title").arg(&title)
                    .arg("--capture-book").arg("Kmlens")
                    .arg("--capture-page").arg(&page)
                    .arg("--capture-key").arg(&key)
                    .arg("--capture-mode").arg("append")
                    .arg("--capture-text").arg(&text)
                    .output();
                glib::MainContext::default().invoke(move || handle_capture_result(res));
            });
        }
        "saveNotes" => {
            // R32：標註側車 JSON 寫盤（<file>.notes.json，與 KML 同目錄）
            let raw = match msg.json.as_deref() {
                Some(j) if !j.is_empty() => j.to_string(),
                _ => {
                    eprintln!("[kmlens] saveNotes 缺 json，已跳過");
                    return;
                }
            };
            if raw.len() > 1_048_576 {
                eprintln!("[kmlens] saveNotes 超限（>1MB），已跳過");
                return;
            }
            if serde_json::from_str::<serde_json::Value>(&raw).is_err() {
                eprintln!("[kmlens] saveNotes JSON 校驗失敗，已跳過");
                return;
            }
            let cur = current_of(win_id);
            match cur {
                Some((p, _)) => {
                    let sp = sidecar_json_path(Path::new(&p));
                    match std::fs::write(&sp, raw.as_bytes()) {
                        Ok(_) => eprintln!("[kmlens] 標註側車已寫入 {}", sp.display()),
                        Err(e) => eprintln!("[kmlens] 標註側車寫入失敗 {}：{e}", sp.display()),
                    }
                }
                None => eprintln!("[kmlens] saveNotes 無當前文件路徑（內置示例/拖放），已跳過"),
            }
        }
        "saveEdits" => {
            // R50/E1+E2：編輯側車 JSON 寫盤（<file>.edits.json；edits 屬性覆寫 + drawn 繪製要素）
            let raw = match msg.json.as_deref() {
                Some(j) if !j.is_empty() => j.to_string(),
                _ => {
                    eprintln!("[kmlens] saveEdits 缺 json，已跳過");
                    return;
                }
            };
            if raw.len() > 1_048_576 {
                eprintln!("[kmlens] saveEdits 超限（>1MB），已跳過");
                return;
            }
            if serde_json::from_str::<serde_json::Value>(&raw).is_err() {
                eprintln!("[kmlens] saveEdits JSON 校驗失敗，已跳過");
                return;
            }
            let cur = current_of(win_id);
            match cur {
                Some((p, _)) => {
                    let sp = sidecar_edits_path(Path::new(&p));
                    match std::fs::write(&sp, raw.as_bytes()) {
                        Ok(_) => eprintln!("[kmlens] 編輯側車已寫入 {}", sp.display()),
                        Err(e) => eprintln!("[kmlens] 編輯側車寫入失敗 {}：{e}", sp.display()),
                    }
                }
                None => eprintln!("[kmlens] saveEdits 無當前文件路徑（內置示例/拖放），已跳過"),
            }
        }
        // R61/B1：⚙ 菜單「新窗口」——當前進程再建一個主窗口（空白，經 📂/拖放/最近列表餵文件）
        "newWindow" => {
            if let Some(app) = gio::Application::default()
                .and_then(|a| a.dynamic_cast::<gtk::Application>().ok())
            {
                let id = make_window(&app);
                eprintln!("[kmlens] 新窗口 #{id}");
            }
        }
        // R62：⚙ 菜單「分屏對比」——當前窗口內左右雙視圖（單窗口形態的雙窗對比）
        "newSplit" => {
            if let Some(app) = gio::Application::default()
                .and_then(|a| a.dynamic_cast::<gtk::Application>().ok())
            {
                let _ = make_pane(&app, win_id, true);
            }
        }
        // R62 fix：退出分屏——還原窗口 child 為 pane A webview，註銷 pane B，關同步
        "exitSplit" => {
            let pane_b_id = SPLIT_PANE.swap(0, Ordering::SeqCst);
            if pane_b_id == 0 {
                return;
            }
            if SYNC_ON.swap(false, Ordering::SeqCst) {
                let ids: Vec<u64> = wins().with(|ws| ws.borrow().iter().map(|w| w.id).collect());
                for id in ids {
                    push_js_to(id, "window.__kmlensSync = false;".to_string());
                }
            }
            if let (Some(pane_a), Some(win)) = (
                with_webview_win(win_id, |w| w.clone()),
                with_window_win(win_id, |w| w.clone()),
            ) {
                if let Some(paned) = win.child().and_then(|c| c.downcast::<gtk::Paned>().ok()) {
                    paned.set_end_child(None::<&gtk::Widget>);
                    paned.set_start_child(None::<&gtk::Widget>);
                    win.set_child(Some(&pane_a));
                }
            }
            wins().with(|ws| ws.borrow_mut().retain(|w| w.id != pane_b_id));
            ACTIVE_WIN.store(win_id, Ordering::SeqCst);
            eprintln!("[kmlens] 退出分屏：pane {pane_b_id} 註銷");
        }
        // R61/B2：視口同步全局開關（任一窗口切換，兩端同態）
        "syncSet" => {
            let on = msg.on == Some(1);
            SYNC_ON.store(on, Ordering::SeqCst);
            eprintln!("[kmlens] 視口同步：{}", if on { "開" } else { "關" });
            // 廣播新狀態到所有窗口；開啟時【僅觸發窗】上報當前視口讓他窗跟齊
            // （R62 fix：兩窗同時上報會互相覆蓋成交叉視口）
            let ids: Vec<u64> = wins().with(|ws| ws.borrow().iter().map(|w| w.id).collect());
            for id in ids {
                let report = if on && id == win_id {
                    " if (window.__kmlensSyncRep) window.__kmlensSyncRep();"
                } else {
                    ""
                };
                push_js_to(id, format!("window.__kmlensSync = {};{}", on, report));
            }
        }
        // R61/B2 + R62 fix：視口中繼——任意窗的 moveend 均可作源（拖哪窗哪窗跟），
        // 跟隨窗的 setView 回傳由內核 __kmlensSyncMuting 抑制，不再依賴焦點判定
        // （焦點追蹤在 WebView 內點擊時不可靠，曾致主屏拖動被丟棄=同步失效）
        "syncView" => {
            if !SYNC_ON.load(Ordering::SeqCst) {
                return;
            }
            let (lat, lng, z, b) = match (&msg.lat, &msg.lng, &msg.z, &msg.b) {
                (Some(la), Some(ln), Some(z), Some(b)) => (*la, *ln, *z, *b),
                _ => return,
            };
            let ids: Vec<u64> = wins().with(|ws| {
                ws.borrow().iter().filter(|w| w.id != win_id).map(|w| w.id).collect()
            });
            for id in ids {
                push_js_to(id, format!(
                    "window.__kmlensSyncApply && window.__kmlensSyncApply({{lat:{lat},lng:{lng},z:{z},b:{b}}})"
                ));
            }
        }
        other => eprintln!("[kmlens] 未知桥方法：{other}"),
    }
}

// ============ gscratchpad 同步（R29，契约 scratchpad-capture v1.2） ============

/// CLI 退出码 → 处置动作（契约 §5）。纯函数便于单测。
#[derive(Debug, PartialEq, Eq)]
enum CaptureAction {
    /// 同步成功：内核 STATUS 轻提示
    Synced,
    /// 服务不可达（exit 2）：静默降级，不弹错、不得直写数据目录
    Silent,
    /// 校验失败（exit 3）：内核 ERR 提示
    ErrUser,
    /// 落盘异常（exit 4）：内核 ERR 提示（带 stderr 原因）
    ErrDisk,
    /// 其余（exit 1 / 未知码 / 无退出码）：stderr 记录
    Log,
}

fn capture_exit_action(code: Option<i32>) -> CaptureAction {
    match code {
        Some(0) => CaptureAction::Synced,
        Some(2) => CaptureAction::Silent,
        Some(3) => CaptureAction::ErrUser,
        Some(4) => CaptureAction::ErrDisk,
        _ => CaptureAction::Log,
    }
}

/// CLI 输出 → 退出码处置（主线程）。
/// 实测结论（2026-12-03）：append 到不存在的 key 会自动建档（exit 0），故全程 append，
/// 无需记忆 create 状态、无跨进程首笔丢正文问题。
fn handle_capture_result(res: Result<std::process::Output, std::io::Error>) {
    let out = match res {
        Ok(o) => o,
        Err(e) => {
            // CLI 不存在等启动失败：契约 §6.3 静默降级
            eprintln!("[kmlens] gscratchpad 启动失败（静默降级）：{e}");
            return;
        }
    };
    match capture_exit_action(out.status.code()) {
        CaptureAction::Synced => {
            push_js("typeof STATUS === 'function' && STATUS('標註已同步 gscratchpad')".to_string())
        }
        CaptureAction::Silent => {
            eprintln!("[kmlens] gscratchpad 服務不可達（靜默降級，exit 2）")
        }
        CaptureAction::ErrUser => push_js(format!(
            "typeof ERR === 'function' && ERR({})",
            codec::json_quote("標註同步失敗：gscratchpad 校驗拒絕（exit 3）")
        )),
        CaptureAction::ErrDisk => push_js(format!(
            "typeof ERR === 'function' && ERR({})",
            codec::json_quote(&format!(
                "標註同步失敗：gscratchpad 落盤異常（exit 4）：{}",
                String::from_utf8_lossy(&out.stderr).trim()
            ))
        )),
        CaptureAction::Log => eprintln!("[kmlens] gscratchpad 意外退出碼 {:?}：{}",
            out.status.code(), String::from_utf8_lossy(&out.stderr).trim()),
    }
}

#[allow(deprecated)] // FileChooserNative 系列自 4.10 弃用，但仍是 portal 兼容最稳的选文件通道
fn show_open_dialog(win_id: u64) {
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
    native.connect_response(move |native, resp| {
        if resp == gtk::ResponseType::Accept {
            if let Some(file) = native.file() {
                if let Some(path) = file.path() {
                    open_path_to(win_id, &path, true);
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
        // R62：剥 query（分屏 pane B 以 ?pane=b 区分，路径取 ? 前段）
        Some(r) if !r.is_empty() && !r.contains("..") => r.split('?').next().unwrap_or(r).to_string(),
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

fn shim_js(recents_json_literal: &str, decorated: bool, proxy_json_literal: &str, sv_json_literal: &str) -> String {
    format!(
        r#"(function() {{
  /* R62：分屏 pane B（?pane=b）——DocumentStart 期挂 html class，40a CSS 收纳 chrome */
  if (location.search.indexOf('pane=b') > -1) {{
    try {{ document.documentElement.classList.add('kpane-b'); }} catch (e) {{}}
  }}
  window.__kmlensRecents = {recents};
  window.__kmlensDecorated = {decorated};
  window.__kmlensProxy = {proxy};
  window.__kmlensSvKeys = {svkeys};
  var send = function(o) {{
    try {{ window.webkit.messageHandlers.kmlensHost.postMessage(o); }} catch (e) {{}}
  }};
  window.KmlensHost = {{
    pickFile: function() {{ send({{m:'pickFile'}}); }},
    openExternalError: function(msg) {{ send({{m:'openExternalError', msg:String(msg == null ? '' : msg)}}); }},
    openExternal: function(url) {{ send({{m:'openExternal', msg:String(url == null ? '' : url)}}); }},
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
    setSvKeys: function(json) {{
      send({{m:'setSvKeys', json:String(json == null ? '' : json)}});
    }},
    getSvKeys: function() {{ return window.__kmlensSvKeys; }},
    getDecorated: function() {{ return window.__kmlensDecorated; }},
    exportSnapshot: function() {{ send({{m:'exportSnapshot'}}); }},
    reload: function() {{ send({{m:'reload'}}); }},
    copyText: function(t) {{ send({{m:'copyText', msg:String(t == null ? '' : t)}}); }},
    captureNote: function(key, title, page, text) {{
      send({{m:'captureNote', key:String(key == null ? '' : key), title:String(title == null ? '' : title),
             page:String(page == null ? '' : page), msg:String(text == null ? '' : text)}});
    }},
    saveNotes: function(json) {{
      send({{m:'saveNotes', json:String(json == null ? '' : json)}});
    }},
    saveEdits: function(json) {{
      send({{m:'saveEdits', json:String(json == null ? '' : json)}});
    }},
    newWindow: function() {{
      send({{m:'newWindow'}});
    }},
    newSplit: function() {{
      send({{m:'newSplit'}});
    }},
    exitSplit: function() {{
      send({{m:'exitSplit'}});
    }},
    syncSet: function(on) {{
      send({{m:'syncSet', on:on ? 1 : 0}});
    }},
    syncView: function(lat, lng, z, b) {{
      send({{m:'syncView', lat:Number(lat), lng:Number(lng), z:Number(z), b:Number(b)}});
    }}
  }};
}})();"#,
        recents = recents_json_literal,
        decorated = decorated,
        proxy = proxy_json_literal,
        svkeys = sv_json_literal
    )
}

#[cfg(test)]
mod tests_sidecar {
    use super::{read_sidecar_notes, sidecar_json_path};
    use std::path::Path;

    #[test]
    fn sidecar_path_strips_extension() {
        assert_eq!(
            sidecar_json_path(Path::new("/a/b/foo.kml")),
            Path::new("/a/b/foo.notes.json")
        );
        assert_eq!(
            sidecar_json_path(Path::new("/a/b/foo")),
            Path::new("/a/b/foo.notes.json")
        );
        assert_eq!(
            sidecar_json_path(Path::new("foo.tar.gz")),
            Path::new("foo.tar.notes.json")
        );
    }

    #[test]
    fn read_sidecar_valid_missing_invalid() {
        let dir = std::env::temp_dir().join(format!("kmlens-sidecar-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let kml = dir.join("t.kml");
        std::fs::write(&kml, "x").unwrap();
        // 無側車 → None
        assert!(read_sidecar_notes(kml.to_str().unwrap()).is_none());
        // 合法側車 → notes 數組序列化文本
        std::fs::write(
            sidecar_json_path(&kml),
            r#"{"version":1,"doc":"d","notes":[{"lat":1}]}"#,
        )
        .unwrap();
        assert_eq!(
            read_sidecar_notes(kml.to_str().unwrap()).unwrap(),
            r#"[{"lat":1}]"#
        );
        // notes 非數組 → None
        std::fs::write(sidecar_json_path(&kml), r#"{"notes":42}"#).unwrap();
        assert!(read_sidecar_notes(kml.to_str().unwrap()).is_none());
        // 非法 JSON → None
        std::fs::write(sidecar_json_path(&kml), "not-json").unwrap();
        assert!(read_sidecar_notes(kml.to_str().unwrap()).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}

#[cfg(test)]
mod tests_drop {
    use super::parse_uri_list;
    use std::path::PathBuf;

    #[test]
    fn single_and_multi() {
        assert_eq!(
            parse_uri_list("file:///tmp/a.kml\r\n"),
            vec![PathBuf::from("/tmp/a.kml")]
        );
        assert_eq!(
            parse_uri_list("file:///tmp/a.kml\r\nfile:///tmp/b.geojson\r\n"),
            vec![PathBuf::from("/tmp/a.kml"), PathBuf::from("/tmp/b.geojson")]
        );
    }

    #[test]
    fn percent_decode_and_ignores() {
        // percent-decode（中文文件名）
        assert_eq!(
            parse_uri_list("file:///tmp/%E6%B7%B1%E5%9C%B3.kml\r\n"),
            vec![PathBuf::from("/tmp/深圳.kml")]
        );
        // 非 file:// URI、注释行、空行、纯文本拖放全部忽略
        assert!(parse_uri_list("http://example.com/a.kml\r\n# comment\r\n\r\nhello").is_empty());
    }

    #[test]
    fn malformed_uri_skipped() {
        // 非法 URI（file:// 后无路径路径段）跳过不炸
        let v = parse_uri_list("file://\r\nfile:///tmp/ok.kml\r\n");
        assert_eq!(v, vec![PathBuf::from("/tmp/ok.kml")]);
    }
}

#[cfg(test)]
mod tests_sidecar_edits {
    use super::{read_sidecar_edits, sidecar_edits_path};
    use std::path::Path;

    #[test]
    fn edits_path_strips_extension() {
        assert_eq!(
            sidecar_edits_path(Path::new("/a/b/foo.kml")),
            Path::new("/a/b/foo.edits.json")
        );
        assert_eq!(
            sidecar_edits_path(Path::new("foo.tar.gz")),
            Path::new("foo.tar.edits.json")
        );
    }

    #[test]
    fn read_edits_valid_missing_invalid() {
        let dir = std::env::temp_dir().join(format!("kmlens-edits-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let kml = dir.join("t.kml");
        std::fs::write(&kml, "x").unwrap();
        // 無側車 → None
        assert!(read_sidecar_edits(kml.to_str().unwrap()).is_none());
        // 合法側車（edits 物件 + drawn 數組）→ 整物件文本
        std::fs::write(
            sidecar_edits_path(&kml),
            r#"{"version":1,"doc":"d","edits":{"A|point|1.0,2.0":{"name":"x"}},"drawn":[]}"#,
        )
        .unwrap();
        let got = read_sidecar_edits(kml.to_str().unwrap()).unwrap();
        assert!(got.contains(r#""edits""#) && got.contains(r#""drawn""#));
        // 非物件 → None
        std::fs::write(sidecar_edits_path(&kml), "[1,2]").unwrap();
        assert!(read_sidecar_edits(kml.to_str().unwrap()).is_none());
        // 非法 JSON → None
        std::fs::write(sidecar_edits_path(&kml), "{broken").unwrap();
        assert!(read_sidecar_edits(kml.to_str().unwrap()).is_none());
        // 空文件 → None
        std::fs::write(sidecar_edits_path(&kml), "").unwrap();
        assert!(read_sidecar_edits(kml.to_str().unwrap()).is_none());
    }
}

#[cfg(test)]
mod tests_capture {
    use super::{capture_exit_action, CaptureAction};

    #[test]
    fn exit_0_maps_to_synced() {
        assert_eq!(capture_exit_action(Some(0)), CaptureAction::Synced);
    }    #[test]
    fn exit_2_maps_to_silent() {
        assert_eq!(capture_exit_action(Some(2)), CaptureAction::Silent);
    }
    #[test]
    fn exit_3_maps_to_err_user() {
        assert_eq!(capture_exit_action(Some(3)), CaptureAction::ErrUser);
    }
    #[test]
    fn exit_4_maps_to_err_disk() {
        assert_eq!(capture_exit_action(Some(4)), CaptureAction::ErrDisk);
    }
    #[test]
    fn exit_1_and_unknown_map_to_log() {
        assert_eq!(capture_exit_action(Some(1)), CaptureAction::Log);
        assert_eq!(capture_exit_action(Some(7)), CaptureAction::Log);
        assert_eq!(capture_exit_action(None), CaptureAction::Log);
    }
}
