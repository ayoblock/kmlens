//! L3：QGIS 工程（.qgs 明文 XML / .qgz zip 归档）图层清单导入。
//!
//! 只做「图层清单级」导入（见立项评估）：逐 `<maplayer>` 取 layername / provider /
//! datasource，矢量层走既有 GDAL 路径、栅格层走 L2 路径、WMS 走 tileLayer.wms。
//! 不追求符号系统/标注/布局保真。相对路径基于工程文件所在目录解析。

use crate::codec::decode_text;
use std::io::Read;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct QgsLayer {
    pub name: String,
    pub provider: String,
    pub datasource: String,
}

/// 读工程 XML：.qgz 先解包取首个 .qgs 条目，.qgs 直读。
pub fn read_project(path: &Path, zipped: bool) -> Result<String, String> {
    if !zipped {
        let bytes = std::fs::read(path).map_err(|e| format!("無法讀取 {path:?}：{e}"))?;
        let (text, _) = decode_text(&bytes);
        return Ok(text);
    }
    let bytes = std::fs::read(path).map_err(|e| format!("無法讀取 {path:?}：{e}"))?;
    let reader = std::io::Cursor::new(&bytes);
    let mut zip = zip::ZipArchive::new(reader).map_err(|e| format!("qgz 打開失敗：{e}"))?;
    let mut best: Option<(String, u64)> = None;
    for i in 0..zip.len() {
        let entry = zip.by_index(i).map_err(|e| format!("qgz 條目讀取失敗：{e}"))?;
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().to_string();
        let base = name.rsplit('/').next().unwrap_or(&name).to_ascii_lowercase();
        if base.ends_with(".qgs") && best.as_ref().map(|(_, s)| entry.size() > *s).unwrap_or(true) {
            best = Some((name, entry.size()));
        }
    }
    let (sel, _) = best.ok_or_else(|| "qgz 內沒有 .qgs 工程條目".to_string())?;
    let mut entry = zip.by_name(&sel).map_err(|e| format!("qgz 條目讀取失敗：{e}"))?;
    let mut data = Vec::with_capacity(entry.size() as usize);
    entry.read_to_end(&mut data).map_err(|e| format!("qgz 解壓失敗：{e}"))?;
    let (text, _) = decode_text(&data);
    Ok(text)
}

/// 扫出全部 `<maplayer>` 块的 layername / provider / datasource。
/// 仅提取纯文本子元素；空 datasource 的层（如内嵌 grouping）跳过。
pub fn parse_layers(xml: &str) -> Vec<QgsLayer> {
    let mut out = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find("<maplayer") {
        let after = &rest[start..];
        let Some(close_rel) = after.find("</maplayer>") else { break };
        let block = &after[..close_rel + "</maplayer>".len()];
        rest = &after[close_rel + "</maplayer>".len()..];
        let datasource = tag(block, "datasource").map(|s| decode_entities(&s)).unwrap_or_default();
        if datasource.trim().is_empty() {
            continue;
        }
        let provider = tag(block, "provider").map(|s| decode_entities(&s)).unwrap_or_default();
        let name = tag(block, "layername")
            .map(|s| decode_entities(&s))
            .unwrap_or_else(|| "圖層".to_string());
        out.push(QgsLayer { name, provider: provider.trim().to_ascii_lowercase(), datasource: datasource.trim().to_string() });
    }
    out
}

/// 解析 WMS datasource：`WMS;url=...;layers=...;styles=...;format=...;crs=...`。
pub fn parse_wms(datasource: &str) -> Result<crate::raster::RasterLayer, String> {
    let mut url = None;
    let mut layers = None;
    let mut format = "image/png".to_string();
    let mut crs = "EPSG:4326".to_string();
    for kv in datasource.split(';').skip(1) {
        let Some((k, v)) = kv.split_once('=') else { continue };
        let k = k.trim().to_ascii_lowercase();
        let v = v.trim();
        match k.as_str() {
            "url" | "uri" => url = Some(v.to_string()),
            "layers" | "layer" => layers = Some(v.to_string()),
            "format" => format = v.to_string(),
            "crs" | "srs" => crs = v.to_string(),
            _ => {}
        }
    }
    match (url, layers) {
        (Some(url), Some(layers)) if !url.is_empty() && !layers.is_empty() => {
            Ok(crate::raster::RasterLayer::Wms { url, layers, format, crs })
        }
        _ => Err(format!("WMS 圖層缺少 url/layers：{datasource}")),
    }
}

/// delimitedtext datasource（`file:///path/x.csv?type=csv&...`）→ 本地文件路径。
/// 百分号解码后返回；非 file: 前缀返回 None。
pub fn parse_delimitedtext(ds: &str) -> Option<PathBuf> {
    let rest = ds.trim().strip_prefix("file://")?;
    let path_end = rest.find(['?', '&']).unwrap_or(rest.len());
    let raw = &rest[..path_end];
    Some(PathBuf::from(percent_decode(raw)))
}

/// 路径解码：resolve 之前还原 XML 实体已做，这里处理 QGIS 存储的 `./` 前缀与空格。
pub fn resolve_path(ds: &str, base: &Path) -> Result<PathBuf, String> {
    let ds = ds.trim();
    if ds.contains("://") {
        return Err(format!("遠端資料源暫不支援：{ds}"));
    }
    let p = Path::new(ds);
    let candidate = if p.is_absolute() {
        p.to_path_buf()
    } else {
        base.join(p)
    };
    if candidate.exists() {
        return Ok(candidate);
    }
    let raw = PathBuf::from(ds);
    if raw.exists() {
        return Ok(raw);
    }
    Err(format!("找不到圖層數據：{ds}"))
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = &s[i + 1..i + 3];
            if let Ok(v) = u8::from_str_radix(hex, 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// XML 实体解码（工程路径里常见 &amp; 等）。
pub fn decode_entities(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        let tail = &rest[pos..];
        if let Some(semi) = tail.find(';') {
            let ent = &tail[1..semi];
            let decoded = match ent {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                _ => {
                    if let Some(hex) = ent.strip_prefix("#x").or_else(|| ent.strip_prefix("#X")) {
                        u32::from_str_radix(hex, 16).ok().and_then(char::from_u32)
                    } else if let Some(dec) = ent.strip_prefix('#') {
                        dec.parse::<u32>().ok().and_then(char::from_u32)
                    } else {
                        None
                    }
                }
            };
            match decoded {
                Some(c) => {
                    out.push(c);
                    rest = &tail[semi + 1..];
                }
                None => {
                    out.push('&');
                    rest = &tail[1..];
                }
            }
        } else {
            out.push('&');
            rest = &tail[1..];
        }
    }
    out.push_str(rest);
    out
}

/// 取首个纯文本子元素 `<tag>...</tag>`。
fn tag(block: &str, name: &str) -> Option<String> {
    let open = format!("<{name}>");
    let close = format!("</{name}>");
    let s = block.find(&open)? + open.len();
    let e = block[s..].find(&close)? + s;
    Some(block[s..e].trim().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_layers_extracts_fields() {
        let xml = r#"<projectlayers>
<maplayer>
  <layername>标记点</layername>
  <datasource>./mark.shp</datasource>
  <provider>ogr</provider>
</maplayer>
<maplayer type="raster">
  <layername>dem</layername>
  <datasource>./dem.tif</datasource>
  <provider>gdal</provider>
</maplayer>
<maplayer>
  <layername>web</layername>
  <datasource>WMS;url=https://example.com/wms;layers=abc;styles=;format=image/png;crs=EPSG:4326</datasource>
  <provider>wms</provider>
</maplayer>
</projectlayers>"#;
        let layers = parse_layers(xml);
        assert_eq!(layers.len(), 3);
        assert_eq!(layers[0].name, "标记点");
        assert_eq!(layers[0].provider, "ogr");
        assert_eq!(layers[0].datasource, "./mark.shp");
        assert_eq!(layers[1].provider, "gdal");
        assert_eq!(layers[2].datasource, "WMS;url=https://example.com/wms;layers=abc;styles=;format=image/png;crs=EPSG:4326");
    }

    #[test]
    fn decode_entities_basic_and_numeric() {
        assert_eq!(decode_entities("a&amp;b&lt;c"), "a&b<c");
        assert_eq!(decode_entities("&#x4E2D;&#25991;"), "中文");
        assert_eq!(decode_entities("no-ent"), "no-ent");
    }

    #[test]
    fn parse_wms_fields() {
        let l = parse_wms("WMS;url=https://w.example/wms?;layers=xyz;styles=;format=image/jpeg;crs=EPSG:3857").unwrap();
        match l {
            crate::raster::RasterLayer::Wms { url, layers, format, crs } => {
                assert_eq!(url, "https://w.example/wms?");
                assert_eq!(layers, "xyz");
                assert_eq!(format, "image/jpeg");
                assert_eq!(crs, "EPSG:3857");
            }
            _ => panic!("应为 Wms"),
        }
        assert!(parse_wms("WMS;url=").is_err());
    }

    #[test]
    fn parse_delimitedtext_file_uri() {
        let p = parse_delimitedtext("file:///home/u/x.csv?type=csv&detectTypes=yes&geomType=xyz").unwrap();
        assert_eq!(p, PathBuf::from("/home/u/x.csv"));
        assert!(parse_delimitedtext("https://a/b").is_none());
    }

    #[test]
    fn percent_decode_paths() {
        assert_eq!(percent_decode("/a%20b/c.csv"), "/a b/c.csv");
        assert_eq!(percent_decode("/a/b.csv"), "/a/b.csv");
    }

    #[test]
    fn resolve_prefers_existing_relative() {
        let tmp = std::env::temp_dir().join(format!("kmlens-qgis-{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        std::fs::write(tmp.join("l.geojson"), "{}").unwrap();
        let got = resolve_path("./l.geojson", &tmp).unwrap();
        assert_eq!(got, tmp.join("l.geojson"));
        assert!(resolve_path("./missing.geojson", &tmp).is_err());
        std::fs::remove_dir_all(&tmp).ok();
    }
}
