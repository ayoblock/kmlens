package com.kmlens.domain

/**
 * D-打开白名单：按扩展名放行 kml/kmz/xml/txt/geojson/json/gpkg/zip，
 * R9 新增 gpx/csv/geojsonl/ndjson/jsonl/shp，R13 新增 wkt。
 * R34 新增 topojson/esrijson（内核原生解析）与 mbtiles（壳层 SQLite 瓦片供给）。
 * 无扩展名、语义名兜底一律拒绝——不信任 provider 传来的任何信息。
 * zip 仅指打包 shapefile（shpjs 解析）；VIEW intent 不注册 zip MIME，只从 SAF 入口进入（D12）。
 * R9：.shp 亦仅 SAF 入口（散檔案需同名 sidecar，无法凭单一 intent 补齐）。
 */
object DisplayNameWhitelist {
    val ALLOWED_EXTENSIONS = setOf(
        "kml", "kmz", "xml", "txt", "geojson", "json", "gpkg", "zip",
        "gpx", "csv", "geojsonl", "ndjson", "jsonl", "shp", "wkt",
        "topojson", "esrijson", "mbtiles"
    )

    /** 返回 true 表示允许打开。null/空名/无扩展名 → 拒绝。 */
    fun allow(name: String?): Boolean {
        if (name.isNullOrBlank()) return false
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return false
        val ext = name.substring(dot + 1).lowercase()
        return ext in ALLOWED_EXTENSIONS
    }
}
