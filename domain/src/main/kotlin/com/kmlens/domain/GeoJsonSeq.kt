package com.kmlens.domain

/**
 * R9：GeoJSONSeq / NDJSON 行切分（D14-4）。
 *
 * 僅做「切行 + 去空行」，JSON 合法性由內核 JS 的 JSON.parse 判定並計數壞行。
 */
object GeoJsonSeq {

    fun splitLines(text: String): List<String> =
        text.split('\n')
            .map { it.trim().removeSuffix("\r") }
            .filter { it.isNotEmpty() }

    /** 副檔名（不含點，小寫） */
    fun extOf(name: String): String {
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return ""
        return name.substring(dot + 1).lowercase()
    }

    fun isSeqExt(name: String): Boolean = extOf(name) in setOf("geojsonl", "ndjson", "jsonl")
}
