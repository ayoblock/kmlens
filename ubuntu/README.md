# Kmlens Desktop（Linux/Wayland 原生版）

KML/KMZ 及常见 GIS 数据的桌面快速查看器。GTK4 + WebKitGTK 6.0 原生壳，
复用 Android 版的 WebView 内核（`index.html` 零改动），无 JDK/JVM 依赖，
发行物为 deb 包。

## 简介

双击或拖入文件即看，无需配置数据源。WebKitGTK 渲染 Leaflet 内核，
暗色底图，支持图层树、时间轴与轨迹回放动画。

| 矢量数据（GPKG 多图层） | GeoTIFF 栅格叠层 | QGIS 工程导入 |
|---|---|---|
| ![矢量数据](screenshots/vector.png) | ![栅格](screenshots/raster.png) | ![QGIS 工程](screenshots/qgis.png) |

## 版本约定

`x.y.z`：小修复递增 z；功能修复/增删递增 y；x/y ≤ 20。
本端独立发版，不发布 GitHub。

## 架构

```
Ubuntu 桌面（Wayland）
└─ kmlens（Rust，gtk4-rs 0.11 / webkit6-rs 0.6.1 / rusqlite bundled）
   ├─ kmlens:// 自定义 scheme ── 内核资产（assets/kmlens，构建时从 app/ 同步）
   │                            L2 栅格：kmlens://raster/<id>.png（PNG）
   │                                     kmlens://mbtiles/<id>/<z>/<x>/<y>.<ext>（瓦片）
   ├─ KmlensHost 消息桥 ─────── pickFile / getRecents / openRecent / clearRecents / openExternalError
   ├─ __onKmlensFile(name, payload) ── GeoJSON/KML 文本喂入内核（L0/L1 矢量）
   ├─ evaluate_javascript ───── L2 栅格直接调页面主世界 L.imageOverlay / L.tileLayer / L.tileLayer.wms
   └─ GDAL 转换层 ──────────── ogr2ogr 子进程，矢量统一转 EPSG:4326 GeoJSON
```

- 内核（Leaflet + turf + shpjs，约 1.2 MB）原样复用；壳层只做桥接与格式适配。
- 多图层源（GPKG 点+线+面）逐层转换后合并为单个 FeatureCollection，
  并注入 `layer` 属性供内核命名启发式使用。
- 无声明坐标系的图层不做重投影，按原始坐标处理并提示（对齐 Android 纪律）。
- 栅格叠层按文件名去重（同名旧层先移除）；Image/Tiles 自动 fitBounds。

## 格式支持（L0 + L1 + L2 + L3）

| 路由 | 格式 |
|---|---|
| 内核直读 | KML、XML、GeoJSON、GeoJSONSeq（.geojsonl/.ndjson/.jsonl） |
| KMZ 解包 | KMZ（zip 内选 doc.kml / 最大 .kml 条目） |
| GDAL 适配 | GeoPackage、GPX、CSV 坐标表（经纬列/WKT 列）、.wkt 文件、shapefile（.shp 散件 / .shp.zip / 任意含 .shp 的 zip）、GML、TopoJSON、ESRIJSON、SQLite/SpatiaLite、MapInfo TAB/MIF、VRT |
| L2 栅格 | GeoTIFF/COG（gdalwarp→EPSG:4326→PNG，长边 >4096 降采样，imageOverlay）；本地栅格 MBTiles（rusqlite 只读，Google↔TMS 行翻转，tileLayer） |
| L3 工程 | QGIS .qgs/.qgz 图层清单导入：ogr 矢量层→GDAL 路径、gdal 栅格层→L2、WMS 图层→tileLayer.wms、delimitedtext→提取 file= 后按 CSV；相对路径基于工程文件目录解析；失败层汇总提示，不阻塞其余层 |

## 构建

```bash
bash scripts/build.sh            # 资产同步 → cargo build --release → dist/kmlens_<ver>_<arch>.deb
bash scripts/build.sh --no-deb   # 只构建二进制（target/release/kmlens）
bash scripts/smoke.sh            # L0–L3 全格式 --convert 冒烟（18 项）
cargo test                       # 单元测试（23 项）
```

构建结束会打印**绝对路径安装命令**，直接复制执行即可。

依赖：系统 GTK4 / WebKitGTK 6.0 / GDAL 开发包（本机已具备）；
`pkgconfig/soup-3.0.pc` 是 Ubuntu 26.04 的 pc 文件改名包装（libsoup-3.0.pc → soup-3.0.pc）；
crates 走 rsproxy 镜像（`.cargo/config.toml`）。

## 安装（deb）

```bash
sudo apt install /home/cng/WorkBuddy/Kmlens/ubuntu/dist/kmlens_0.15.1_amd64.deb
# 依赖自动解析：libgtk-4-1、libwebkitgtk-6.0-4、gdal-bin
```

安装后注册：
- `.desktop`（`com.kmlens.app.desktop`，与 Wayland app_id 同名）——Dock/启动器
  显示图标，文件管理器「打开方式」可见 Kmlens；
- AppStream 元数据（`/usr/share/metainfo/com.kmlens.app.metainfo.xml`）——
  软件中心显示应用简介与截图（截图装于 `/usr/share/kmlens/screenshots/`）。

## 使用

```bash
kmlens                       # 窗口，「开启档案」默认定位到上一次打开的目录
kmlens 数据.gpkg             # 命令行直开（文件管理器双击同路）
kmlens --convert 数据.gpkg   # CLI 转换模式：矢量 stdout 输出内核载荷，
                             # 栅格/工程输出 JSON 摘要（冒烟/管道用）
KMLENS_PROBE=1 kmlens f.qgz  # 探针：stderr 打印内核挂载状态与栅格叠层数
KMLENS_SHOT=/abs/out.png kmlens f.gpkg   # 截图模式：渲染完成后截可视区存 PNG 退出
```

最近文件存于 `~/.local/state/kmlens/recents.json`（上限 10 条，与 Android 端
语义一致）；文件对话框的默认目录即最近一次打开文件所在目录。

## 已知边界

- GPX 经 GDAL 转换后 `time` 为 ISO 字符串，内核时间轴按数值年份启发式
  （BEG_YR/END_YR 等）扫描，GPX 轨迹的 ISO 时间暂不进时间轴（与 R9 原生
  GpxConverter 的 `times` 数组行为不同，待后续对齐）。
- zip 兜底只取包内首个 `.shp`；多 shapefile 的 zip 请展开后按散件/`.shp.zip` 打开。
- `.json` 扩展名按内核原生 GeoJSON 解析；ESRIJSON/TopoJSON 请用
  `.esrijson` / `.topojson` 扩展名（GDAL 按内容识别）。
- 栅格为单波段灰度/多波段彩色直出（GDAL `-scale` 归一化），不做波段合成选项；
  矢量 MBTiles（pbf/mvt）不支持。
- L3 只做图层清单级导入：不解析 QGIS 符号系统/标注/布局；PostGIS、
  WMTS 独立文件、OGC API 等远端矢量源暂不支持；WMS 仅经 .qgs 进入。
- 栅格叠层不进内核图层树（无节点管理），重复打开同名文件覆盖旧层。
- 软件中心的截图以本地文件路径（file:///usr/share/kmlens/screenshots/）引用，
  未托管远端 URL；如软件中心不显示截图，简介文字不受影响。
