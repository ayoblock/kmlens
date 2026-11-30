package com.kmlens.domain

/**
 * R9：GPX → GeoJSON（D14-1）。
 *
 * 映射：wpt→Point；rte→LineString（rtept 序列）；trk→每個 trkseg 一條 LineString。
 * 屬性：name/desc/ele/time；trkpt 時間序列進 times[]，首末時間折算十進制年進
 * timespan_begin/end（對接內核年份時間軸）。
 *
 * 純 Kotlin 實現，無第三方依賴；失敗拋 IllegalArgumentException（中文原因）。
 */
object GpxConverter {

    /** times 陣列上限，超出則截斷並標記 times_truncated（避免超大 payload） */
    private const val MAX_TIMES = 2000

    data class Result(val geoJson: String, val points: Int, val lines: Int)

    fun convert(xml: String): Result {
        val root = MiniXml.parse(xml)
        if (root.name != "gpx") throw IllegalArgumentException("根元素不是 <gpx>")

        val feats = ArrayList<String>()
        var points = 0
        var lines = 0

        root.childrenNamed("wpt").forEach { w ->
            pointFeature(w)?.let {
                feats.add(it)
                points++
            }
        }
        root.childrenNamed("rte").forEach { r ->
            routeFeature(r)?.let {
                feats.add(it)
                lines++
            }
        }
        root.childrenNamed("trk").forEach { trk ->
            val segs = trk.childrenNamed("trkseg")
            if (segs.isEmpty()) {
                // 無 trkseg 的退化形態：trkpt 直接掛在 trk 下
                lineFeature(trk, trk, 0)?.let {
                    feats.add(it)
                    lines++
                }
            } else {
                segs.forEachIndexed { idx, seg ->
                    lineFeature(seg, trk, idx)?.let {
                        feats.add(it)
                        lines++
                    }
                }
            }
        }
        if (feats.isEmpty()) throw IllegalArgumentException("GPX 內無可解析要素")

        val name = root.textOf("name").ifEmpty {
            root.child("metadata")?.textOf("name").orEmpty()
        }.ifEmpty { "GPX" }
        return Result(GeoJson.featureCollection(name, feats), points, lines)
    }

    private fun pointFeature(w: XmlNode): String? {
        val lon = w.attr("lon")?.trim()?.toDoubleOrNull() ?: return null
        val lat = w.attr("lat")?.trim()?.toDoubleOrNull() ?: return null
        if (!lon.isFinite() || !lat.isFinite()) return null
        if (lon < -180.0 || lon > 180.0 || lat < -90.0 || lat > 90.0) return null
        val time = w.textOf("time")
        val props = linkedMapOf<String, Any?>(
            "name" to w.textOf("name").ifEmpty { "航點" },
            "desc" to w.textOf("desc"),
            "ele" to w.textOf("ele"),
            "time" to time,
            "layer" to "GPX"
        )
        IsoTime.decimalYear(time)?.let { props["timespan_begin"] = it; props["timespan_end"] = it }
        return GeoJson.feature(GeoJson.point(lon, lat), props)
    }

    private fun routeFeature(rte: XmlNode): String? {
        val pts = rte.childrenNamed("rtept")
        return buildLine(pts, rte, rte, null)
    }

    private fun lineFeature(seg: XmlNode, trk: XmlNode, idx: Int): String? =
        buildLine(seg.childrenNamed("trkpt"), seg, trk, idx)

    /** 航點序列 → LineString 要素（trkpt/rtept 共用） */
    private fun buildLine(
        pts: List<XmlNode>,
        seg: XmlNode,
        owner: XmlNode,
        segIdx: Int?
    ): String? {
        if (pts.size < 2) return null
        val coords = ArrayList<DoubleArray>()
        val times = ArrayList<String?>()
        for (p in pts) {
            val lon = p.attr("lon")?.trim()?.toDoubleOrNull()
            val lat = p.attr("lat")?.trim()?.toDoubleOrNull()
            if (lon == null || lat == null || !lon.isFinite() || !lat.isFinite()) continue
            if (lon < -180.0 || lon > 180.0 || lat < -90.0 || lat > 90.0) continue
            coords.add(doubleArrayOf(lon, lat))
            times.add(p.textOf("time").ifEmpty { null })
        }
        if (coords.size < 2) return null

        val ownerName = owner.textOf("name")
        val segName = seg.textOf("name")
        val base = listOf(ownerName, segName).filter { it.isNotEmpty() }.joinToString(" · ")
        val label = when {
            base.isEmpty() -> if (segIdx == null) "航線" else "航跡 $segIdx"
            segIdx == null -> base
            else -> "$base #$segIdx"
        }

        val props = linkedMapOf<String, Any?>(
            "name" to label,
            "desc" to owner.textOf("desc"),
            "layer" to "GPX"
        )
        // 時間序列（與坐標等長；超出上限截斷）
        val capped = times.take(MAX_TIMES)
        props["times"] = RawJson(GeoJson.stringArray(capped))
        if (times.size > MAX_TIMES) props["times_truncated"] = true

        val first = capped.firstOrNull { !it.isNullOrEmpty() }
        val last = capped.lastOrNull { !it.isNullOrEmpty() }
        val begin = IsoTime.decimalYear(first)
        val end = IsoTime.decimalYear(last)
        if (begin != null) props["timespan_begin"] = begin
        if (end != null) props["timespan_end"] = end

        return GeoJson.feature(GeoJson.lineString(coords), props)
    }
}
