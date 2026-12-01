//! L2 栅格层：GeoTIFF/COG 与 MBTiles（raster）。
//!
//! 供给通道（内核零改动，全部走既有 kmlens:// scheme）：
//! - GeoTIFF/COG：gdalwarp → EPSG:4326 → gdal_translate PNG（Byte + scale，
//!   长边 >4096 降采样），注册进内存注册表，URL `kmlens://raster/<id>.png`，
//!   bounds 取 gdalinfo -json 的 wgs84Extent（缺则 cornerCoordinates），前端 L.imageOverlay。
//! - MBTiles：rusqlite 只读读 tiles 表，URL 模板 `kmlens://mbtiles/<id>/<z>/<x>/<y>.<ext>`，
//!   Google y ↔ TMS row 由宿主翻转；前端 L.tileLayer。
//!
//! 线程模型：注册表 Mutex 保护；MBTiles 每请求开只读连接（开连接开销可接受）。

use rusqlite::OpenFlags;
use serde_json::Value;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

/// 前端挂载描述（与 convert::Product::Raster 搭配，main.rs 生成挂载 JS）。
#[derive(Debug, Clone)]
pub enum RasterLayer {
    /// 单幅正射影像（EPSG:4326 PNG）。
    Image { url: String, bounds: [[f64; 2]; 2] },
    /// 瓦片层（本地 MBTiles，经 scheme 服务）。
    Tiles { url: String, min_zoom: u8, max_zoom: u8, bounds: Option<[[f64; 2]; 2]> },
    /// WMS 网络层（经 .qgs 图层进入）。
    Wms { url: String, layers: String, format: String, crs: String },
}

// ============ 资源注册表（scheme 供数） ============

pub enum RasterSource {
    Png(Vec<u8>),
    Mbtiles { path: PathBuf, ext: String },
}

static SOURCES: OnceLock<Mutex<HashMap<String, RasterSource>>> = OnceLock::new();
static SEQ: AtomicU64 = AtomicU64::new(0);

fn sources() -> &'static Mutex<HashMap<String, RasterSource>> {
    SOURCES.get_or_init(|| Mutex::new(HashMap::new()))
}

fn register(src: RasterSource) -> String {
    let id = format!("r{}", SEQ.fetch_add(1, Ordering::SeqCst));
    sources().lock().unwrap().insert(id.clone(), src);
    id
}

/// scheme 分发入口：`raster/<id>.png` 或 `mbtiles/<id>/<z>/<x>/<y>.<ext>`。
/// 返回 (数据, content-type)；None → 404。
pub fn serve(path: &str) -> Option<(Vec<u8>, String)> {
    let path = path.trim_start_matches('/');
    if let Some(rest) = path.strip_prefix("raster/") {
        let id = rest.trim_end_matches(".png");
        let map = sources().lock().unwrap();
        return match map.get(id)? {
            RasterSource::Png(data) => Some((data.clone(), "image/png".to_string())),
            _ => None,
        };
    }
    if let Some(rest) = path.strip_prefix("mbtiles/") {
        let segs: Vec<&str> = rest.split('/').collect();
        if segs.len() != 4 {
            return None;
        }
        let (id, z, x, y_ext) = (segs[0], segs[1], segs[2], segs[3]);
        let z: u32 = z.parse().ok()?;
        let x: u32 = x.parse().ok()?;
        let (y, ext) = y_ext.rsplit_once('.')?;
        let y: u32 = y.parse().ok()?;
        let ext = ext.to_ascii_lowercase();
        serve_mbtiles_tile(id, z, x, y, &ext)
    } else {
        None
    }
}

fn serve_mbtiles_tile(id: &str, z: u32, x: u32, y: u32, ext: &str) -> Option<(Vec<u8>, String)> {
    let (path, fmt) = {
        let map = sources().lock().unwrap();
        match map.get(id)? {
            RasterSource::Mbtiles { path, ext } => (path.clone(), ext.clone()),
            _ => return None,
        }
    };
    if ext != fmt {
        return None;
    }
    let conn = rusqlite::Connection::open_with_flags(
        &path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok()?;
    // Google/XYZ 的 y → TMS 行号翻转
    let tms_row = (1u64 << z.min(30)) - 1 - y as u64;
    let data: Vec<u8> = conn
        .query_row(
            "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?",
            rusqlite::params![z as i64, x as i64, tms_row as i64],
            |row| row.get(0),
        )
        .ok()?;
    let mime = match ext {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        _ => "application/octet-stream",
    };
    Some((data, mime.to_string()))
}

// ============ GeoTIFF / COG ============

/// GDAL 长边上限：超出则降采样，控制内存与 <img> 尺寸。
const MAX_PX: u32 = 4096;

pub fn load_geotiff(path: &Path) -> Result<RasterLayer, String> {
    let dir = std::env::temp_dir().join(format!("kmlens-tif-{}", std::process::id()));
    std::fs::create_dir_all(&dir).map_err(|e| format!("臨時目錄建立失敗：{e}"))?;
    let warped = dir.join("w.tif");
    let png = dir.join("w.png");

    let result = (|| {
        let ok = Command::new("gdalwarp")
            .arg("-t_srs").arg("EPSG:4326")
            .arg("-overwrite").arg("-of").arg("GTiff")
            .arg(path).arg(&warped)
            .output()
            .map_err(|e| format!("無法調用 gdalwarp：{e}（請安裝 gdal-bin）"))?;
        if !ok.status.success() {
            let err = String::from_utf8_lossy(&ok.stderr);
            return Err(format!("gdalwarp 失敗（未聲明座標系或其他）：{}", first_lines(err.trim(), 3)));
        }
        let info = gdalinfo_json(&warped)?;
        let bounds = bounds_from_info(&info)?;
        let (w, h) = size_from_info(&info);
        let mut cmd = Command::new("gdal_translate");
        cmd.arg("-of").arg("PNG").arg("-ot").arg("Byte").arg("-scale");
        if w.max(h) > MAX_PX {
            if w >= h {
                cmd.arg("-outsize").arg(MAX_PX.to_string()).arg("0");
            } else {
                cmd.arg("-outsize").arg("0").arg(MAX_PX.to_string());
            }
        }
        let ok = cmd.arg(&warped).arg(&png).output()
            .map_err(|e| format!("無法調用 gdal_translate：{e}"))?;
        if !ok.status.success() {
            let err = String::from_utf8_lossy(&ok.stderr);
            return Err(format!("PNG 轉換失敗：{}", first_lines(err.trim(), 3)));
        }
        let data = std::fs::read(&png).map_err(|e| format!("PNG 讀取失敗：{e}"))?;
        let id = register(RasterSource::Png(data));
        Ok(RasterLayer::Image {
            url: format!("kmlens://raster/{id}.png"),
            bounds,
        })
    })();

    let _ = std::fs::remove_file(&warped);
    let _ = std::fs::remove_file(&png);
    let _ = std::fs::remove_dir(&dir);
    result
}

fn gdalinfo_json(path: &Path) -> Result<Value, String> {
    let out = Command::new("gdalinfo").arg("-json").arg(path).output()
        .map_err(|e| format!("無法調用 gdalinfo：{e}（請安裝 gdal-bin）"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        return Err(format!("gdalinfo 失敗：{}", first_lines(err.trim(), 3)));
    }
    serde_json::from_slice(&out.stdout).map_err(|e| format!("gdalinfo 輸出解析失敗：{e}"))
}

/// wgs84Extent（Polygon ring，[lon,lat]）→ Leaflet bounds [[s,w],[n,e]]；
/// 缺 wgs84Extent 时回退 cornerCoordinates（upperLeft/lowerRight）。
fn bounds_from_info(info: &Value) -> Result<[[f64; 2]; 2], String> {
    if let Some(ring) = info
        .pointer("/wgs84Extent/coordinates/0")
        .and_then(|r| r.as_array())
    {
        let lon = |p: &Value| p[0].as_f64();
        let lat = |p: &Value| p[1].as_f64();
        let mut lons: Vec<f64> = ring.iter().filter_map(|p| lon(p)).collect();
        let mut lats: Vec<f64> = ring.iter().filter_map(|p| lat(p)).collect();
        if lons.len() >= 2 && lats.len() >= 2 {
            lons.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            lats.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            let (w, e) = (lons[0], lons[lons.len() - 1]);
            let (s, n) = (lats[0], lats[lats.len() - 1]);
            return Ok([[s, w], [n, e]]);
        }
    }
    if let (Some(ul), Some(lr)) = (
        info.pointer("/cornerCoordinates/upperLeft"),
        info.pointer("/cornerCoordinates/lowerRight"),
    ) {
        if let (Some(w), Some(n), Some(e), Some(s)) = (
            ul[0].as_f64(), ul[1].as_f64(), lr[0].as_f64(), lr[1].as_f64(),
        ) {
            return Ok([[s, w], [n, e]]);
        }
    }
    Err("gdalinfo 未提供範圍資訊（wgs84Extent / cornerCoordinates）".to_string())
}

fn size_from_info(info: &Value) -> (u32, u32) {
    let s = info.get("size").and_then(|v| v.as_array());
    (
        s.and_then(|a| a.first()).and_then(|v| v.as_u64()).unwrap_or(0) as u32,
        s.and_then(|a| a.get(1)).and_then(|v| v.as_u64()).unwrap_or(0) as u32,
    )
}

// ============ MBTiles（raster） ============

pub fn load_mbtiles(path: &Path) -> Result<RasterLayer, String> {
    let conn = rusqlite::Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(|e| format!("MBTiles 打開失敗：{e}"))?;
    let meta = |k: &str| -> Option<String> {
        conn.query_row(
            "SELECT value FROM metadata WHERE name = ?",
            rusqlite::params![k],
            |r| r.get(0),
        )
        .ok()
    };
    let fmt = meta("format").unwrap_or_else(|| "png".to_string());
    match fmt.as_str() {
        "png" | "jpg" | "jpeg" | "webp" => {}
        "pbf" | "mvt" => return Err("矢量 MBTiles（pbf/mvt）暫不支援，僅支援柵格瓦片".to_string()),
        other => return Err(format!("不支援的瓦片格式：{other}")),
    }
    let ext = if fmt == "jpeg" { "jpg".to_string() } else { fmt.clone() };
    let min_zoom = meta("minzoom").and_then(|v| v.parse().ok()).unwrap_or(0);
    let max_zoom = meta("maxzoom").and_then(|v| v.parse().ok()).unwrap_or(22);
    let bounds = meta("bounds").and_then(|b| parse_bounds(&b));

    let id = register(RasterSource::Mbtiles { path: path.to_path_buf(), ext: ext.clone() });
    Ok(RasterLayer::Tiles {
        url: format!("kmlens://mbtiles/{id}/{{z}}/{{x}}/{{y}}.{ext}"),
        min_zoom,
        max_zoom,
        bounds,
    })
}

/// "lon1,lat1,lon2,lat2" → [[s,w],[n,e]]。
fn parse_bounds(s: &str) -> Option<[[f64; 2]; 2]> {
    let v: Vec<f64> = s.split(',').filter_map(|x| x.trim().parse().ok()).collect();
    if v.len() != 4 {
        return None;
    }
    Some([[v[1], v[0]], [v[3], v[2]]])
}

fn first_lines(s: &str, n: usize) -> String {
    s.lines().take(n).collect::<Vec<_>>().join("；")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_bounds_lonlat() {
        assert_eq!(parse_bounds("113.9,22.5,114.1,22.7"), Some([[22.5, 113.9], [22.7, 114.1]]));
        assert_eq!(parse_bounds("bad"), None);
        assert_eq!(parse_bounds("1,2,3"), None);
    }

    #[test]
    fn serve_roundtrip_png_and_mbtiles() {
        // PNG 注册 → serve 取回
        let id = register(RasterSource::Png(vec![1, 2, 3, 4]));
        let (data, mime) = serve(&format!("raster/{id}.png")).expect("png 取回");
        assert_eq!(data, vec![1, 2, 3, 4]);
        assert_eq!(mime, "image/png");
        assert!(serve("raster/none.png").is_none());

        // MBTiles：google y 与 TMS 行翻转
        let dir = std::env::temp_dir().join(format!("kmlens-mbt-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("t.mbtiles");
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE metadata (name text, value text);
             CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
             INSERT INTO metadata VALUES ('format','png'), ('minzoom','5'), ('maxzoom','5');
             INSERT INTO tiles VALUES (5, 8, 20, x'ABCD');", // TMS 行 20（z=5 合法 0..31）
        ).unwrap();
        drop(conn);
        let layer = load_mbtiles(&db_path).expect("mbtiles 打开");
        let (url, min, max) = match &layer {
            RasterLayer::Tiles { url, min_zoom, max_zoom, .. } => (url.clone(), *min_zoom, *max_zoom),
            _ => panic!("应为 Tiles"),
        };
        assert_eq!((min, max), (5, 5));
        // url 形如 kmlens://mbtiles/rN/5/x/…png；google y = (2^5-1) - 20 = 11
        let rest = url.strip_prefix("kmlens://mbtiles/").unwrap();
        let id_tiles = rest.split('/').next().unwrap().to_string();
        let (data, mime) = serve(&format!("mbtiles/{id_tiles}/5/8/11.png")).expect("tile 取回");
        assert_eq!(data, vec![0xAB, 0xCD]);
        assert_eq!(mime, "image/png");
        assert!(serve(&format!("mbtiles/{id_tiles}/5/8/20.png")).is_none()); // 未翻转的 y 不存在
        let _ = std::fs::remove_dir_all(&dir);
    }
}
