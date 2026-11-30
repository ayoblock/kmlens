# Kmlens: KML KMZ Viewer

轻量 Android 应用，用于在手机上**点开即看**本地 KML/KMZ 文件：从文件管理器经"打开方式"直达，无 CDN 等待，图层树 + 全要素渲染 + 时间轴 + 轨迹回放动画。

## 功能

- **秒开本地文件**：系统"打开方式"接管 `.kml` / `.kmz`（标准 MIME 注册），应用内也可经 SAF 选择文件；KMZ 由原生解压（优先 `doc.kml`，否则取最大 `.kml` 条目）
- **全要素渲染**：Point / LineString / Polygon / MultiGeometry，Style / StyleMap 解析，Leaflet 渲染
- **图层树**：Folder 层级勾选、全开/全关/反选、名称筛选、点选缩放
- **要素列表**：名称/描述搜索、按当前年份过滤、点选定位并弹窗
- **时间轴**：TimeSpan / TimeStamp / ExtendedData 回退，拖动 + 跳转 + 预设区间
- **轨迹回放**：底栏「▶ 回放」，橙色动点沿原轨迹推进（turf 沿线插值）
- **底图**：Esri 深灰/影像/地形/浅灰/街道，在线切换
- **最近文件**：持久化授权，上限 10 条，底栏「最近」直达
- **懒渲染**：折叠的 Folder 不构建图层，大文件流畅展开

## 系统要求

- Android 7.0（API 24）及以上
- 在线底图需联网；不联网时仍可渲染无底图的 KML

## 构建

Windows（PowerShell）：
```powershell
. scripts/env.ps1
pwsh scripts/build_webview.ps1     # 从 legacy/Local KML.html 重建 assets/kmlens/index.html
gradle stageRelease                # 门禁：单测 → 覆盖率 → lint → 包体预算 → 出包 dist/
adb install -r dist/kmlens-universal-release-<version>.apk
```

Linux / macOS：
```bash
ANDROID_HOME=<SDK> GRADLE_USER_HOME=<缓存> bash gradlew stageRelease
bash scripts/install_latest.sh
```

## 技术栈

原生壳 + WebView（WebViewAssetLoader 以 `https://appassets.androidplatform.net` 加载本地资产），Leaflet 1.9.4 + noUiSlider 15.7.0 + turf 6.5 全部离线打包；`:domain` 为纯 Kotlin 纯函数层（JaCoCo 覆盖率门禁 ≥70%）；包体预算 ≤8 MB。

## License

[MIT](LICENSE)
