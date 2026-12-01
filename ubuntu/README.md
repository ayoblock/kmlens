# Kmlens Desktop（Linux/Wayland 原生版）

KML/KMZ 及常见 GIS 数据的桌面快速查看器。GTK4 + WebKitGTK 6.0 原生壳，
复用 Android 版的 WebView 内核（`index.html` 零改动），无 JDK/JVM 依赖，
发行物为 deb 包。

## 架构

```
Ubuntu 桌面（Wayland）
└─ kmlens（Rust，gtk4-rs 0.11 / webkit6-rs 0.6.1）
   ├─ kmlens:// 自定义 scheme ── 内核资产（assets/kmlens，构建时从 app/ 同步）
   ├─ KmlensHost 消息桥 ─────── pickFile / getRecents / openRecent / clearRecents / openExternalError
   ├─ __onKmlensFile(name, payload) ── GeoJSON/KML 文本喂入内核
   └─ GDAL 转换层 ──────────── ogr2ogr 子进程，统一转 EPSG:4326 GeoJSON
```

- 内核（Leaflet + turf + shpjs，约 1.2 MB）原样复用；壳层只做桥接与格式适配。
- 多图层源（GPKG 点+线+面）逐层转换后合并为单个 FeatureCollection，
  并注入 `layer` 属性供内核命名启发式使用。
- 无声明坐标系的图层不做重投影，按原始坐标处理并提示（对齐 Android 纪律）。

## 格式支持（L0 + L1）

| 路由 | 格式 |
|---|---|
| 内核直读 | KML、XML、GeoJSON、GeoJSONSeq（.geojsonl/.ndjson/.jsonl） |
| KMZ 解包 | KMZ（zip 内选 doc.kml / 最大 .kml 条目） |
| GDAL 适配 | GeoPackage、GPX、CSV 坐标表（经纬列/WKT 列）、.wkt 文件、shapefile（.shp 散件 / .shp.zip / 任意含 .shp 的 zip）、GML、TopoJSON、ESRIJSON、SQLite/SpatiaLite、MapInfo TAB/MIF、VRT |

## 构建

```bash
bash scripts/build.sh            # 资产同步 → cargo build --release → dist/kmlens_<ver>_<arch>.deb
bash scripts/build.sh --no-deb   # 只构建二进制（target/release/kmlens）
bash scripts/smoke.sh            # L0+L1 全格式 --convert 冒烟（14 项）
cargo test                       # 单元测试（14 项）
```

依赖：系统 GTK4 / WebKitGTK 6.0 / GDAL 开发包（本机已具备）；
`pkgconfig/soup-3.0.pc` 是 Ubuntu 26.04 的 pc 文件改名包装（libsoup-3.0.pc → soup-3.0.pc）；
crates 走 rsproxy 镜像（`.cargo/config.toml`）。

## 安装（deb）

```bash
sudo apt install ./dist/kmlens_0.1.0_amd64.deb
# 依赖自动解析：libgtk-4-1、libwebkitgtk-6.0-4、gdal-bin
```

安装后注册 `.desktop` 与 KML/KMZ/GeoJSON/GPKG/GPX/GML MIME，
文件管理器「打开方式」可见 Kmlens。

## 使用

```bash
kmlens                       # 窗口，内核「打开」按钮 → 原生文件选择器
kmlens 数据.gpkg             # 命令行直开（文件管理器双击同路）
kmlens --convert 数据.gpkg   # CLI 转换模式：stdout 输出内核载荷（冒烟/管道用）
KMLENS_PROBE=1 kmlens f.gpkg # 探针：stderr 打印内核挂载状态
```

最近文件存于 `~/.local/state/kmlens/recents.json`（上限 10 条，与 Android 端语义一致）。

## 已知边界

- GPX 经 GDAL 转换后 `time` 为 ISO 字符串，内核时间轴按数值年份启发式
  （BEG_YR/END_YR 等）扫描，GPX 轨迹的 ISO 时间暂不进时间轴（与 R9 原生
  GpxConverter 的 `times` 数组行为不同，待后续对齐）。
- zip 兜底只取包内首个 `.shp`；多 shapefile 的 zip 请展开后按散件/`.shp.zip` 打开。
- `.json` 扩展名按内核原生 GeoJSON 解析；ESRIJSON/TopoJSON 请用
  `.esrijson` / `.topojson` 扩展名（GDAL 按内容识别）。
- 栅格（GeoTIFF/MBTiles/WMS/WMTS）为 L2 范围，本轮未实现。
