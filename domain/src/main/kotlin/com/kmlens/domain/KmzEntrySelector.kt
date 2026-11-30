package com.kmlens.domain

/** KMZ 内一个条目：zip 条目名 + 未压缩大小（字节）。 */
data class KmzEntry(val name: String, val size: Long)

/**
 * KMZ 解压条目选择（D6）：
 * 1. 优先条目名（忽略目录前缀，忽略大小写）恰为 doc.kml 者，多个时取第一个；
 * 2. 否则在 .kml 条目中取体积最大者；
 * 3. 忽略一切非 .kml 条目；无候选返回 null。
 */
object KmzEntrySelector {
    fun select(entries: List<KmzEntry>): KmzEntry? {
        if (entries.isEmpty()) return null
        val kmlEntries = entries.filter { it.name.substringAfterLast('/', it.name).lowercase().endsWith(".kml") }
        if (kmlEntries.isEmpty()) return null
        kmlEntries.firstOrNull {
            it.name.substringAfterLast('/', it.name).lowercase() == "doc.kml"
        }?.let { return it }
        return kmlEntries.maxByOrNull { it.size }
    }
}
