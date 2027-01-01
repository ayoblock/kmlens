# Kmlens: KML KMZ Viewer

轻量地图数据**快速查看器**，双端同核：

- **Android**（本仓库主产物）：从文件管理器经"打开方式"**点开即看**，无 CDN 等待；
- **Linux 桌面**（`ubuntu/`，GTK4 + WebKitGTK 壳，deb 发行）：共享同一 Leaflet 内核，桌面专属右键标注、视角旋转、坐标/地名搜索等增强。

支持 KML/KMZ、GeoJSON、GeoPackage、GPX、CSV、shapefile、TopoJSON、ESRIJSON 等多格式，内置图层树、时间轴筛选与轨迹回放动画。当前版本：Android `1.9.8` / 桌面 `0.32.2`（桌面版本戳以看板为准）。

**Android**（1.9.0，720×1600 真机）

| 主界面 | 图层树 | 要素弹窗 | 轨迹回放 |
|---|---|---|---|
| ![主界面](docs/screenshots/screenshot-android-home.webp) | ![图层树](docs/screenshots/screenshot-android-layers.webp) | ![要素弹窗](docs/screenshots/screenshot-android-popup.webp) | ![轨迹回放](docs/screenshots/screenshot-android-playback.webp) |

**Desktop**（0.31，GTK4）

| 主界面（侧栏 + 底图行） | 坐标/地名搜索 |
|---|---|
| ![桌面主界面](docs/screenshots/screenshot-desktop-main.webp) | ![桌面搜索](docs/screenshots/screenshot-desktop-search.webp) |

## 功能

- **秒开本地文件**：系统"打开方式"接管 `.kml` / `.kmz`（标准 MIME 注册），应用内也可经 SAF 选择文件；KMZ 由原生解压（优先 `doc.kml`，否则取最大 `.kml` 条目）
- **多格式支持**：KML/KMZ、GeoJSON、GeoJSONSeq（`.geojsonl`/`.ndjson`/`.jsonl`）、GeoPackage（WGS84/Web Mercator/CGCS2000）、GPX（waypoints/路线/轨迹，含 gx:Track）、CSV 坐标表（表头自动嗅探，UTF-8/GBK 自动判别）、CSV-WKT 几何列（QGIS 导出形态）与 `.wkt` 文件、shapefile（zip 打包或散文件 `.shp`+`.dbf`+`.prj`，多选/绑定文件夹配对）、TopoJSON（`.topojson`）、ESRIJSON（`.esrijson`）；中文属性自动编码探测
- **要素属性**：KML ExtendedData 与 shapefile/CSV 属性表随弹窗展示；shapefile 要素名从常见名称栏位（NAME/TITLE/*_LABEL 等）智能取名
- **全要素渲染**：Point / LineString / Polygon / MultiGeometry，Style / StyleMap 解析，Leaflet 渲染
- **图层树**：Folder 层级勾选、全开/全关/反选、名称筛选、点选缩放
- **要素列表**：名称/描述搜索、按当前年份过滤、点选定位并弹窗
- **时间轴**：TimeSpan / TimeStamp / ExtendedData 回退，另支持 CHGIS 等历史数据的数值年代字段（BEG_YR/END_YR 等自动识别，负数年=公元前），拖动 + 跳转 + 预设区间
- **轨迹回放**：底栏「▶ 回放」，橙色动点沿原轨迹推进（turf 沿线插值）
- **底图**：Esri 深灰/影像/地形/浅灰/街道、天地图（国家官方 WGS84，与数据坐标完全对齐，首次选择时填入免费 Key，仅存本机）、离线模式（世界陆块轮廓 + 自适应经纬网格，无网络可用，无任何政区表达）
- **最近文件**：持久化授权，上限 10 条，底栏「最近」直达
- **懒渲染**：折叠的 Folder 不构建图层，大文件流畅展开
- **WMS 图层**（Android/桌面）：贴入含 `LAYERS` 参数的 WMS 地址即挂为叠加层
- **MBTiles 栅格底图**（Android/桌面）：本地 `.mbtiles` 瓦片包（XYZ/TMS 自动翻转），Android 经 SAF、桌面经文件选择
- **实用工具**：截图导出相册/文件（Android/桌面）、坐标或地名搜索跳转、文件重载、双指旋转手势（Android）/ Shift 拖拽旋转（桌面）
- **街景查看**：桌面右键 / Android 长按地图任意坐标 →「Google 街景」（免 Key 交互全景）或「Mapillary 街景」；面板标题栏「跳轉網頁版」一键打开同坐标街景网页版；Mapillary Token 仅存本机（设置 →「街景服務 Key…」），缺失时自动引导填写
- **查看海拔**：右键 / 长按地图坐标 →「查看海拔」（位于「查看氣溫」上方），弹框展示海拔（m）与 `x,y,z`（x=经度、y=纬度、z=海拔，6 位小数），点数值可复制。高程来自 Open-Meteo Forecast API 的 `elevation` 字段（Copernicus DEM 模型网格值，免 Key，CC BY 4.0 署名）
- **查看气温**：右键 / 长按地图坐标 →「查看氣溫」（菜单位于「查看海拔」下方），弹框展示当前气温（体感/湿度/风速/天气现象）与未来 3 天最高/最低温大图标卡片；「查看詳細」跳转 Windy 该坐标天气详情页。数据来自 Open-Meteo（免 Key，CC BY 4.0 署名）
- **桌面设置**：无边框模式（Ctrl+Alt+B 切换）、HTTP 代理（勾选状态即时生效并刷新）、图内标注拖动与属性编辑、双窗口视口同步

## 系统要求

- Android 7.0（API 24）及以上
- 桌面版：Linux（deb 包，GTK4 + WebKitGTK）
- 在线底图需联网；不联网时仍可渲染无底图的 KML，或使用离线模式

## 安装

从 GitHub Releases 下载 `kmlens-release-<版本>.apk`（全量包，正式签名），或：

```bash
adb install -r kmlens-release-<版本>.apk
```

桌面版（Linux，Debian/Ubuntu 系）一键安装：

```bash
curl -fsSL https://raw.githubusercontent.com/ayoblock/kmlens/main/install.sh | bash
```

> 国内加速：`curl -fsSL .../install.sh | GH_PROXY=https://mirror.ghproxy.com bash`（镜像需同时代理 raw.githubusercontent.com、github.com 与 api.github.com）。
> 指定版本：`KMLENS_VERSION=0.32.2`。也可从 [Releases](https://github.com/ayoblock/kmlens/releases) 手动下载 `kmlens_<版本>_amd64.deb` 后 `sudo apt install ./…deb`。

## 构建

在 Ubuntu / Linux 环境（macOS 同理，替换 env.sh 中的本机路径即可）：

```bash
source scripts/env.sh                   # 加载 SDK/JDK/Gradle/真机环境
bash scripts/build_webview.sh           # 从 legacy/Local KML.html 重建 assets/kmlens/index.html
bash gradlew testDebugUnitTest coverageGate lintRelease verifyReleaseBudget stageRelease  # 完整门禁出包：单测 → 覆盖率 → lint → 预算 → dist/
bash scripts/install_latest.sh          # 安装 dist/ 内最新版到真机
```

`scripts/env.sh` 自动探测本机 Android 环境（SDK + JDK 21 + Gradle 缓存）。图标资产如需重建：`bash scripts/make_icons.sh`（依赖 Python Pillow）。

## 技术栈

原生壳 + WebView（WebViewAssetLoader 以 `https://appassets.androidplatform.net` 加载本地资产），Leaflet 1.9.4 + noUiSlider 15.7.0 + turf 6.5 全部离线打包；`:domain` 为纯 Kotlin 纯函数层（JaCoCo 覆盖率门禁 ≥70%）；包体预算 ≤8 MB。

## 近期修复（桌面 0.29.2 → 0.32.2 / Android 1.9.8）

- **新增多 KML 叠加**（桌面）：图层栏「疊加」开关开启后，载入新 KML / QGIS 工程保留已有图层并追加到同一张图（关闭则按原行为替换）；「圖層」面板可逐档显隐与移除，标注/折叠按单文档键共用
- **Android 天气弹框专项布局**（不影响桌面）：三天温度卡片改竖排（图标在上、数据在下），当前温度图标放大，「体感」之后的小字（湿度/风速/时间）移到第二行
- **查看气温对齐 Android**：右键 / 长按坐标均可「查看氣溫」，菜单项上移至「新增標註」之下；三天温度卡片天气图标放大（约占卡片三分之一）

- 修复气温弹框「查看详细」跳转无效：改用 Windy 坐标详情页（原 Open-Meteo 首页不接收坐标参数）
- 修复气温弹框「查看详细」按钮无跳转、关闭按钮与点击框外无法关闭（长按绑定被地图初始化异常中断）
- 气温弹框新增 Esc 键关闭；三天温度卡片改为图标在左、数值在右
- **新增查看气温**：右键 / 长按坐标 →「查看氣溫」，弹框展示当前气温与未来 3 天温度卡片（含天气图标），可跳转 Windy 坐标详情页看详情
- **新增街景查看**：右键 / 长按坐标直达 Google 街景（免 Key 交互全景）/ Mapillary 交互影像，面板内可切换；标题栏「跳轉網頁版」一键打开同坐标街景网页版
- 修复有街景覆盖的坐标点 Google 街景 iframe 黑屏（改用坐标检索嵌入格式，自动吸附最近全景）
- 修复窄屏街景弹窗标题栏元素重叠，顶部样式对齐参考图（坐标、跳转按钮、关闭与标签分行显示）
- 新增桌面 Ctrl+Alt+B 切换无边框模式
- Android 街景能力与桌面对齐：长按坐标入口、Mapillary Token 本机持久化、同坐标跳转网页版
- 修复部分 Linux 环境地图画布消失（WebKitGTK DMABUF 渲染器兼容，自动回退共享内存）
- 修复大量要素时标签随地图拖动消失（标签上限 + 位置同步）
- 修复时间轴含未来年份的数据默认不显示（资料全距自动全显）
- 修复街景 Key 与代理设置不保存、重启后丢失
- 修复代理对话框恒显空值、代理与无边框模式勾选状态不刷新

## 文档索引

| 文档 | 内容 |
|---|---|
| [docs/KANBAN.md](docs/KANBAN.md) | **权威看板**：逐轮变更流水账（版本对、门禁数据、验证边界、产物哈希） |
| [docs/01-工程文档.md](docs/01-工程文档.md) | 模块划分、门禁体系、产物表 |
| [docs/02-实现文档.md](docs/02-实现文档.md) | 内核与桥接实现要点 |

## License

[MIT](LICENSE)
