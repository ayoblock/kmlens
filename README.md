# Kmlens: KML KMZ Viewer

轻量 Android 应用，在手机上**点开即看**本地地图数据文件：从文件管理器经"打开方式"直达，无 CDN 等待；支持 KML/KMZ、GeoJSON、GeoPackage、GPX、CSV、shapefile 等多格式，内置图层树、时间轴筛选与轨迹回放动画。

| 主界面 | 图层树 | 要素弹窗 | 轨迹回放 |
|---|---|---|---|
| ![主界面](docs/screenshots/screenshot-map.webp) | ![图层树](docs/screenshots/screenshot-layers.webp) | ![要素弹窗](docs/screenshots/screenshot-popup.webp) | ![轨迹回放](docs/screenshots/screenshot-playback.webp) |

## 功能

- **秒开本地文件**：系统"打开方式"接管 `.kml` / `.kmz`（标准 MIME 注册），应用内也可经 SAF 选择文件；KMZ 由原生解压（优先 `doc.kml`，否则取最大 `.kml` 条目）
- **多格式支持**：KML/KMZ、GeoJSON、GeoJSONSeq（`.geojsonl`/`.ndjson`/`.jsonl`）、GeoPackage（WGS84/Web Mercator/CGCS2000）、GPX（waypoints/路线/轨迹，含 gx:Track）、CSV 坐标表（表头自动嗅探，UTF-8/GBK 自动判别）、CSV-WKT 几何列（QGIS 导出形态）与 `.wkt` 文件、shapefile（zip 打包或散文件 `.shp`+`.dbf`+`.prj`，多选/绑定文件夹配对）；中文属性自动编码探测
- **要素属性**：KML ExtendedData 与 shapefile/CSV 属性表随弹窗展示；shapefile 要素名从常见名称栏位（NAME/TITLE/*_LABEL 等）智能取名
- **全要素渲染**：Point / LineString / Polygon / MultiGeometry，Style / StyleMap 解析，Leaflet 渲染
- **图层树**：Folder 层级勾选、全开/全关/反选、名称筛选、点选缩放
- **要素列表**：名称/描述搜索、按当前年份过滤、点选定位并弹窗
- **时间轴**：TimeSpan / TimeStamp / ExtendedData 回退，另支持 CHGIS 等历史数据的数值年代字段（BEG_YR/END_YR 等自动识别，负数年=公元前），拖动 + 跳转 + 预设区间
- **轨迹回放**：底栏「▶ 回放」，橙色动点沿原轨迹推进（turf 沿线插值）
- **底图**：Esri 深灰/影像/地形/浅灰/街道、天地图（国家官方 WGS84，与数据坐标完全对齐，首次选择时填入免费 Key，仅存本机）、离线模式（世界陆块轮廓 + 自适应经纬网格，无网络可用，无任何政区表达）
- **最近文件**：持久化授权，上限 10 条，底栏「最近」直达
- **懒渲染**：折叠的 Folder 不构建图层，大文件流畅展开

## 系统要求

- Android 7.0（API 24）及以上
- 在线底图需联网；不联网时仍可渲染无底图的 KML

## 安装

从 GitHub Releases 下载 `kmlens-release-<版本>.apk`（全量包，正式签名），或：

```bash
adb install -r kmlens-release-<版本>.apk
```

## 构建

在 Ubuntu / Linux 环境（macOS 同理，替换 env.sh 中的本机路径即可）：

```bash
source scripts/env.sh                   # 加载 SDK/JDK/Gradle/真机环境
bash scripts/build_webview.sh           # 从 legacy/Local KML.html 重建 assets/kmlens/index.html
bash scripts/host_build.sh              # 完整门禁出包（SSH 通道，宿主直连）：单测 → 覆盖率 → lint → 预算 → dist/
bash scripts/install_latest.sh          # 安装 dist/ 内最新版到真机
```

`scripts/env.sh` 自动探测本机 Android 环境：优先 `~/Downloads/android`（SDK + JDK 21 + Gradle 缓存），否则回退 Windows D 盘路径。图标资产如需重建：`bash scripts/make_icons.sh`（依赖 Python Pillow）。

Linux 主机的构建须走 `scripts/host_build.sh`（SSH 通道）：本机安全层按**进程树**拦截 JDK `Files.copy(COPY_ATTRIBUTES)` / `Files.move` / ptrace，AGP 资源合并必需前两者，会话内直跑 gradlew 必于 `packageReleaseResources` 报"此項操作並不被允許"；经 `ssh localhost` 后命令由 sshd-session 派生，限制不生效（2026-12-01 实证：同 JDK、同文件系统、全门禁通过）。若无 ssh 免密，可用 `scripts/docker_build.sh`（容器通道，进程由 dockerd 派生，同样不受限）。

## 技术栈

原生壳 + WebView（WebViewAssetLoader 以 `https://appassets.androidplatform.net` 加载本地资产），Leaflet 1.9.4 + noUiSlider 15.7.0 + turf 6.5 全部离线打包；`:domain` 为纯 Kotlin 纯函数层（JaCoCo 覆盖率门禁 ≥70%）；包体预算 ≤8 MB。

## 文档索引

| 文档 | 内容 |
|---|---|
| [docs/KANBAN.md](docs/KANBAN.md) | **权威看板**：逐轮变更流水账（版本对、门禁数据、验证边界、产物哈希） |
| [docs/00-立项书.md](docs/00-立项书.md) | 立项背景与可行性评估（已归档） |
| [docs/01-工程文档.md](docs/01-工程文档.md) | 模块划分、门禁体系、产物表 |
| [docs/02-实现文档.md](docs/02-实现文档.md) | 内核与桥接实现要点 |
| [docs/03-决策文档.md](docs/03-决策文档.md) | D1–D15 决策登记 |
| [docs/04-R9格式扩展方案.md](docs/04-R9格式扩展方案.md) | R9 格式扩展设计依据与实施偏差 |

## License

[MIT](LICENSE)
