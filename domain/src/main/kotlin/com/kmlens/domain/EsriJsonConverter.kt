package com.kmlens.domain

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.jsonObject

/**
 * R34：ESRIJSON（ArcGIS REST feature JSON）→ GeoJSON FeatureCollection。
 *
 * 兼容形态：
 * - 顶层 features 数组；{ featureSet: { features } }；{ featureCollection: { layers[].featureSet.features } }；
 * - 单要素 { geometry, attributes }。
 * 几何：point{x,y}、polyline{paths}、polygon{rings}、multipoint{points}、envelope{xmin..}。
 * 坐标系：spatialReference.wkid/latestWkid——4326/4269/4490 恒等（4269/4490 米级近似 WGS84），
 * 3857/102100/102113 走 Web Mercator 逆变换；其余 srs 明确报错。缺 SR 时按 WGS84 处理。
 */
object EsriJsonConverter {

    data class Result(val geoJson: String, val loaded: Int, val skipped: Int)

    private val json = Json

    private val IDENTITY = setOf(4326, 4269, 4490)
    private val MERCATOR = setOf(3857, 102100, 102113)

    fun convert(text: String): Result {
        val root = runCatching { json.parseToJsonElement(text).jsonObject }
            .getOrElse { throw IllegalArgumentException("ESRIJSON 解析失敗：${it.message}") }

        val srId = detectSrs(root)
        val feats = mutableListOf<String>()
        var skipped = 0

        // 单要素形态优先
        if (root.containsKey("geometry") && root.containsKey("attributes")) {
            emit(root, srId)?.let { feats.add(it) } ?: run { skipped++ }
            return Result(GeoJson.featureCollection("esrijson", feats), feats.size, skipped)
        }

        val featureLists = collectFeatures(root)
        if (featureLists.isEmpty()) throw IllegalArgumentException("未找到 features/featureSet/featureCollection 結構")
        for (f in featureLists) {
            val obj = f as? JsonObject ?: run { skipped++; continue }
            emit(obj, srId)?.let { feats.add(it) } ?: run { skipped++ }
        }
        return Result(GeoJson.featureCollection("esrijson", feats), feats.size, skipped)
    }

    private fun collectFeatures(root: JsonObject): List<JsonElement> {
        (root["features"] as? JsonArray)?.let { return it }
        (root["featureSet"] as? JsonObject)?.let { fs ->
            (fs["features"] as? JsonArray)?.let { return it }
        }
        (root["featureCollection"] as? JsonObject)?.let { fc ->
            (fc["layers"] as? JsonArray)?.let { layers ->
                val out = mutableListOf<JsonElement>()
                for (l in layers) {
                    val o = l as? JsonObject ?: continue
                    val fs = o["featureSet"] as? JsonObject ?: continue
                    (fs["features"] as? JsonArray)?.let { out.addAll(it) }
                }
                if (out.isNotEmpty()) return out
            }
        }
        return emptyList()
    }

    /** SR 判定：root.spatialReference 优先，其次首个 geometry.spatialReference；缺省 4326 */
    private fun detectSrs(root: JsonObject): Int {
        root["spatialReference"]?.let { wkidOf(it)?.let { id -> return id } }
        val features = collectFeatures(root)
        for (f in features) {
            val o = f as? JsonObject ?: continue
            val g = o["geometry"] as? JsonObject ?: continue
            g["spatialReference"]?.let { wkidOf(it)?.let { id -> return id } }
        }
        val single = root["geometry"] as? JsonObject
        single?.get("spatialReference")?.let { wkidOf(it)?.let { id -> return id } }
        return 4326
    }

    private fun wkidOf(el: JsonElement): Int? {
        val o = el as? JsonObject ?: return null
        val w = o["latestWkid"]?.jsonPrim()?.intOrNull
            ?: o["wkid"]?.jsonPrim()?.intOrNull
            ?: return null
        return when (w) {
            in IDENTITY -> w
            in MERCATOR -> 3857
            else -> w // 让 toWgs84 判定不支持的 srs
        }
    }

    private fun JsonElement?.jsonPrim(): JsonPrimitive? = this as? JsonPrimitive

    private fun toWgs84(x: Double, y: Double, srs: Int): DoubleArray =
        GeoSrs.toWgs84(x, y, srs) ?: throw IllegalArgumentException("不支援的坐標系 EPSG:$srs")

    /** 位置数组 [x,y(,z(,m))] → (lon,lat)，附加维吞掉 */
    private fun pos(arr: JsonArray, srs: Int): DoubleArray? {
        if (arr.size < 2) return null
        val x = arr[0].jsonPrim()?.doubleOrNull ?: return null
        val y = arr[1].jsonPrim()?.doubleOrNull ?: return null
        return toWgs84(x, y, srs)
    }

    private fun pathsToLines(paths: JsonArray, srs: Int): List<List<DoubleArray>> =
        paths.mapNotNull { p -> (p as? JsonArray)?.let { line -> line.mapNotNull { (it as? JsonArray)?.let { q -> pos(q, srs) } } } }

    private fun ptJson(p: DoubleArray): String = "[${J.num(p[0])},${J.num(p[1])}]"
    private fun ptsJson(ps: List<DoubleArray>): String = ps.joinToString(",", "[", "]") { ptJson(it) }
    private fun linesJson(type: String, lines: List<List<DoubleArray>>): String =
        """{"type":"$type","coordinates":[${lines.joinToString(",") { ptsJson(it) }}]}"""

    private fun geomJson(g: JsonObject, srs: Int): String? {
        return when {
            g.containsKey("x") -> {
                val x = g["x"]?.jsonPrim()?.doubleOrNull ?: return null
                val y = g["y"]?.jsonPrim()?.doubleOrNull ?: return null
                val ll = toWgs84(x, y, srs)
                GeoJson.point(ll[0], ll[1])
            }
            g.containsKey("xmin") -> {
                val x0 = g["xmin"]?.jsonPrim()?.doubleOrNull ?: return null
                val y0 = g["ymin"]?.jsonPrim()?.doubleOrNull ?: return null
                val x1 = g["xmax"]?.jsonPrim()?.doubleOrNull ?: return null
                val y1 = g["ymax"]?.jsonPrim()?.doubleOrNull ?: return null
                val a = toWgs84(x0, y0, srs); val b = toWgs84(x1, y0, srs)
                val c = toWgs84(x1, y1, srs); val d = toWgs84(x0, y1, srs)
                linesJson("Polygon", listOf(listOf(a, b, c, d, a)))
            }
            g.containsKey("paths") -> {
                val lines = pathsToLines(g["paths"] as? JsonArray ?: return null, srs).filter { it.size >= 2 }
                when (lines.size) {
                    0 -> null
                    1 -> GeoJson.lineString(lines[0])
                    else -> linesJson("MultiLineString", lines)
                }
            }
            g.containsKey("rings") -> {
                val rings = pathsToLines(g["rings"] as? JsonArray ?: return null, srs)
                if (rings.isEmpty()) null else linesJson("Polygon", rings)
            }
            g.containsKey("points") -> {
                val pts = pathsToLines(g["points"] as? JsonArray ?: return null, srs)
                    .mapNotNull { it.firstOrNull() }
                if (pts.isEmpty()) null else """{"type":"MultiPoint","coordinates":${ptsJson(pts)}}"""
            }
            else -> null
        }
    }

    private fun propsOf(attributes: JsonObject): Map<String, Any?> = buildMap {
        for ((k, v) in attributes) {
            if (v is JsonNull) continue
            when (v) {
                is JsonPrimitive -> when {
                    v.isString -> put(k, v.content)
                    v.booleanOrNull != null -> put(k, v.booleanOrNull as Boolean)
                    v.doubleOrNull != null -> put(k, v.doubleOrNull as Double)
                    else -> put(k, v.contentOrNull ?: continue)
                }
                is JsonObject -> put(k, v.toString())
                is JsonArray -> put(k, v.toString())
                else -> {}
            }
        }
    }

    /** 单要素 → Feature 字符串；null geometry 或不可识别几何计 skipped */
    private fun emit(obj: JsonObject, srs: Int): String? {
        val g = obj["geometry"]
        if (g is JsonNull || g == null) return null
        val go = g as? JsonObject ?: return null
        val geo = geomJson(go, srs) ?: return null
        val props = (obj["attributes"] as? JsonObject)?.let { propsOf(it) } ?: emptyMap()
        return GeoJson.feature(geo, props)
    }
}
