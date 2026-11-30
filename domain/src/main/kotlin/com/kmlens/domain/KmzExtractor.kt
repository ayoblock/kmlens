package com.kmlens.domain

import java.io.ByteArrayOutputStream
import java.util.zip.ZipInputStream

/**
 * KMZ 原生解压（D6）：字节流 → 按 KmzEntrySelector 选中条目 → KML 文本。
 * 纯 JVM 实现（java.util.zip），:app 直接调用；单测在 JVM 覆盖。
 */
object KmzExtractor {
    private const val MAX_ENTRY_BYTES = 32 * 1024 * 1024   // 单条目上限，防 zip 炸弹
    private const val MAX_ENTRIES = 512                     // 条目数上限

    data class Result(val entryName: String, val text: String)

    fun extract(bytes: ByteArray): Result {
        ZipInputStream(bytes.inputStream()).use { zip ->
            var guard = 0
            val collected = mutableListOf<KmzEntry>()
            val buffers = linkedMapOf<String, ByteArray>()
            while (true) {
                val entry = zip.nextEntry ?: break
                if (++guard > MAX_ENTRIES) throw IllegalArgumentException("KMZ 条目数超过 $MAX_ENTRIES")
                val name = entry.name
                if (!entry.isDirectory) {
                    val buf = ByteArrayOutputStream()
                    val chunk = ByteArray(8192)
                    var n: Int
                    var total = 0
                    while (zip.read(chunk).also { n = it } > 0) {
                        total += n
                        if (total > MAX_ENTRY_BYTES) {
                            throw IllegalArgumentException("KMZ 条目过大：$name")
                        }
                        buf.write(chunk, 0, n)
                    }
                    collected.add(KmzEntry(name, total.toLong()))
                    buffers[name] = buf.toByteArray()
                }
                zip.closeEntry()
            }
            val selected = KmzEntrySelector.select(collected)
                ?: throw IllegalArgumentException("KMZ 内没有可用的 .kml 条目")
            val data = buffers[selected.name]
                ?: throw IllegalArgumentException("内部错误：选中条目缺失 ${selected.name}")
            return Result(selected.name, String(data, Charsets.UTF_8))
        }
    }
}
