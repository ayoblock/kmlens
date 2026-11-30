package com.kmlens.domain

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction

/**
 * R9：DBF（dBASE）屬性表的編碼探測與字串標籤正規化（D14-5）。
 *
 * 為何不能直接用 [TextCodec.decodeStrict] 對整個 DBF 做嚴格校驗？
 * DBF 檔頭（header）本就是二進位結構：版本號、日期（3 bytes）、記錄數（uint32 LE）、
 * 記錄長度等，其中記錄數 1000 會寫成 `E8 03 00 00`，其中 0xE8 對 UTF-8 非法。
 * 因此**整檔嚴格 UTF-8 校驗必然失敗**，會把 UTF-8 的屬性表誤判成 GBK 而產生亂碼。
 *
 * 正確做法：先解析檔頭取得 header 長度（offset 8，uint16 LE）與記錄長度，
 * 只對**記錄資料區**（header 之後）做嚴格編碼校驗。
 *
 * 輸出標籤一律為 WebView `TextDecoder` 可接受的形式（WHATWG 別名）：
 *  - UTF-8 → "UTF-8"
 *  - GBK   → "gbk"（不可用 "936"：shpjs 會轉成 "windows-936"，非 WHATWG 別名，失敗時會靜默退回 UTF-8）
 */
object DbfCodec {

    private val UTF8: Charset = Charsets.UTF_8
    private val GBK: Charset = runCatching { Charset.forName("GBK") }.getOrElse { Charset.forName("GB18030") }

    /** 探測結果 */
    data class Detected(val charset: String, val cpgTag: String, val recordOffset: Int)

    /**
     * 探測 DBF 屬性表編碼。
     *
     * @param bytes 完整 DBF 檔案內容
     * @return charset 名（"UTF-8" / "GBK" / "ISO-8859-1"）與可供 shpjs 使用的 cpg 標籤
     */
    fun detect(bytes: ByteArray): Detected {
        val off = recordOffset(bytes)
        val body = if (off in 0 until bytes.size) bytes.copyOfRange(off, bytes.size) else bytes
        if (body.isEmpty()) return Detected("UTF-8", "UTF-8", off)
        if (decodeStrict(body, UTF8) != null) return Detected("UTF-8", "UTF-8", off)
        if (decodeStrict(body, GBK) != null) return Detected("GBK", "gbk", off)
        return Detected("ISO-8859-1", "windows-1252", off)
    }

    /**
     * DBF 記錄資料區起始 offset（= 檔頭長度）。
     *
     * 檔頭長度位於 offset 8（uint16 LE），是「欄位描述區」的結束位置，
     * 也就是第一筆記錄的起點。取值不合法時回退 32（最小檔頭長度）。
     */
    fun recordOffset(bytes: ByteArray): Int {
        if (bytes.size < 10) return 0
        val len = (bytes[8].toInt() and 0xFF) or ((bytes[9].toInt() and 0xFF) shl 8)
        return if (len in 32..bytes.size) len else 0
    }

    /**
     * 把 .cpg 檔內容或探測結果正規化為 `TextDecoder` 可接受的標籤。
     *
     * 對應關係（依 GB/T 2260 與 WHATWG 編碼別名）：
     *  - "UTF-8" / "UTF8" → "UTF-8"
     *  - "GBK" / "CP936" / "936" / "ANSI 936" / "Windows-936" → "gbk"
     *  - "BIG5" / "950" → "big5"
     *  - "LATIN1" / "ISO-8859-1" → "windows-1252"
     *
     * @param text 原始標籤（.cpg 內容或探測出的 charset 名）
     * @return 正規化標籤；無法辨識時回傳 null（交由呼叫端決定預設）
     */
    fun normalizeCpg(text: String?): String? {
        val t = (text ?: "").trim().trim('\uFEFF').uppercase()
        if (t.isEmpty()) return null
        return when {
            t == "UTF-8" || t == "UTF8" -> "UTF-8"
            t == "GBK" || t == "CP936" || t == "936" || t == "ANSI 936" ||
                t == "WINDOWS-936" || t == "MS936" || t == "X-GBK" -> "gbk"
            t == "GB2312" || t == "GB-2312" || t == "EUC-CN" || t == "EUCCN" -> "gbk"
            t == "GB18030" -> "gb18030"
            t == "BIG5" || t == "CP950" || t == "950" || t == "BIG-5" -> "big5"
            t == "LATIN1" || t == "LATIN-1" || t == "ISO-8859-1" || t == "ISO8859-1" -> "windows-1252"
            t == "UTF-16LE" || t == "UTF16LE" -> "utf-16le"
            t == "UTF-16BE" || t == "UTF16BE" -> "utf-16be"
            else -> null
        }
    }

    /** 嚴格解碼：畸形位元組序列報錯（不用替換字元掩蓋資料損壞） */
    fun decodeStrict(bytes: ByteArray, charset: Charset): String? = try {
        charset.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()
    } catch (e: CharacterCodingException) {
        null
    }
}
