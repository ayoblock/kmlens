package com.kmlens.domain

import java.io.ByteArrayOutputStream
import java.util.zip.ZipInputStream

/**
 * R9：zip 形態 shapefile 的原生解壓與 sidecar 配對（D14-5 補充）。
 *
 * 為何必須原生解壓？
 * shpjs 6.1.0 的 zip 分支依賴瀏覽器的 `DecompressionStream('deflate-raw')`，
 * 該 API 在 Chrome/WebView **103+** 才可用（Android 系統 WebView 停在 97 時會讓
 * shpjs 內部解壓函式為 undefined，拋 `s is not a function`）。
 * Android 端本就有成熟的 `java.util.zip`，故 zip 形態一律由原生解壓，
 * 再把 {shp, dbf, cpg, prj} 以物件入參餵給 shpjs（不經過它的 zip 分支）。
 *
 * 配對規則：忽略目錄前綴，按**檔名基底**（basename，不含副檔名）分組，
 * 與 [ShpSidecar.groupByPrefix] 語義一致（zip 內常帶目錄前綴，
 * 例如 Ming_Stations_2016/Ming_Stations_2016.shp）。
 */
object ShpZipExtractor {

    private const val MAX_ENTRY_BYTES = 64 * 1024 * 1024   // 單條目上限，防 zip 炸彈
    private const val MAX_ENTRIES = 512                     // 條目數上限

    /** 一組已解壓的 shapefile 資料 */
    data class Payload(
        val name: String,
        val shpBytes: ByteArray,
        val dbfBytes: ByteArray?,
        val prjText: String?,
        val cpgText: String?
    )

    /**
     * 從 zip 位元組流中找出 shapefile 資料集。
     *
     * @return 若 zip 內含 .shp 則回傳該資料集；否則回傳 null（交由調用端決定報錯文案）
     */
    fun extract(bytes: ByteArray): Payload? {
        // key = "基底#副檔名" → 位元組
        val buffers = LinkedHashMap<String, ByteArray>()
        var guard = 0
        ZipInputStream(bytes.inputStream()).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                if (++guard > MAX_ENTRIES) throw IllegalArgumentException("壓縮包條目數超過 $MAX_ENTRIES")
                if (!entry.isDirectory) {
                    val fileName = lastSegment(entry.name)
                    val ext = ShpSidecar.ext(fileName)
                    if (ext in ShpSidecar.PARTS) {
                        val base = ShpSidecar.baseName(fileName)
                        val buf = ByteArrayOutputStream()
                        val chunk = ByteArray(8192)
                        var n: Int
                        var total = 0
                        while (zip.read(chunk).also { n = it } > 0) {
                            total += n
                            if (total > MAX_ENTRY_BYTES) {
                                throw IllegalArgumentException("壓縮包條目過大：${entry.name}")
                            }
                            buf.write(chunk, 0, n)
                        }
                        buffers["$base#$ext"] = buf.toByteArray()
                    }
                }
                zip.closeEntry()
            }
        }

        val bases = buffers.keys.map { it.substringBefore('#') }.distinct()
        for (base in bases) {
            val shp = buffers["$base#shp"] ?: continue
            val dbf = buffers["$base#dbf"]
            // .prj 優先於 .qpj（與散檔案 sidecar 語義一致）
            val prjBytes = buffers["$base#prj"] ?: buffers["$base#qpj"]
            val cpgBytes = buffers["$base#cpg"]
            return Payload(
                name = base,
                shpBytes = shp,
                dbfBytes = dbf,
                prjText = prjBytes?.let { TextCodec.decode(it).text },
                cpgText = cpgBytes?.let { TextCodec.decode(it).text }?.trim()
            )
        }
        return null
    }

    /** 取路徑最後一段（去掉目錄前綴） */
    private fun lastSegment(path: String): String {
        val slash = path.lastIndexOf('/')
        return if (slash >= 0) path.substring(slash + 1) else path
    }
}
