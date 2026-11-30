package com.kmlens.domain

import java.math.BigDecimal
import java.math.MathContext

/**
 * R9：极简 JSON 输出器（domain 禁 Android 依赖，org.json 不可用）。
 * 仅覆盖本项目需要的转义与数值格式化，保证产出可被 JSON.parse 消费。
 */
internal object J {

    /** 字符串值（null → JSON null） */
    fun str(s: String?): String = if (s == null) "null" else "\"" + escape(s) + "\""

    /** 数值：有限值用十进制平铺（避免科学计数法），非有限值 → null */
    fun num(d: Double): String {
        if (!d.isFinite()) return "null"
        return BigDecimal(d).round(MathContext(12)).stripTrailingZeros().toPlainString()
    }

    fun int(i: Int): String = i.toString()

    fun escape(s: String): String {
        val sb = StringBuilder(s.length + 8)
        for (ch in s) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\u2028' -> sb.append("\\u2028")
                '\u2029' -> sb.append("\\u2029")
                else -> if (ch < ' ') {
                    sb.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
                } else {
                    sb.append(ch)
                }
            }
        }
        return sb.toString()
    }
}

/** 已构造好的 JSON 片段（如数组），直接嵌入 */
internal class RawJson(val json: String)

/** R9：GeoJSON 片段构造（FeatureCollection / Feature / 几何 / 属性） */
internal object GeoJson {

    fun featureCollection(name: String, features: List<String>): String =
        """{"type":"FeatureCollection","name":${J.str(name)},"features":[${features.joinToString(",")}]}"""

    fun feature(geometry: String, properties: Map<String, Any?>): String =
        """{"type":"Feature","geometry":$geometry,"properties":${props(properties)}}"""

    fun point(lon: Double, lat: Double): String =
        """{"type":"Point","coordinates":[${J.num(lon)},${J.num(lat)}]}"""

    fun lineString(coords: List<DoubleArray>): String {
        val sb = StringBuilder("""{"type":"LineString","coordinates":[""")
        for (i in coords.indices) {
            if (i > 0) sb.append(',')
            sb.append('[').append(J.num(coords[i][0])).append(',').append(J.num(coords[i][1])).append(']')
        }
        return sb.append("]}").toString()
    }

    /** 属性对象：null 与空串跳过，其余按类型序列化 */
    fun props(map: Map<String, Any?>): String {
        val sb = StringBuilder("{")
        var first = true
        for ((k, v) in map) {
            if (v == null) continue
            if (v is String && v.isEmpty()) continue
            if (!first) sb.append(',')
            first = false
            sb.append(J.str(k)).append(':')
            when (v) {
                is RawJson -> sb.append(v.json)
                is String -> sb.append(J.str(v))
                is Double -> sb.append(J.num(v))
                is Int -> sb.append(v.toString())
                is Long -> sb.append(v.toString())
                is Boolean -> sb.append(v.toString())
                else -> sb.append(J.str(v.toString()))
            }
        }
        return sb.append('}').toString()
    }

    /** 字符串数组（含 null 项）→ JSON 数组字面量 */
    fun stringArray(values: List<String?>): String {
        val sb = StringBuilder("[")
        for (i in values.indices) {
            if (i > 0) sb.append(',')
            sb.append(J.str(values[i]))
        }
        return sb.append(']').toString()
    }
}
