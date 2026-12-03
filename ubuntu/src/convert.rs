//! 格式分发与转换层（L0 + L1 + L2 栅格 + L3 QGIS 工程）。
//!
//! 路由规则：
//! - 直接喂内核文本：kml / xml / txt / geojson / json / geojsonl / ndjson / jsonl
//!   （内核 `parseData` 按 `<` 前缀判 KML，按扩展名判 GeoJSONSeq，其余按 JSON）
//! - KMZ：zip 内按 KmzEntrySelector 语义选 doc.kml / 最大 .kml 条目，喂 KML 文本
//! - 矢量（gpkg / gpx / gml / topojson / esrijson / mif / mid / tab / sqlite / db /
//!   vrt / shp / zip / csv / wkt）：经系统 ogr2ogr 统一转 EPSG:4326 GeoJSON 后喂内核。
//!   GDAL 版本无关地覆盖 L1 全部格式，无需自写解析器。
//! - L2 栅格：tif/tiff（含 COG）走 raster::load_geotiff；mbtiles 走 raster::load_mbtiles
//! - L3：qgs / qgz 展开为图层清单（矢量→GDAL，栅格→L2，WMS→tileLayer）

use crate::codec::decode_text;
use crate::qgis::{self, QgsLayer};
use crate::raster::{self, RasterLayer};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;

/// KMZ 解压护栏（对齐 Android KmzExtractor）。
const MAX_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
const MAX_ENTRIES: usize = 512;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Route {
    Direct,
    Kmz,
    Gdal { csv_opts: bool },
    WktWrap,
    Tiff,
    Mbtiles,
    Qgis { zipped: bool },
}

/// 桌面端放行扩展名（Android 白名单 + L1 + L2/L3 扩展）。
pub const DESKTOP_EXTENSIONS: &[&str] = &[
    "kml", "kmz", "xml", "txt", "geojson", "json", "gpkg", "zip",
    "gpx", "csv", "geojsonl", "ndjson", "jsonl", "shp", "wkt",
    // L1（GDAL 适配）
    "gml", "topojson", "esrijson", "mif", "mid", "tab", "sqlite", "db", "vrt",
    // L2 栅格（tif 覆盖 COG）
    "tif", "tiff", "mbtiles",
    // L3 QGIS 工程
    "qgs", "qgz",
];

/// 按扩展名定路由。`x.shp.zip` 的扩展名是 `zip`，归 Gdal。
pub fn route(name: &str) -> Option<Route> {
    let ext = extension(name)?;
    Some(match ext.as_str() {
        "kml" | "xml" | "txt" | "geojson" | "json" | "geojsonl" | "ndjson" | "jsonl" => Route::Direct,
        "kmz" => Route::Kmz,
        "wkt" => Route::WktWrap,
        "csv" => Route::Gdal { csv_opts: true },
        "tif" | "tiff" => Route::Tiff,
        "mbtiles" => Route::Mbtiles,
        "qgs" => Route::Qgis { zipped: false },
        "qgz" => Route::Qgis { zipped: true },
        "gpkg" | "gpx" | "gml" | "topojson" | "esrijson" | "mif" | "mid" | "tab"
        | "sqlite" | "db" | "vrt" | "shp" | "zip" => Route::Gdal { csv_opts: false },
        _ => return None,
    })
}

fn extension(name: &str) -> Option<String> {
    let dot = name.rfind('.')?;
    if dot == 0 || dot == name.len() - 1 {
        return None;
    }
    Some(name[dot + 1..].to_ascii_lowercase())
}

pub fn allow(name: &str) -> bool {
    match extension(name) {
        Some(ext) => DESKTOP_EXTENSIONS.contains(&ext.as_str()),
        None => false,
    }
}

/// 一次打开的产出：喂给内核的文件名、载荷文本、原始路径（最近文件用）、可选提示。
pub struct Loaded {
    pub name: String,
    pub payload: String,
    pub path: String,
    pub note: Option<String>,
    /// QGIS 工程层的图层树可见性（R44 增强）；单文件恒 true。
    pub checked: bool,
}

/// 打开产物：矢量喂内核 `__onKmlensFile`，栅格由宿主挂 L.imageOverlay / L.tileLayer，
/// QGIS 工程展开为多个子产物。
pub enum Product {
    Vector(Loaded),
    Raster { name: String, layer: RasterLayer, path: String, note: Option<String> },
    Multi { path: String, items: Vec<Product>, note: Option<String> },
}

fn file_stem(name: &str) -> String {
    let dot = name.rfind('.').unwrap_or(name.len());
    name[..dot].to_string()
}

/// 总入口：路径 → Product。错误消息面向用户（经内核 ERR 显示）。
pub fn load_file(path: &Path) -> Result<Product, String> {
    let name = path
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .ok_or_else(|| "无效路径".to_string())?;
    if !allow(&name) {
        return Err(format!("不支持的文件类型：{name}"));
    }
    let path_str = path.to_string_lossy().into_owned();
    let r = route(&name).expect("allow 已过滤");
    match r {
        Route::Tiff => {
            let layer = raster::load_geotiff(path)?;
            Ok(Product::Raster { name: file_stem(&name), layer, path: path_str, note: None })
        }
        Route::Mbtiles => {
            let layer = raster::load_mbtiles(path)?;
            Ok(Product::Raster { name: file_stem(&name), layer, path: path_str, note: None })
        }
        Route::Qgis { zipped } => load_qgis_project(path, zipped, &name, path_str, &QgisLoadOpts::from_env()),
        _ => Ok(Product::Vector(load_routed(path, &name, r)?)),
    }
}

/// QGIS 工程 → Multi 产物：逐层分发（矢量 ogr / 栅格 gdal / WMS / delimitedtext）。
/// R44b：真实工程一文件多子层（QGIS 对 KML/GPKG 按子层各记一个 maplayer，
/// reming.qgz 210 个 KML 子层实际仅 11 个文件）——ogr 层按清洗后路径去重，
/// 同文件只读一次（内核全量读该文件，子层信息不丢失），checked 取「任一子层可见」。
/// QGZ 载入选项（R45：默认只载数据层，网络底图跳过；开关见 from_env）。
#[derive(Debug, Clone)]
pub struct QgisLoadOpts {
    /// 载入网络底图层（WMS / XYZ）。默认 false：内核自带 7 底图按钮覆盖此需求，
    /// R45 评估实证 QGZ 网络底图挂载不可见（ming 29 层）且浪费瓦片请求。
    pub basemap: bool,
    /// 本地栅格（gdal）大小阈值（字节）：超过跳过并提示，0 = 不限。
    /// 默认 50MB——reming 381MB GeoTIFF 全量解码 31.5s 期间零反馈，观感=打不开。
    pub raster_max_bytes: u64,
}

impl Default for QgisLoadOpts {
    fn default() -> Self {
        QgisLoadOpts { basemap: false, raster_max_bytes: 50 * 1024 * 1024 }
    }
}

impl QgisLoadOpts {
    /// 环境变量：KMLENS_QGIS_BASEMAP=1 开启网络底图载入；
    /// KMLENS_QGIS_RASTER_MAX=<MB> 调整栅格阈值（0 不限）。
    pub fn from_env() -> Self {
        let mut o = Self::default();
        if std::env::var("KMLENS_QGIS_BASEMAP").as_deref() == Ok("1") {
            o.basemap = true;
        }
        if let Ok(v) = std::env::var("KMLENS_QGIS_RASTER_MAX") {
            if let Ok(mb) = v.trim().parse::<u64>() {
                o.raster_max_bytes = mb.saturating_mul(1024 * 1024);
            }
        }
        o
    }
}

fn load_qgis_project(path: &Path, zipped: bool, name: &str, path_str: String, opts: &QgisLoadOpts) -> Result<Product, String> {
    let xml = qgis::read_project(path, zipped)?;
    let base = path.parent().map(|p| p.to_path_buf()).unwrap_or_else(|| PathBuf::from("."));
    let layers = qgis::parse_layers(&xml);
    if layers.is_empty() {
        return Err(format!("{name}：未找到可用的圖層（maplayer）"));
    }
    let mut items: Vec<Product> = Vec::new();
    let mut errors: Vec<String> = Vec::new();
    let mut basemap_skipped: usize = 0;
    let mut seen: std::collections::HashMap<PathBuf, usize> = std::collections::HashMap::new();
    for l in &layers {
        /* R45：WMS/XYZ 网络底图默认跳过（basemap 开关开启才载入） */
        if l.provider == "wms" && !opts.basemap {
            basemap_skipped += 1;
            continue;
        }
        if l.provider == "ogr" {
            if let Some(&idx) = seen.get(&l.path) {
                /* 同文件多子层：checked 任一可见即显示；首层名已定，跳过重复读取 */
                if l.checked {
                    if let Some(Product::Vector(ld)) = items.get_mut(idx) {
                        ld.checked = true;
                    }
                }
                continue;
            }
        }
        match resolve_qgis_layer(l, &base, opts) {
            Ok(p) => {
                if l.provider == "ogr" {
                    seen.insert(l.path.clone(), items.len());
                }
                items.push(p);
            }
            Err(e) => errors.push(format!("[{}] {e}", l.name)),
        }
    }
    if items.is_empty() {
        return Err(format!("{name}：{layers_len} 層全部失敗：{errs}", layers_len = layers.len(), errs = errors.join("；")));
    }
    /* R44b：真实工程未载入列表可达百条，toast 只列前 5 条 */
    let err_note = if errors.len() > 5 {
        format!("{}；等 {} 項", errors[..5].join("；"), errors.len())
    } else {
        errors.join("；")
    };
    let mut note = if errors.is_empty() {
        format!("已載入 {} / {} 層", items.len(), layers.len())
    } else {
        format!("已載入 {} / {} 層；未載入：{}", items.len(), layers.len(), err_note)
    };
    if basemap_skipped > 0 {
        note.push_str(&format!(
            "；網絡底圖 {} 層未載入（KMLENS_QGIS_BASEMAP=1 開啟，或用底欄按鈕切換內置底圖）",
            basemap_skipped
        ));
    }
    Ok(Product::Multi { path: path_str, items, note: Some(note) })
}

/// 单个 QGIS 图层 → Product（矢量 / 栅格 / WMS / delimitedtext）。
fn resolve_qgis_layer(l: &QgsLayer, base: &Path, opts: &QgisLoadOpts) -> Result<Product, String> {
    match l.provider.as_str() {
        "ogr" => {
            let p = qgis::resolve_path(&l.path, base)?;
            /* R44b：display 用文件 stem（去重后一个文件对应多个 QGIS 子层，
               取任一子层名会误导；文件名中立且与树/最近文件一致） */
            let stem = p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let display = format!("{stem}.geojson");
            Ok(Product::Vector(load_ogr(&p, &display, l.checked)?))
        }
        "gdal" => {
            let p = qgis::resolve_path(&l.path, base)?;
            /* R45：大栅格阈值——全量解码耗时与体积线性相关（381MB tif 31.5s），超限跳过 */
            if opts.raster_max_bytes > 0 {
                if let Ok(m) = std::fs::metadata(&p) {
                    if m.len() > opts.raster_max_bytes {
                        let mb = m.len() as f64 / 1048576.0;
                        let cap = opts.raster_max_bytes as f64 / 1048576.0;
                        let mb_s = if mb >= 1.0 { format!("{mb:.0}") } else { format!("{mb:.1}") };
                        let cap_s = if cap >= 1.0 { format!("{cap:.0}") } else { format!("{cap:.1}") };
                        return Err(format!("柵格 {mb_s}MB 超過 {cap_s}MB 閾值（KMLENS_QGIS_RASTER_MAX=<MB> 調整）"));
                    }
                }
            }
            let fname = p.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let layer = match route(&fname) {
                Some(Route::Tiff) => raster::load_geotiff(&p)?,
                Some(Route::Mbtiles) => raster::load_mbtiles(&p)?,
                _ => return Err(format!("暫不支援的柵格格式：{fname}")),
            };
            Ok(Product::Raster { name: l.name.clone(), layer, path: p.to_string_lossy().into_owned(), note: None })
        }
        "wms" => {
            /* R44b：QGIS 的 XYZ 层 provider 也记 wms，datasource 为 query 形态 */
            let layer = if l.datasource.to_ascii_lowercase().contains("type=xyz") {
                qgis::parse_xyz(&l.datasource)?
            } else {
                qgis::parse_wms(&l.datasource)?
            };
            Ok(Product::Raster { name: l.name.clone(), layer, path: String::new(), note: None })
        }
        "delimitedtext" => {
            let p = qgis::parse_delimitedtext(&l.datasource)
                .ok_or_else(|| format!("暫不支援的資料源：{}", l.datasource))?;
            let display = format!("{}.geojson", l.name);
            Ok(Product::Vector(load_ogr(&p, &display, l.checked)?))
        }
        other => Err(format!("暫不支援提供程序 {other}")),
    }
}

/// 按源文件扩展名路由的矢量层加载（QGIS ogr 层用），内核显示名由 display 指定。
fn load_ogr(path: &Path, display: &str, checked: bool) -> Result<Loaded, String> {
    let fname = path
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .ok_or_else(|| "无效路径".to_string())?;
    let r = route(&fname).ok_or_else(|| format!("暫不支援的矢量格式：{fname}"))?;
    let mut loaded = load_routed(path, &fname, r)?;
    loaded.name = display.to_string();
    loaded.checked = checked;
    Ok(loaded)
}

/// 按既有路由执行读取/转换（name 用于错误消息与 feed_name）。
fn load_routed(path: &Path, name: &str, r: Route) -> Result<Loaded, String> {
    let path_str = path.to_string_lossy().into_owned();
    match r {
        Route::Direct => {
            let bytes = std::fs::read(path).map_err(|e| format!("无法读取 {name}：{e}"))?;
            let (text, charset) = decode_text(&bytes);
            let note = note_charset(name, charset);
            Ok(Loaded { name: name.to_string(), payload: text, path: path_str, note, checked: true })
        }
        Route::Kmz => {
            let bytes = std::fs::read(path).map_err(|e| format!("无法读取 {name}：{e}"))?;
            let (_, text) = extract_kmz(&bytes)?;
            Ok(Loaded { name: name.to_string(), payload: text, path: path_str, note: None, checked: true })
        }
        Route::WktWrap => {
            let bytes = std::fs::read(path).map_err(|e| format!("无法读取 {name}：{e}"))?;
            let (text, _) = decode_text(&bytes);
            let r2 = convert_wkt(name, &text)?;
            let note = combine_notes(&[r2.note, count_note(&r2.payload)]);
            Ok(Loaded {
                name: feed_name(name),
                payload: r2.payload,
                path: path_str,
                note,
                checked: true,
            })
        }
        Route::Gdal { csv_opts } => {
            let r2 = convert_gdal(path, csv_opts)?;
            let note = combine_notes(&[r2.note, count_note(&r2.payload)]);
            Ok(Loaded {
                name: feed_name(name),
                payload: r2.payload,
                path: path_str,
                note,
                checked: true,
            })
        }
        Route::Tiff | Route::Mbtiles | Route::Qgis { .. } => {
            unreachable!("栅格与 QGIS 路由在 load_file 分层处理")
        }
    }
}

fn count_note(payload: &str) -> Option<String> {
    count_features(payload).map(|n| format!("已載入 {n} 要素"))
}

fn combine_notes(notes: &[Option<String>]) -> Option<String> {
    let joined: Vec<&str> = notes.iter().flatten().map(|s| s.as_str()).collect();
    if joined.is_empty() { None } else { Some(joined.join("，")) }
}

/// GDAL 路线的产物名：保留原名主体 + `.geojson`（内核按 JSON 解析）。
fn feed_name(name: &str) -> String {
    format!("{}.geojson", file_stem(name))
}

fn note_charset(name: &str, charset: &str) -> Option<String> {
    if charset == "UTF-8" { None } else { Some(format!("{name}：{charset} 解碼")) }
}

// ============ KMZ ============

/// 返回 (条目名, KML 文本)。选择逻辑对齐 KmzEntrySelector：
/// 优先 basename 恰为 doc.kml，否则 .kml 条目中取最大。
pub fn extract_kmz(bytes: &[u8]) -> Result<(String, String), String> {
    let reader = std::io::Cursor::new(bytes);
    let mut zip = zip::ZipArchive::new(reader).map_err(|e| format!("KMZ 打開失敗：{e}"))?;
    if zip.len() > MAX_ENTRIES {
        return Err(format!("KMZ 條目數超過 {MAX_ENTRIES}"));
    }
    let mut best: Option<(String, u64)> = None;
    for i in 0..zip.len() {
        let entry = zip.by_index(i).map_err(|e| format!("KMZ 條目讀取失敗：{e}"))?;
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().to_string();
        let base = name.rsplit('/').next().unwrap_or(&name).to_ascii_lowercase();
        if !base.ends_with(".kml") {
            continue;
        }
        let size = entry.size();
        if size > MAX_ENTRY_BYTES {
            return Err(format!("KMZ 條目過大：{name}"));
        }
        let better = match &best {
            None => true,
            Some((cur, cur_size)) => {
                let cur_base = cur.rsplit('/').next().unwrap_or(cur).to_ascii_lowercase();
                if cur_base == "doc.kml" {
                    false
                } else if base == "doc.kml" {
                    true
                } else {
                    size > *cur_size
                }
            }
        };
        if better {
            best = Some((name, size));
        }
    }
    let (sel, _) = best.ok_or_else(|| "KMZ 內沒有可用的 .kml 條目".to_string())?;
    let mut entry = zip.by_name(&sel).map_err(|e| format!("KMZ 條目讀取失敗：{e}"))?;
    let mut data = Vec::with_capacity(entry.size() as usize);
    entry.read_to_end(&mut data).map_err(|e| format!("KMZ 解壓失敗：{e}"))?;
    let (text, _) = decode_text(&data);
    Ok((sel, text))
}

// ============ GDAL（ogr2ogr 子进程）============

/// CSV 驱动 open options（对齐 Android CsvConverter 的列名嗅探语义）。
/// 注意：GDAL 3.10+ 已把 WKT 列探测选项更名为 `GEOM_POSSIBLE_NAMES`。
pub const CSV_OPEN_OPTIONS: &[&str] = &[
    "X_POSSIBLE_NAMES=lon,LON,long,longitude,Longitude,x,X,east,easting",
    "Y_POSSIBLE_NAMES=lat,LAT,latitude,Latitude,y,Y,north,northing",
    "GEOM_POSSIBLE_NAMES=wkt,WKT,geom,geometry,the_geom,shape,GEOMETRY",
    "KEEP_GEOM_COLUMNS=NO",
];

/// GDAL 转换结果：载荷 + 可选提示（无 CRS 降级等）。
pub struct GdalResult {
    pub payload: String,
    pub note: Option<String>,
}

/// ogr2ogr → EPSG:4326 GeoJSON。多图层源（如 GPKG 的点+线）逐层转换后合并为
/// 单个 FeatureCollection，并给每个要素注入 `layer` 属性（供内核命名启发式使用）。
/// 图层未声明坐标系时不做重投影（对齐 Android ShpSidecar「默认 4326 + 提示」纪律）。
/// zip 直开失败时回退 /vsizip/ 包内首个 .shp（generic zip 形态 shapefile）。
pub fn convert_gdal(input: &Path, csv_opts: bool) -> Result<GdalResult, String> {
    let (target, layers) = match list_layers(input) {
        Ok(r) => (input.to_path_buf(), r),
        Err(e) => {
            let is_zip = input
                .extension()
                .map(|x| x.eq_ignore_ascii_case("zip"))
                .unwrap_or(false);
            if !is_zip {
                return Err(e);
            }
            let inner = first_shp_in_zip(input)?;
            let vsi = PathBuf::from(format!("/vsizip/{}{}", input.display(), inner));
            let layers = list_layers(&vsi)?;
            (vsi, layers)
        }
    };
    let mut features: Vec<serde_json::Value> = Vec::new();
    let mut errors: Vec<String> = Vec::new();
    let mut no_crs = false;
    for (layer, has_crs) in &layers {
        if !has_crs {
            no_crs = true;
        }
        match ogr2ogr_layer(&target, Some(layer), *has_crs, csv_opts) {
            Ok(text) => {
                if let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) {
                    if let Some(feats) = v.get("features").and_then(|f| f.as_array()) {
                        for mut feat in feats.clone() {
                            inject_layer(&mut feat, layer);
                            features.push(feat);
                        }
                    }
                }
            }
            Err(e) => errors.push(format!("[{layer}] {e}")),
        }
    }
    if features.is_empty() {
        return Err(format!(
            "GDAL 轉換失敗（{} 層均無輸出）：{}",
            layers.len(),
            first_lines(&errors.join("；"), 3)
        ));
    }
    let note = if no_crs {
        Some("部分圖層未聲明座標系，已按原始座標處理".to_string())
    } else {
        None
    };
    let fc = serde_json::json!({ "type": "FeatureCollection", "features": features });
    Ok(GdalResult { payload: fc.to_string(), note })
}

/// zip 包内首个 .shp 条目（以 '/' 开头的归档内路径）。
fn first_shp_in_zip(zip_path: &Path) -> Result<String, String> {
    let bytes = std::fs::read(zip_path).map_err(|e| format!("無法讀取 zip：{e}"))?;
    let reader = std::io::Cursor::new(&bytes);
    let mut zip = zip::ZipArchive::new(reader).map_err(|e| format!("zip 打開失敗：{e}"))?;
    for i in 0..zip.len() {
        let entry = zip.by_index(i).map_err(|e| format!("zip 條目讀取失敗：{e}"))?;
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().to_string();
        let base = name.rsplit('/').next().unwrap_or(&name).to_ascii_lowercase();
        if base.ends_with(".shp") {
            return Ok(format!("/{name}"));
        }
    }
    Err("壓縮包內未找到 shapefile（.shp）".to_string())
}

/// 列出数据源图层名与是否声明了坐标系（GDAL 3.7+ 的 `ogrinfo -json`）。
fn list_layers(input: &Path) -> Result<Vec<(String, bool)>, String> {
    let out = Command::new("ogrinfo")
        .arg("-json")
        .arg(input)
        .output()
        .map_err(|e| format!("無法調用 ogrinfo：{e}（請安裝 gdal-bin）"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        return Err(format!("GDAL 打開失敗：{}", first_lines(err.trim(), 3)));
    }
    let v: serde_json::Value = serde_json::from_slice(&out.stdout)
        .map_err(|e| format!("ogrinfo 輸出解析失敗：{e}"))?;
    let layers = v
        .get("layers")
        .and_then(|l| l.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|l| {
                    let name = l.get("name")?.as_str()?.to_string();
                    let has_crs = l
                        .get("geometryFields")
                        .and_then(|g| g.as_array())
                        .and_then(|g| g.first())
                        .map(|g| {
                            g.get("coordinateSystem")
                                .map(|c| !c.is_null())
                                .unwrap_or(false)
                        })
                        .unwrap_or(false);
                    Some((name, has_crs))
                })
                .collect()
        })
        .unwrap_or_default();
    Ok(layers)
}

/// 单层（或未列层）转换：ogr2ogr → stdout GeoJSON 文本。
/// `has_crs` 为假时不传 -t_srs（无声明坐标系，避免 GDAL 硬失败）。
fn ogr2ogr_layer(
    input: &Path,
    layer: Option<&str>,
    has_crs: bool,
    csv_opts: bool,
) -> Result<String, String> {
    let mut cmd = Command::new("ogr2ogr");
    cmd.arg("-f").arg("GeoJSON")
        .arg("/vsistdout/")
        .arg(input);
    if let Some(l) = layer {
        cmd.arg(l);
    }
    if has_crs {
        cmd.arg("-t_srs").arg("EPSG:4326");
    }
    cmd.arg("-q");
    if csv_opts {
        for oo in CSV_OPEN_OPTIONS {
            cmd.arg("-oo").arg(oo);
        }
    }
    let out = cmd.output().map_err(|e| format!("無法調用 ogr2ogr：{e}（請安裝 gdal-bin）"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        return Err(first_lines(err.trim(), 3));
    }
    String::from_utf8(out.stdout)
        .map(|s| s.trim().to_string())
        .map_err(|_| "GDAL 輸出不是合法 UTF-8".to_string())
}

/// 给要素属性注入 layer 名（无 properties 或非对象时跳过）。
fn inject_layer(feat: &mut serde_json::Value, layer: &str) {
    if let Some(props) = feat.get_mut("properties").and_then(|p| p.as_object_mut()) {
        props.entry("layer".to_string()).or_insert(serde_json::Value::String(layer.to_string()));
    }
}

fn first_lines(s: &str, n: usize) -> String {
    s.lines().take(n).collect::<Vec<_>>().join("；")
}

/// GeoJSON 要素计数；解析失败或超大载荷返回 None（不影响喂入）。
pub fn count_features(geojson: &str) -> Option<usize> {
    let v: serde_json::Value = serde_json::from_str(geojson).ok()?;
    v.get("features")?.as_array().map(|a| a.len())
}

// ============ .wkt → CSV 包装 ============

/// WKT 关键字（对齐 WktParser 的「无关键字行忽略」纪律）。
const WKT_KEYWORDS: &[&str] = &[
    "POINT", "LINESTRING", "POLYGON", "MULTIPOINT", "MULTILINESTRING", "MULTIPOLYGON", "GEOMETRYCOLLECTION",
];

fn line_wkt_body(line: &str) -> Option<&str> {
    let t = line.trim();
    if t.is_empty() {
        return None;
    }
    // 容忍「id<TAB>WKT」前缀形态（WktParser.convertFile 语义）
    let body = match t.split_once('\t') {
        Some((_, after)) => after.trim(),
        None => t,
    };
    let head = body.split(['(', ' ']).next().unwrap_or("").to_ascii_uppercase();
    if WKT_KEYWORDS.iter().any(|k| head == *k) {
        Some(body)
    } else {
        None
    }
}

/// 把逐行 WKT 文本包装成单列 WKT 的 CSV 临时文件，交给 GDAL CSV 驱动转换。
pub fn convert_wkt(name: &str, text: &str) -> Result<GdalResult, String> {
    let rows: Vec<&str> = text.lines().filter_map(line_wkt_body).collect();
    if rows.is_empty() {
        return Err(format!("{name}：沒有可解析的 WKT 幾何行"));
    }
    let mut csv = String::from("wkt\n");
    for body in &rows {
        // RFC4180：含逗号的 WKT 必须带引号；内部引号翻倍
        csv.push('"');
        csv.push_str(&body.replace('"', "\"\""));
        csv.push_str("\"\n");
    }
    let mut tmp = std::env::temp_dir();
    tmp.push(format!("kmlens-wkt-{}-{}.csv", std::process::id(), file_stem(name)));
    std::fs::write(&tmp, csv).map_err(|e| format!("WKT 臨時檔寫入失敗：{e}"))?;
    let result = convert_gdal(&tmp, true);
    let _ = std::fs::remove_file(&tmp);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qgis_dedupes_ogr_layers_by_path() {
        /* R44b：真实工程一文件多子层（KML/GPKG），同路径只读一次、checked 任一可见 */
        let tmp = std::env::temp_dir().join(format!("kmlens-dedupe-{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let kml = r#"<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>t</name>
<Placemark><name>P1</name><Point><coordinates>114.0,22.5,0</coordinates></Point></Placemark>
</Document></kml>"#;
        std::fs::write(tmp.join("a.kml"), kml).unwrap();
        let qgs = format!(
            r#"<qgis><projectlayers>
<maplayer><id>i1</id><layername>子層甲</layername><provider encoding="UTF-8">ogr</provider><datasource>{p}|layername=甲</datasource></maplayer>
<maplayer><id>i2</id><layername>子層乙</layername><provider>ogr</provider><datasource>{p}|layername=乙</datasource></maplayer>
</projectlayers></qgis>"#,
            p = tmp.join("a.kml").to_string_lossy()
        );
        let f = tmp.join("p.qgs");
        std::fs::write(&f, &qgs).unwrap();
        match load_file(&f).unwrap() {
            Product::Multi { items, note, .. } => {
                assert_eq!(items.len(), 1, "同文件兩子層應去重為一");
                if let Product::Vector(ld) = &items[0] {
                    assert_eq!(ld.checked, true, "任一子層可見即顯示");
                } else {
                    panic!("應為 Vector");
                }
                assert!(note.unwrap().starts_with("已載入 1 / 2 層"));
            }
            other => panic!("應為 Multi"),
        }
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn qgis_basemap_toggle_and_raster_threshold() {
        /* R45：QGZ 默认只载数据层——WMS/XYZ 网络底图跳过并在 note 计数；
           KMLENS_QGIS_BASEMAP=1 开启后载入；gdal 阈值超限跳过 */
        let tmp = std::env::temp_dir().join(format!("kmlens-basemap-{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let qgs = r#"<qgis><projectlayers>
<maplayer><id>i1</id><layername>點</layername><provider>ogr</provider><datasource>DS_OGR</datasource></maplayer>
<maplayer><id>i2</id><layername>網絡</layername><provider>wms</provider><datasource>WMS;url=https://example.com/wms;layers=probe;styles=;format=image/png;crs=EPSG:4326</datasource></maplayer>
<maplayer><id>i3</id><layername>大柵格</layername><provider>gdal</provider><datasource>DS_BIG</datasource></maplayer>
</projectlayers></qgis>"#;
        let kml = r#"<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>t</name>
<Placemark><name>P1</name><Point><coordinates>114.0,22.5,0</coordinates></Point></Placemark>
</Document></kml>"#;
        std::fs::write(tmp.join("a.kml"), kml).unwrap();
        std::fs::write(tmp.join("big.tif"), vec![0u8; 2048]).unwrap();
        let qgs_p = tmp.join("p.qgs");
        let qgs2 = qgs.replace("DS_OGR", "DS_OGR").replace("DS_BIG", "DS_BIG");
        /* 路径在 XML 里原样替换为绝对路径 */
        let qgs2 = qgs2.replace("DS_OGR", &tmp.join("a.kml").to_string_lossy());
        let qgs2 = qgs2.replace("DS_BIG", &tmp.join("big.tif").to_string_lossy());
        std::fs::write(&qgs_p, qgs2).unwrap();

        /* 默认：底图跳过 + 大栅格（阈值压到 1KB 测试）跳过 */
        let opts = QgisLoadOpts { basemap: false, raster_max_bytes: 1024 }; /* 2048B > 1KB */
        match load_qgis_project(&qgs_p, false, "p.qgs", String::new(), &opts).unwrap() {
            Product::Multi { items, note, .. } => {
                let kinds: Vec<&str> = items.iter().map(|i| match i {
                    Product::Vector(_) => "vector",
                    Product::Raster { .. } => "raster",
                    Product::Multi { .. } => "multi",
                }).collect();
                assert_eq!(kinds, vec!["vector"], "僅剩數據矢量層");
                let n = note.unwrap();
                assert!(n.contains("已載入 1 / 3 層"), "note={n}");
                assert!(n.contains("網絡底圖 1 層未載入"), "note={n}");
                assert!(n.contains("超過") && n.contains("閾值"), "note={n}");
            }
            other => panic!("應為 Multi"),
        }

        /* 开关开启 + 阈值 0 不限：WMS 载入、栅格保留 */
        let opts2 = QgisLoadOpts { basemap: true, raster_max_bytes: 0 };
        match load_qgis_project(&qgs_p, false, "p.qgs", String::new(), &opts2).unwrap() {
            Product::Multi { items, note, .. } => {
                /* 2 = ogr + wms（big.tif 非法 tif 由 gdalwarp 報錯，與本測試無關） */
                assert_eq!(items.len(), 2, "底圖開啟應載 WMS");
                let n = note.unwrap();
                assert!(!n.contains("網絡底圖"), "note={n}");
            }
            other => panic!("應為 Multi"),
        }
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn route_mapping() {
        assert_eq!(route("a.KML"), Some(Route::Direct));
        assert_eq!(route("a.geojsonl"), Some(Route::Direct));
        assert_eq!(route("a.kmz"), Some(Route::Kmz));
        assert_eq!(route("a.wkt"), Some(Route::WktWrap));
        assert_eq!(route("a.csv"), Some(Route::Gdal { csv_opts: true }));
        assert_eq!(route("a.gpkg"), Some(Route::Gdal { csv_opts: false }));
        assert_eq!(route("x.shp.zip"), Some(Route::Gdal { csv_opts: false }));
        assert_eq!(route("a.tif"), Some(Route::Tiff));
        assert_eq!(route("a.TIFF"), Some(Route::Tiff));
        assert_eq!(route("a.mbtiles"), Some(Route::Mbtiles));
        assert_eq!(route("a.qgs"), Some(Route::Qgis { zipped: false }));
        assert_eq!(route("a.qgz"), Some(Route::Qgis { zipped: true }));
        assert_eq!(route("a.exe"), None);
        assert_eq!(route("noext"), None);
        assert_eq!(route(".hidden"), None);
    }

    #[test]
    fn allow_list() {
        assert!(allow("a.tab"));
        assert!(allow("a.sqlite"));
        assert!(allow("a.mif"));
        assert!(!allow("a.exe"));
        assert!(!allow("a"));
    }

    #[test]
    fn feed_name_keeps_stem() {
        assert_eq!(feed_name("深圳.gpkg"), "深圳.geojson");
        assert_eq!(feed_name("x.shp.zip"), "x.shp.geojson");
    }

    #[test]
    fn wkt_body_detects_keywords() {
        assert_eq!(line_wkt_body("POINT (1 2)"), Some("POINT (1 2)"));
        assert_eq!(line_wkt_body("1\tPOINT (1 2)"), Some("POINT (1 2)"));
        assert_eq!(line_wkt_body("multipolygon EMPTY"), Some("multipolygon EMPTY"));
        assert_eq!(line_wkt_body("hello world"), None);
        assert_eq!(line_wkt_body(""), None);
    }

    #[test]
    fn kmz_picks_doc_kml() {
        // 用 zip crate 现造一个 KMZ：doc.kml 与另一个更大的 .kml
        let mut buf = std::io::Cursor::new(Vec::new());
        {
            let mut w = zip::ZipWriter::new(&mut buf);
            let opts: zip::write::FileOptions<'_, ()> = zip::write::FileOptions::default();
            w.start_file("layers/other.kml", opts).unwrap();
            std::io::Write::write_all(&mut w, b"<kml></kml>").unwrap();
            w.start_file("doc.kml", opts).unwrap();
            std::io::Write::write_all(&mut w, b"<kml><name>doc</name></kml>").unwrap();
            w.finish().unwrap();
        }
        let bytes = buf.into_inner();
        let (sel, text) = extract_kmz(&bytes).unwrap();
        assert!(sel.ends_with("doc.kml"));
        assert!(text.contains("doc"));
    }

    #[test]
    fn kmz_falls_back_to_largest() {
        let mut buf = std::io::Cursor::new(Vec::new());
        {
            let mut w = zip::ZipWriter::new(&mut buf);
            let opts: zip::write::FileOptions<'_, ()> = zip::write::FileOptions::default();
            w.start_file("small.kml", opts).unwrap();
            std::io::Write::write_all(&mut w, b"<kml>a</kml>").unwrap();
            w.start_file("big.kml", opts).unwrap();
            std::io::Write::write_all(&mut w, b"<kml>bbbbbbbbbbbbbbbbbbbb</kml>").unwrap();
            w.finish().unwrap();
        }
        let (sel, _) = extract_kmz(&buf.into_inner()).unwrap();
        assert!(sel.ends_with("big.kml"));
    }

    #[test]
    fn kmz_rejects_no_kml() {
        let mut buf = std::io::Cursor::new(Vec::new());
        {
            let mut w = zip::ZipWriter::new(&mut buf);
            let opts: zip::write::FileOptions<'_, ()> = zip::write::FileOptions::default();
            w.start_file("readme.txt", opts).unwrap();
            std::io::Write::write_all(&mut w, b"nope").unwrap();
            w.finish().unwrap();
        }
        assert!(extract_kmz(&buf.into_inner()).is_err());
    }
}

