package com.kmlens.domain

/**
 * intentMimeMatcher：按 MIME + 扩展名判断 Kmlens 是否可处理。
 * intent-filter（D7）只注册标准 MIME；代码兜底按扩展名放行 kml/kmz。
 * R9（D14-4/D14-6）：新增 application/gpx+xml、text/csv；
 * GeoJSONSeq 三扩展名复用 application/geo+json；.shp 不注册 VIEW intent（仅 SAF）。
 */
object IntentMimeMatcher {
    val MIME_WHITELIST = setOf(
        "application/vnd.google-earth.kml+xml",
        "application/vnd.google-earth.kmz",
        "application/geo+json",
        "application/geopackage+sqlite",
        "text/xml",
        "application/gpx+xml",
        "text/csv"
    )
    private val EXT_MIME = mapOf(
        "kml" to "application/vnd.google-earth.kml+xml",
        "kmz" to "application/vnd.google-earth.kmz",
        "geojson" to "application/geo+json",
        "json" to "application/geo+json",
        "gpkg" to "application/geopackage+sqlite",
        "gpx" to "application/gpx+xml",
        "csv" to "text/csv",
        "geojsonl" to "application/geo+json",
        "ndjson" to "application/geo+json",
        "jsonl" to "application/geo+json"
    )

    /**
     * @param mimeType intent 中的 MIME，可能为空或通配符
     * @param displayName provider 返回的显示名，可为空
     */
    fun canHandle(mimeType: String?, displayName: String?): Boolean {
        if (mimeType != null && mimeType.lowercase() in MIME_WHITELIST) return true
        if (displayName.isNullOrBlank()) return false
        val dot = displayName.lastIndexOf('.')
        if (dot <= 0 || dot == displayName.length - 1) return false
        val ext = displayName.substring(dot + 1).lowercase()
        // 扩展名兜底只认已登记格式（xml/txt 仅在标准 MIME 命中时放行；shp 仅 SAF 入口，不在此列）
        if (ext !in EXT_MIME) return false
        // MIME 与扩展名冲突时不放行（如 octet-stream 之外的错误类型标注除外，通配放行）
        return mimeType == null || mimeType.isBlank() ||
            mimeType == "*/*" || mimeType.lowercase() == EXT_MIME[ext] ||
            mimeType.lowercase() == "application/octet-stream"
    }
}
