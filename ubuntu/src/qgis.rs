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
    /// 原始 datasource（WMS/delimitedtext 解析仍需原串）。
    pub datasource: String,
    /// 清洗后的本地路径（已剥 `|key=value` 子层参数、`file://` URI 已解码）。
    pub path: PathBuf,
    /// ogr 子层名（`|layername=` 的值），信息性字段（内核全量读 KML，不做子层过滤）。
    #[allow(dead_code)]
    pub sublayer: Option<String>,
    /// layer-tree-layer 的 checked 属性（QGIS 图层树可见性，缺省 true）。
    pub checked: bool,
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

/// 扫出全部 `<maplayer>` 块，按 `<layer-tree-layer>` 的显示顺序排列并取 checked。
/// R44 修复：datasource 经 clean_datasource 清洗（剥 `|key=value` 子层参数、`file://`
/// URI 解码——QGIS 对 KML 等多子层容器恒记子层名，原实现拿整串找文件必失败）；
/// 增强：层序与可见性取自图层树（QGIS 显示顺序的权威来源），无 tree 项的 maplayer 附尾。
pub fn parse_layers(xml: &str) -> Vec<QgsLayer> {
    /* 1. 图层树顺序与可见性：按文档顺序扫 <layer-tree-layer ...> 首个 '>' 内的属性 */
    let mut tree_order: Vec<(String, bool)> = Vec::new(); // (id, checked)
    let mut rest = xml;
    while let Some(rel) = rest.find("<layer-tree-layer") {
        let after = &rest[rel..];
        let Some(gt) = after.find('>') else { break };
        let attrs = &after[..gt];
        let id = xml_attr(attrs, "id").unwrap_or_default();
        let checked = xml_attr(attrs, "checked").map(|v| v != "false").unwrap_or(true);
        if !id.is_empty() {
            tree_order.push((id, checked));
        }
        rest = &after[gt..];
    }
    /* 2. maplayer 块：id / layername / provider / datasource */
    let mut by_id: Vec<(String, RawLayer)> = Vec::new();
    let mut tail: Vec<RawLayer> = Vec::new();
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
        let id = tag(block, "id").map(|s| decode_entities(&s)).unwrap_or_default();
        let raw = RawLayer { name, provider, datasource };
        if id.is_empty() {
            tail.push(raw);
        } else {
            by_id.push((id, raw));
        }
    }
    /* 3. 组装：tree 顺序优先（id 匹配），未上树的附尾保持原顺序 */
    let mut out = Vec::new();
    let mut used: Vec<bool> = vec![false; by_id.len()];
    for (tid, checked) in &tree_order {
        if let Some(pos) = by_id.iter().position(|(id, _)| id == tid) {
            used[pos] = true;
            out.push((by_id[pos].1.clone(), *checked));
        }
    }
    for (i, (_, raw)) in by_id.iter().enumerate() {
        if !used[i] {
            out.push((raw.clone(), true));
        }
    }
    for raw in tail {
        out.push((raw, true));
    }
    /* 4. 清洗 datasource */
    out.into_iter()
        .map(|(raw, checked)| {
            let (path, sublayer) = clean_datasource(&raw.datasource);
            QgsLayer { name: raw.name, provider: raw.provider.trim().to_ascii_lowercase(), datasource: raw.datasource.clone(), path, sublayer, checked }
        })
        .collect()
}

/// maplayer 原始字段（清洗前）。
#[derive(Debug, Clone)]
struct RawLayer {
    name: String,
    provider: String,
    datasource: String,
}

/// 取 XML 标签属性值（双/单引号）。
fn xml_attr(attrs: &str, name: &str) -> Option<String> {
    let needle = format!("{name}=");
    let pos = attrs.find(&needle)? + needle.len();
    let rest = &attrs[pos..];
    let (q, body) = match rest.chars().next()? {
        '"' => ('"', &rest[1..]),
        '\'' => ('\'', &rest[1..]),
        _ => return None,
    };
    let end = body.find(q)?;
    Some(body[..end].to_string())
}

/// R44：OGR datasource 清洗——剥 `|key=value` 子层参数、`file://` URI 解码为本地路径。
/// QGIS 对 KML/GML 等多子层容器恒记 `|layername=子层名`（可能连 `|geometrytype=`/`|subset=`）。
pub fn clean_datasource(ds: &str) -> (PathBuf, Option<String>) {
    let ds = ds.trim();
    if let Some(rest) = ds.strip_prefix("file://") {
        /* file:///path/x.kml|layername=Points → path 段找 '?' 截断后 percent-decode */
        let (raw_path, params) = match rest.find('|') {
            Some(p) => (&rest[..p], Some(&rest[p + 1..])),
            None => (rest, None),
        };
        let path_end = raw_path.find(['?', '&']).unwrap_or(raw_path.len());
        let path = PathBuf::from(percent_decode(&raw_path[..path_end]));
        (path, sublayer_of(params.unwrap_or("")))
    } else {
        let (raw_path, params) = match ds.find('|') {
            Some(p) => (&ds[..p], Some(&ds[p + 1..])),
            None => (ds, None),
        };
        (PathBuf::from(raw_path.trim()), sublayer_of(params.unwrap_or("")))
    }
}

/// 从 `|` 后参数段取 layername。
fn sublayer_of(params: &str) -> Option<String> {
    params
        .split('|')
        .find_map(|kv| {
            let (k, v) = kv.split_once('=')?;
            if k.trim().eq_ignore_ascii_case("layername") {
                Some(v.trim().to_string())
            } else {
                None
            }
        })
        .filter(|s| !s.is_empty())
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

/// 解析清洗后的本地路径：绝对直用，相对基于工程目录。找不到报错。
/// R44：入参已是 clean_datasource 的产物（无 `|` 参数、无 file:// 前缀）。
pub fn resolve_path(path: &Path, base: &Path) -> Result<PathBuf, String> {
    let s = path.to_string_lossy();
    if s.contains("://") {
        return Err(format!("遠端資料源暫不支援：{s}"));
    }
    let candidate = if path.is_absolute() {
        path.to_path_buf()
    } else {
        base.join(path)
    };
    if candidate.exists() {
        return Ok(candidate);
    }
    if path.exists() {
        return Ok(path.to_path_buf());
    }
    Err(format!("找不到圖層數據：{s}"))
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
        assert_eq!(layers[0].path, PathBuf::from("./mark.shp"));
        assert_eq!(layers[0].checked, true);
        assert_eq!(layers[1].provider, "gdal");
        assert_eq!(layers[2].datasource, "WMS;url=https://example.com/wms;layers=abc;styles=;format=image/png;crs=EPSG:4326");
    }

    #[test]
    fn parse_layers_tree_order_and_checked() {
        /* R44 增强：layer-tree-layer 是显示顺序与可见性的权威来源；
           tree 顺序（b→a）与 maplayer 文档顺序（a→b）刻意相反 */
        let xml = r#"<layer-tree-group>
<layer-tree-layer id="id-b" source="../other/b.kml|layername=Points" checked="false" expanded="true"/>
<layer-tree-layer id="id-a" source="./a.kml|layername=Markers" checked="true"/>
</layer-tree-group>
<projectlayers>
<maplayer>
  <id>id-a</id>
  <layername>A</layername>
  <datasource>./a.kml|layername=Markers</datasource>
  <provider>ogr</provider>
</maplayer>
<maplayer>
  <id>id-b</id>
  <layername>B</layername>
  <datasource>../other/b.kml|layername=Points</datasource>
  <provider>ogr</provider>
</maplayer>
</projectlayers>"#;
        let layers = parse_layers(xml);
        assert_eq!(layers.len(), 2);
        assert_eq!(layers[0].name, "B", "tree 順序應為 B 在前");
        assert_eq!(layers[0].checked, false);
        assert_eq!(layers[0].path, PathBuf::from("../other/b.kml"));
        assert_eq!(layers[0].sublayer.as_deref(), Some("Points"));
        assert_eq!(layers[1].name, "A");
        assert_eq!(layers[1].checked, true);
        assert_eq!(layers[1].sublayer.as_deref(), Some("Markers"));
    }

    #[test]
    fn clean_datasource_strips_pipe_params() {
        let (p, sub) = clean_datasource("/data/x.kml|layername=Points|geometrytype=Point");
        assert_eq!(p, PathBuf::from("/data/x.kml"));
        assert_eq!(sub.as_deref(), Some("Points"));
        let (p, sub) = clean_datasource("/data/plain.kml");
        assert_eq!(p, PathBuf::from("/data/plain.kml"));
        assert!(sub.is_none());
        let (p, sub) = clean_datasource("  /data/space.kml|layername=  ");
        assert_eq!(p, PathBuf::from("/data/space.kml"));
        assert!(sub.is_none(), "空 layername 不算子層");
    }

    #[test]
    fn clean_datasource_file_uri() {
        let (p, sub) = clean_datasource("file:///home/u/my%20dir/x.kml|layername=站點");
        assert_eq!(p, PathBuf::from("/home/u/my dir/x.kml"));
        assert_eq!(sub.as_deref(), Some("站點"));
        let (p, _) = clean_datasource("file:///home/u/x.csv?type=csv&detectTypes=yes");
        assert_eq!(p, PathBuf::from("/home/u/x.csv"));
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
        let got = resolve_path(Path::new("./l.geojson"), &tmp).unwrap();
        assert_eq!(got, tmp.join("./l.geojson").canonicalize().unwrap_or(tmp.join("./l.geojson")));
        assert!(resolve_path(Path::new("./missing.geojson"), &tmp).is_err());
        std::fs::remove_dir_all(&tmp).ok();
    }
}
