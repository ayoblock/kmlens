package com.kmlens.domain

/**
 * R9：CSV 座標表 → GeoJSON（D14-3 / D14-4）。
 *
 * 表頭嗅探：lat/latitude/緯度/y 與 lon/lng/long/longitude/經度/x；
 * 亦支援單列「經緯度/latlng/坐標」（值為 "lon,lat"）。
 * 前 5 個非空行內尋找表頭，命中後其餘行視為資料；無命中明確報錯（不猜測）。
 * 壞行跳過並計數，由調用方提示。
 */
object CsvConverter {

    private val LAT_NAMES = setOf(
        "lat", "latitude", "纬度", "緯度", "y", "ycoord", "y_coord", "point_y", "pointy"
    )
    private val LON_NAMES = setOf(
        "lon", "lng", "long", "longitude", "经度", "經度", "x", "xcoord", "x_coord", "point_x", "pointx"
    )
    private val COMBINED_NAMES = setOf(
        "经纬度", "經緯度", "经纬度坐标", "latlng", "latlon", "lonlat", "坐标", "坐標", "coords", "coordinates"
    )
    private val NAME_NAMES = setOf("name", "名称", "名稱", "title", "label", "标题", "標題")
    private val DESC_NAMES = setOf(
        "desc", "description", "描述", "備註", "备注", "note", "remark", "说明", "說明", "comment"
    )
    private val TIME_NAMES = setOf(
        "time", "timestamp", "datetime", "date", "日期", "时间", "時間", "日期时间", "日期時間"
    )

    /** R13：WKT 几何列候选名（QGIS 导出默认常为 wkt/geom/geometry） */
    private val WKT_NAMES = setOf(
        "wkt", "wkt_geometry", "geom", "geometry", "the_geom", "shape"
    )

    /** 表頭最多向前找的行數 */
    private const val HEADER_SCAN = 5

    data class Layout(
        val latCol: Int,
        val lonCol: Int,
        val combined: Boolean,
        val nameCol: Int?,
        val descCol: Int?,
        val timeCol: Int?,
        val wktCol: Int? = null
    )

    data class Result(val geoJson: String, val loaded: Int, val skipped: Int)

    /** 表頭嗅探：命中返回 Layout，未命中返回 null */
    fun sniff(header: List<String>): Layout? {
        val norm = header.map { normalize(it) }
        val combinedIdx = norm.indexOfFirst { it in COMBINED_NAMES }
        if (combinedIdx >= 0) {
            return Layout(
                latCol = combinedIdx, lonCol = combinedIdx, combined = true,
                nameCol = norm.indexOfFirst { it in NAME_NAMES }.takeIf { it >= 0 },
                descCol = norm.indexOfFirst { it in DESC_NAMES }.takeIf { it >= 0 },
                timeCol = norm.indexOfFirst { it in TIME_NAMES }.takeIf { it >= 0 }
            )
        }
        var latIdx = norm.indexOfFirst { it in LAT_NAMES }
        var lonIdx = norm.indexOfFirst { it in LON_NAMES }
        if (latIdx < 0 || lonIdx < 0) {
            // y/x 僅在沒有明確 lat/lon 時作為備選
            if (latIdx < 0) latIdx = norm.indexOfFirst { it in setOf("y", "ycoord", "y_coord") }
            if (lonIdx < 0) lonIdx = norm.indexOfFirst { it in setOf("x", "xcoord", "x_coord") }
        }
        if (latIdx < 0 || lonIdx < 0) {
            // R13：无经纬列时退回 WKT 几何列（QGIS 导出 CSV 默认形态）
            val wktIdx = norm.indexOfFirst { it in WKT_NAMES }
            if (wktIdx >= 0) {
                return Layout(
                    latCol = -1, lonCol = -1, combined = false,
                    nameCol = norm.indexOfFirst { it in NAME_NAMES }.takeIf { it >= 0 },
                    descCol = norm.indexOfFirst { it in DESC_NAMES }.takeIf { it >= 0 },
                    timeCol = norm.indexOfFirst { it in TIME_NAMES }.takeIf { it >= 0 },
                    wktCol = wktIdx
                )
            }
            return null
        }
        return Layout(
            latCol = latIdx, lonCol = lonIdx, combined = false,
            nameCol = norm.indexOfFirst { it in NAME_NAMES }.takeIf { it >= 0 },
            descCol = norm.indexOfFirst { it in DESC_NAMES }.takeIf { it >= 0 },
            timeCol = norm.indexOfFirst { it in TIME_NAMES }.takeIf { it >= 0 }
        )
    }

    fun convert(text: String): Result {
        val rows = parseRows(text)
        if (rows.isEmpty()) throw IllegalArgumentException("CSV 內容為空")

        var headerIdx = -1
        var layout: Layout? = null
        val limit = minOf(HEADER_SCAN, rows.size)
        for (i in 0 until limit) {
            val l = sniff(rows[i])
            if (l != null) {
                headerIdx = i
                layout = l
                break
            }
        }
        if (headerIdx < 0 || layout == null)
            throw IllegalArgumentException("未找到几何列（支援 lat/lon、y/x、單列經緯度或 WKT/geom 列）")

        val header = rows[headerIdx]
        val feats = ArrayList<String>()
        var skipped = 0
        var seq = 0
        for (i in headerIdx + 1 until rows.size) {
            val row = rows[i]
            if (row.all { it.isBlank() }) continue
            seq++
            val props = linkedMapOf<String, Any?>()
            for ((ci, cv) in row.withIndex()) {
                if (ci >= header.size) continue
                if (layout.wktCol != null && ci == layout.wktCol) continue   // R13：几何列不入属性弹窗
                val key = header[ci].trim()
                if (key.isEmpty()) continue
                props[key] = cv.trim()
            }
            val nm = layout.nameCol?.let { row.getOrNull(it)?.trim().orEmpty() }
                ?.takeIf { it.isNotEmpty() }
                ?: "點 $seq"
            props["name"] = nm
            props["layer"] = "CSV"
            layout.descCol?.let { di ->
                row.getOrNull(di)?.trim()?.takeIf { it.isNotEmpty() }?.let { props["desc"] = it }
            }
            layout.timeCol?.let { ti ->
                val tv = row.getOrNull(ti)?.trim().orEmpty()
                if (tv.isNotEmpty()) {
                    props["time"] = tv
                    IsoTime.decimalYear(tv)?.let { y ->
                        props["timespan_begin"] = y
                        props["timespan_end"] = y
                    }
                }
            }
            if (layout.wktCol != null) {
                // R13：WKT 几何列 → 任意类型几何
                val wkt = row.getOrNull(layout.wktCol)?.trim().orEmpty()
                val g = WktParser.parse(wkt)
                if (g == null) {
                    skipped++
                    continue
                }
                feats.add(GeoJson.feature(g, props))
                continue
            }
            val pair = extractPair(row, layout) ?: run {
                skipped++
                continue
            }
            feats.add(GeoJson.feature(GeoJson.point(pair[0], pair[1]), props))
        }
        if (feats.isEmpty()) throw IllegalArgumentException("CSV 無有效座標點")
        return Result(GeoJson.featureCollection("CSV", feats), feats.size, skipped)
    }

    /** 單列「經緯度」時值形如 "113.1,22.5" */
    private fun extractPair(row: List<String>, layout: Layout): DoubleArray? {
        if (layout.combined) {
            val raw = row.getOrNull(layout.latCol)?.trim().orEmpty()
            if (raw.isEmpty()) return null
            val parts = raw.split(',', '，', ' ', '\t').map { it.trim() }.filter { it.isNotEmpty() }
            if (parts.size < 2) return null
            val lon = parts[0].toDoubleOrNull() ?: return null
            val lat = parts[1].toDoubleOrNull() ?: return null
            return validPair(lon, lat)
        }
        val lat = row.getOrNull(layout.latCol)?.trim()?.toDoubleOrNull() ?: return null
        val lon = row.getOrNull(layout.lonCol)?.trim()?.toDoubleOrNull() ?: return null
        return validPair(lon, lat)
    }

    private fun validPair(lon: Double, lat: Double): DoubleArray? {
        if (!lon.isFinite() || !lat.isFinite()) return null
        if (lon < -180.0 || lon > 180.0 || lat < -90.0 || lat > 90.0) return null
        return doubleArrayOf(lon, lat)
    }

    private fun normalize(s: String): String =
        s.replace("\uFEFF", "").trim().lowercase()

    /** RFC4180 風格 CSV 解析（支援引號內逗號與換行） */
    fun parseRows(text: String): List<List<String>> {
        val rows = ArrayList<List<String>>()
        var row = ArrayList<String>()
        val sb = StringBuilder()
        var i = 0
        val n = text.length
        var inQuotes = false
        while (i < n) {
            val c = text[i]
            if (inQuotes) {
                if (c == '"') {
                    if (i + 1 < n && text[i + 1] == '"') {
                        sb.append('"')
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i++
                    continue
                }
                sb.append(c)
                i++
                continue
            }
            when (c) {
                '"' -> {
                    inQuotes = true
                    i++
                }
                ',' -> {
                    row.add(sb.toString())
                    sb.setLength(0)
                    i++
                }
                '\r' -> {
                    i++
                }
                '\n' -> {
                    row.add(sb.toString())
                    sb.setLength(0)
                    rows.add(row)
                    row = ArrayList()
                    i++
                }
                else -> {
                    sb.append(c)
                    i++
                }
            }
        }
        if (sb.isNotEmpty() || row.isNotEmpty()) {
            row.add(sb.toString())
            rows.add(row)
        }
        return rows
    }
}
