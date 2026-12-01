package com.kmlens.domain

/**
 * R13：WKT（Well-Known Text，OGIS 简单要素）→ GeoJSON 几何 JSON。
 *
 * 覆盖 QGIS「导出 CSV（WKT 几何列）」与 .wkt 文本文件两大来源：
 * POINT / MULTIPOINT / LINESTRING / MULTILINESTRING / POLYGON / MULTIPOLYGON /
 * GEOMETRYCOLLECTION，大小写不敏感，支持 EMPTY 与 Z/M/ZM 附加维（仅取前两维 lon/lat）。
 * 解析失败返回 null（调用方按坏行跳过），不抛异常——CSV 逐行容错依赖此约定。
 */
object WktParser {

    private val TYPES = listOf(
        "GEOMETRYCOLLECTION", "MULTIPOLYGON", "MULTILINESTRING", "MULTIPOINT",
        "LINESTRING", "POLYGON", "POINT"
    )

    private val NUM = Regex("""[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?""")

    /** 值是否像 WKT（类型关键字开头）——CSV 表头嗅探的兜底判据 */
    fun looksLikeWkt(s: String): Boolean {
        val t = s.trim()
        if (t.isEmpty()) return false
        val u = t.uppercase()
        return TYPES.any { u.startsWith(it) } && (u.contains('(') || u.endsWith("EMPTY"))
    }

    /** 解析单个 WKT 字符串 → 几何 JSON；失败/尾部残留 → null */
    fun parse(input: String): String? {
        val p = P(input.trim())
        val g = p.geometry() ?: return null
        p.ws()
        return if (p.i < p.s.length) null else g
    }

    private class P(val s: String) {
        var i = 0

        fun ws() {
            while (i < s.length && s[i].isWhitespace()) i++
        }

        fun lit(k: String): Boolean {
            ws()
            return if (s.regionMatches(i, k, 0, k.length, ignoreCase = true)) {
                i += k.length; true
            } else false
        }

        /** 类型后的维度标记 Z / M / ZM（吞掉，不影响输出） */
        fun dims() {
            ws()
            val c = s.getOrNull(i)?.uppercaseChar()
            if (c == 'Z' && s.getOrNull(i + 1)?.uppercaseChar() == 'M') {
                i += 2
            } else if (c == 'Z' || c == 'M') {
                val j = i + 1
                if (j >= s.length || s[j].isWhitespace() || s[j] == '(') i++
            }
        }

        fun num(): Double? {
            ws()
            val m = NUM.matchAt(s, i) ?: return null
            i += m.value.length
            return m.value.toDoubleOrNull()
        }

        /** 单坐标：lon lat [z] [m] → "[lon,lat]"（附加维吞掉）；少于两维 → null */
        fun coord(): String? {
            val lon = num() ?: return null
            val lat = num() ?: return null
            repeat(2) {          // 最多吞 Z、M 两维
                val mark = i
                if (num() == null) i = mark
            }
            return "[${J.num(lon)},${J.num(lat)}]"
        }

        /** 坐标序列（ring / line）：`( c1, c2, … )` */
        fun coordSeq(): List<String>? {
            if (!lit("(")) return null
            val out = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                val c = coord() ?: return null
                out.add(c)
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return out
        }

        fun pointBody(): String? {
            if (!lit("(")) return null
            val c = coord() ?: return null
            ws()
            return if (lit(")")) """{"type":"Point","coordinates":$c}""" else null
        }

        fun lineBody(): String? {
            val cs = coordSeq() ?: return null
            return """{"type":"LineString","coordinates":[${cs.joinToString(",")}]}"""
        }

        fun polyBody(): String? {
            if (!lit("(")) return null
            val rings = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                val ring = coordSeq() ?: return null
                rings.add("[${ring.joinToString(",")}]")
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return """{"type":"Polygon","coordinates":[${rings.joinToString(",")}]}"""
        }

        fun multiPointBody(): String? {
            if (!lit("(")) return null
            val items = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                // 两种形态：((1 1),(2 2)) 与 (1 1, 2 2)——括号形态只取裸坐标对
                val it: String = if (s.getOrNull(i) == '(') {
                    lit("(")
                    val c = coord() ?: return null
                    ws()
                    if (!lit(")")) return null
                    c
                } else {
                    coord() ?: return null
                }
                items.add(it)
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return """{"type":"MultiPoint","coordinates":[${items.joinToString(",")}]}"""
        }

        fun multiLineBody(): String? {
            if (!lit("(")) return null
            val items = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                val ls = lineBody() ?: return null
                items.add(ls.substringAfter("\"coordinates\":"))
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return """{"type":"MultiLineString","coordinates":[${items.joinToString(",")}]}"""
        }

        fun multiPolyBody(): String? {
            if (!lit("(")) return null
            val items = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                val poly = polyBody() ?: return null
                items.add(poly.substringAfter("\"coordinates\":"))
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return """{"type":"MultiPolygon","coordinates":[${items.joinToString(",")}]}"""
        }

        fun collBody(): String? {
            if (!lit("(")) return null
            val gs = ArrayList<String>()
            while (true) {
                ws()
                if (lit(")")) break
                val g = geometry() ?: return null
                gs.add(g)
                ws()
                if (lit(",")) continue
                if (lit(")")) break
                return null
            }
            return """{"type":"GeometryCollection","geometries":[${gs.joinToString(",")}]}"""
        }

        fun geometry(): String? {
            ws()
            val save = i
            for (t in TYPES) {
                if (!lit(t)) { i = save; continue }
                dims()
                ws()
                val g = when (t) {
                    "POINT" ->
                        if (lit("EMPTY")) """{"type":"Point","coordinates":[]}""" else pointBody()
                    "LINESTRING" ->
                        if (lit("EMPTY")) """{"type":"LineString","coordinates":[]}""" else lineBody()
                    "POLYGON" ->
                        if (lit("EMPTY")) """{"type":"Polygon","coordinates":[]}""" else polyBody()
                    "MULTIPOINT" ->
                        if (lit("EMPTY")) """{"type":"MultiPoint","coordinates":[]}""" else multiPointBody()
                    "MULTILINESTRING" ->
                        if (lit("EMPTY")) """{"type":"MultiLineString","coordinates":[]}""" else multiLineBody()
                    "MULTIPOLYGON" ->
                        if (lit("EMPTY")) """{"type":"MultiPolygon","coordinates":[]}""" else multiPolyBody()
                    else ->
                        if (lit("EMPTY")) """{"type":"GeometryCollection","geometries":[]}""" else collBody()
                } ?: return null
                return g
            }
            return null
        }
    }

    data class FileResult(val geoJson: String, val loaded: Int, val skipped: Int)

    /**
     * .wkt 文本文件 → FeatureCollection：逐行一条几何。
     * 容忍「id<TAB|;>WKT」前缀形态（自首个类型关键字起解析）。
     */
    fun convertFile(text: String): FileResult {
        val feats = ArrayList<String>()
        var skipped = 0
        var seq = 0
        for (raw in text.lineSequence()) {
            val line = raw.trim()
            if (line.isEmpty()) continue
            val u = line.uppercase()
            val start = TYPES.mapNotNull { u.indexOf(it) }.filter { it >= 0 }.minOrNull()
            // 无几何关键字（表头/注释/纯文本）→ 忽略不计数；仅「有关键字但解析失败」计 skipped
                ?: continue
            val rest = u.substring(start)
            // 关键字后无括号/EMPTY（如「id<TAB>wkt」表头行）→ 非数据行，忽略不计数
            if (!rest.contains('(') && !rest.endsWith("EMPTY")) continue
            val g = parse(line.substring(start))
            if (g == null) {
                skipped++; continue
            }
            seq++
            feats.add(GeoJson.feature(g, linkedMapOf("name" to "WKT $seq", "layer" to "WKT")))
        }
        if (feats.isEmpty()) throw IllegalArgumentException("WKT 文件无有效几何")
        return FileResult(GeoJson.featureCollection("WKT", feats), feats.size, skipped)
    }
}
