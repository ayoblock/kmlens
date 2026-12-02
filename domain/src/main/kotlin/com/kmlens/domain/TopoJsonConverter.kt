package com.kmlens.domain

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * R34：TopoJSON → GeoJSON（FeatureCollection）。
 *
 * 支持完整规范子集：
 * - transform（scale/translate）+ arcs delta 解码；无 transform 时坐标视为绝对值；
 * - 对象类型：Point/MultiPoint/LineString/MultiLineString/Polygon/MultiPolygon/GeometryCollection；
 * - arc 负索引 = 反向弧（~i 取 -i-1），弧拼接去除重复衔接点；
 * - properties 平铺进 Feature。
 * 解析失败抛 IllegalArgumentException（由壳层统一提示），不规范几何计 skipped 不中断。
 */
object TopoJsonConverter {

    data class Result(val geoJson: String, val loaded: Int, val skipped: Int)

    private val json = Json

    fun convert(text: String): Result {
        val root = runCatching { json.parseToJsonElement(text).jsonObject }
            .getOrElse { throw IllegalArgumentException("TopoJSON 解析失敗：${it.message}") }
        if (root["type"]?.jsonPrimitive?.contentOrNull != "Topology")
            throw IllegalArgumentException("非 Topology 類型（type 必須為 \"Topology\"）")

        // transform：kx/ky/tx/ty；缺省时坐标已是绝对值（scale=1, translate=0）
        val (kx, ky, tx, ty) = root["transform"]?.let { tf ->
            val o = tf as? JsonObject ?: throw IllegalArgumentException("transform 必須為對象")
            val sc = o["scale"] as? JsonArray ?: throw IllegalArgumentException("transform.scale 必須為 [sx,sy]")
            val tr = o["translate"] as? JsonArray ?: throw IllegalArgumentException("transform.translate 必須為 [tx,ty]")
            Quad(sc[0].dbl(1.0), sc[1].dbl(1.0), tr[0].dbl(0.0), tr[1].dbl(0.0))
        } ?: Quad(1.0, 1.0, 0.0, 0.0)

        // arcs delta 解码 → 绝对坐标（已变换）
        val arcsRaw = root["arcs"] as? JsonArray ?: throw IllegalArgumentException("arcs 必須為數組")
        val arcs = arcsRaw.map { arc ->
            val pts = arc as? JsonArray ?: throw IllegalArgumentException("arc 必須為點陣列")
            var ax = 0.0; var ay = 0.0
            pts.map { p ->
                val xy = p as? JsonArray ?: throw IllegalArgumentException("arc 點必須為 [dx,dy]")
                ax += xy[0].dbl(0.0); ay += xy[1].dbl(0.0)
                doubleArrayOf(ax * kx + tx, ay * ky + ty)
            }
        }

        val objects = root["objects"] as? JsonObject ?: throw IllegalArgumentException("objects 必須為對象")
        val feats = mutableListOf<String>()
        var skipped = 0
        for ((_, el) in objects) {
            val obj = el as? JsonObject ?: run { skipped++; continue }
            when (obj["type"]?.jsonPrimitive?.contentOrNull) {
                "GeometryCollection" -> {
                    val gs = obj["geometries"] as? JsonArray ?: run { skipped++; continue }
                    for (g in gs) {
                        val geo = g as? JsonObject ?: run { skipped++; continue }
                        emitGeometry(geo, arcs)?.let { feats.add(it) } ?: run { skipped++ }
                    }
                }
                null -> skipped++
                else -> emitGeometry(obj, arcs)?.let { feats.add(it) } ?: run { skipped++ }
            }
        }
        if (feats.isEmpty() && skipped == 0) skipped = objects.size
        val fcName = root["name"]?.jsonPrimitive?.contentOrNull ?: "topojson"
        return Result(GeoJson.featureCollection(fcName, feats), feats.size, skipped)
    }

    private data class Quad(val a: Double, val b: Double, val c: Double, val d: Double)

    private fun JsonElement.dbl(default: Double): Double =
        (this as? JsonPrimitive)?.doubleOrNull ?: default

    private fun propsOf(obj: JsonObject): Map<String, Any?> {
        val p = obj["properties"] as? JsonObject ?: return emptyMap()
        return buildMap {
            for ((k, v) in p) {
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
                    else -> {} // 不可达（JsonElement 仅三类）
                }
            }
        }
    }

    /** 弧索引（负数 = 反向）→ 坐标序列，衔接点去重 */
    private fun ring(indices: List<Int>, arcs: List<List<DoubleArray>>): List<DoubleArray> {
        val out = mutableListOf<DoubleArray>()
        for (idx in indices) {
            val base = if (idx >= 0) arcs.getOrNull(idx) else arcs.getOrNull(-idx - 1)?.reversed()
            val pts = base ?: continue
            for (p in pts) {
                if (out.isNotEmpty()) {
                    val last = out.last()
                    if (last[0] == p[0] && last[1] == p[1]) continue
                }
                out.add(p)
            }
        }
        return out
    }

    private fun arcIndices(arr: JsonArray): List<Int> =
        arr.mapNotNull { (it as? JsonPrimitive)?.intOrNull }

    private fun linesOf(arr: JsonArray, arcs: List<List<DoubleArray>>): List<List<DoubleArray>> =
        arr.mapNotNull { seg -> (seg as? JsonArray)?.let { ring(arcIndices(it), arcs) } }

    private fun ptJson(p: DoubleArray): String = "[${J.num(p[0])},${J.num(p[1])}]"
    private fun ptsJson(ps: List<DoubleArray>): String =
        ps.joinToString(",", "[", "]") { ptJson(it) }
    private fun multiJson(type: String, lines: List<List<DoubleArray>>): String =
        """{"type":"$type","coordinates":[${lines.joinToString(",") { ptsJson(it) }}]}"""

    /** 单几何 → GeoJSON Feature 字符串；返回 null 表示不规范（计 skipped） */
    private fun emitGeometry(obj: JsonObject, arcs: List<List<DoubleArray>>): String? {
        val props = propsOf(obj)
        val geo = when (obj["type"]?.jsonPrimitive?.contentOrNull) {
            "Point" -> {
                val c = obj["coordinates"] as? JsonArray ?: return null
                val x = c.getOrNull(0)?.dbl(Double.NaN) ?: return null
                val y = c.getOrNull(1)?.dbl(Double.NaN) ?: return null
                if (!x.isFinite() || !y.isFinite()) return null
                GeoJson.point(x, y)
            }
            "MultiPoint" -> {
                val c = obj["coordinates"] as? JsonArray ?: return null
                val pts = c.mapNotNull { p ->
                    (p as? JsonArray)?.takeIf { it.size >= 2 }?.let {
                        doubleArrayOf(it[0].dbl(0.0), it[1].dbl(0.0))
                    }
                }
                if (pts.isEmpty()) return null
                """{"type":"MultiPoint","coordinates":${ptsJson(pts)}}"""
            }
            "LineString" -> {
                val idx = obj["arcs"] as? JsonArray ?: return null
                val line = ring(arcIndices(idx), arcs)
                if (line.size < 2) return null
                GeoJson.lineString(line)
            }
            "MultiLineString" -> {
                val segs = obj["arcs"] as? JsonArray ?: return null
                val lines = linesOf(segs, arcs).filter { it.size >= 2 }
                if (lines.isEmpty()) return null
                multiJson("MultiLineString", lines)
            }
            "Polygon" -> {
                val segs = obj["arcs"] as? JsonArray ?: return null
                val rings = linesOf(segs, arcs)
                if (rings.isEmpty()) return null
                multiJson("Polygon", rings)
            }
            "MultiPolygon" -> {
                val polys = obj["arcs"] as? JsonArray ?: return null
                val out = polys.mapNotNull { poly ->
                    (poly as? JsonArray)?.let { rings -> linesOf(rings, arcs).takeIf { it.isNotEmpty() } }
                }
                if (out.isEmpty()) return null
                """{"type":"MultiPolygon","coordinates":[${out.joinToString(",") { rings ->
                    rings.joinToString(",", "[", "]") { ptsJson(it) }
                }}]}"""
            }
            else -> return null
        }
        return GeoJson.feature(geo, props)
    }
}
