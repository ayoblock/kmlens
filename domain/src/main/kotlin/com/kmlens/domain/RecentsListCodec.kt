package com.kmlens.domain

/** 一条最近文件记录。 */
data class RecentEntry(val uri: String, val displayName: String, val timestamp: Long)

/**
 * 最近文件列表编解码：手动 JSON，零依赖（:domain 禁 Android/第三方）。
 * 反序列化按时间戳降序取前 MAX_ENTRIES 条；损坏条目跳过。
 */
object RecentsListCodec {
    const val MAX_ENTRIES = 10

    fun encode(entries: List<RecentEntry>): String {
        val items = entries.sortedByDescending { it.timestamp }.take(MAX_ENTRIES).joinToString(",") { e ->
            buildString {
                append("{\"uri\":").append(jsonString(e.uri))
                append(",\"displayName\":").append(jsonString(e.displayName))
                append(",\"timestamp\":").append(e.timestamp).append("}")
            }
        }
        return "[$items]"
    }

    fun decode(json: String?): List<RecentEntry> {
        if (json.isNullOrBlank()) return emptyList()
        val s = json.trim()
        if (!s.startsWith("[") || !s.endsWith("]")) return emptyList()
        val body = s.substring(1, s.length - 1).trim()
        if (body.isEmpty()) return emptyList()

        val out = mutableListOf<RecentEntry>()
        var i = 0
        while (i < body.length) {
            if (body[i] != '{') { i++; continue }
            // 找到配对的 '}'（本格式无嵌套对象，可直接取第一个）
            val end = body.indexOf('}', i)
            if (end < 0) break
            val obj = body.substring(i + 1, end)
            val entry = parseObject(obj)
            if (entry != null) out.add(entry)
            i = end + 1
        }
        return out.sortedByDescending { it.timestamp }.take(MAX_ENTRIES)
    }

    private fun parseObject(obj: String): RecentEntry? {
        var uri: String? = null
        var displayName: String? = null
        var timestamp = -1L
        var j = 0
        while (j < obj.length) {
            val keyStart = obj.indexOf('"', j)
            if (keyStart < 0) break
            val keyEnd = obj.indexOf('"', keyStart + 1)
            if (keyEnd < 0) break
            val key = obj.substring(keyStart + 1, keyEnd)
            val colon = obj.indexOf(':', keyEnd)
            if (colon < 0) break
            if (obj.getOrNull(colon + 1) == '"') {
                val r = readString(obj, colon + 1) ?: break
                when (key) {
                    "uri" -> uri = r.first
                    "displayName" -> displayName = r.first
                }
                j = r.second + 1
            } else {
                val comma = obj.indexOf(',', colon)
                val numEnd = if (comma < 0) obj.length else comma
                val num = obj.substring(colon + 1, numEnd).trim().toLongOrNull()
                if (key == "timestamp" && num != null) timestamp = num
                j = numEnd
            }
        }
        if (uri == null || displayName == null || timestamp < 0) return null
        return RecentEntry(uri, displayName, timestamp)
    }

    /** 读取从 start 处的引号开始的字符串，返回 (内容, 结束引号下标)。 */
    private fun readString(s: String, start: Int): Pair<String, Int>? {
        val sb = StringBuilder()
        var i = start + 1
        while (i < s.length) {
            val c = s[i]
            when {
                c == '\\' && i + 1 < s.length -> {
                    when (val n = s[i + 1]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'n' -> sb.append('\n')
                        't' -> sb.append('\t')
                        'r' -> sb.append('\r')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'u' -> {
                            if (i + 5 >= s.length) return null
                            sb.append(s.substring(i + 2, i + 6).toInt(16).toChar())
                            i += 4
                        }
                        else -> return null
                    }
                    i++
                }
                c == '"' -> return Pair(sb.toString(), i)
                else -> sb.append(c)
            }
            i++
        }
        return null
    }

    private fun jsonString(v: String): String {
        val sb = StringBuilder("\"")
        for (c in v) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else -> if (c < ' ') sb.append("\\u%04x".format(c.code)) else sb.append(c)
            }
        }
        sb.append("\"")
        return sb.toString()
    }
}
