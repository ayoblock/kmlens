package com.kmlens.domain

/**
 * assetFileMap：assets 路径 → CDN 源映射，构建期/启动期校验防漏打包。
 */
object AssetFileMap {
    /** WebView 产物必需文件 → CDN 源（溯源用，不在线加载）。 */
    val REQUIRED_ASSETS: Map<String, String> = mapOf(
        "kmlens/index.html" to "legacy/Local KML.html（scripts/build_webview.ps1 重建）",
        "kmlens/leaflet/leaflet.css" to "https://unpkg.com/leaflet@1.9.4/dist/leaflet.css",
        "kmlens/leaflet/leaflet.js" to "https://unpkg.com/leaflet@1.9.4/dist/leaflet.js",
        "kmlens/nouislider/nouislider.min.css" to "https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.css",
        "kmlens/nouislider/nouislider.min.js" to "https://cdn.jsdelivr.net/npm/nouislider@15.7.0/dist/nouislider.min.js",
        "kmlens/turf/turf.min.js" to "https://cdn.jsdelivr.net/npm/@turf/turf@6.5.0/turf.min.js（轨迹回放，R3）",
        "kmlens/shp/shp.min.js" to "https://unpkg.com/shpjs@6.1.0/dist/shp.min.js（zip 打包 shapefile，R6）",
        "kmlens/rotate/leaflet-rotate.js" to "https://unpkg.com/leaflet-rotate@0.6.2/dist/leaflet-rotate.js（旋转/伪3D，R31）",
        "kmlens/data/sample.kml" to "内置示例数据"
    )

    /** 返回缺失的必需资产路径列表；空 = 打包完整。 */
    fun findMissing(packaged: List<String>): List<String> =
        REQUIRED_ASSETS.keys.filter { it !in packaged.toSet() }.sorted()
}
