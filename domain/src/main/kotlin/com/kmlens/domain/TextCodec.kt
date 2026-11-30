package com.kmlens.domain

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction

/**
 * R9：文本編碼探測與解碼（D14-3）。
 *
 * 策略：UTF-8（嚴格模式，畸形即報錯）優先；失敗回退 GBK；再失敗退回 ISO-8859-1（不丟數據）。
 * GBK 在 Android 與 JVM 均可用（Charset.forName("GBK")）。
 */
object TextCodec {

    data class Decoded(val text: String, val charset: String)

    private val UTF8: Charset = Charsets.UTF_8
    private val GBK: Charset = runCatching { Charset.forName("GBK") }.getOrElse { Charset.forName("GB18030") }

    fun decode(bytes: ByteArray): Decoded {
        val utf8 = decodeStrict(bytes, UTF8)
        if (utf8 != null) return Decoded(stripBom(utf8), "UTF-8")
        val gbk = decodeStrict(bytes, GBK)
        if (gbk != null) return Decoded(stripBom(gbk), "GBK")
        return Decoded(stripBom(String(bytes, Charsets.ISO_8859_1)), "ISO-8859-1")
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

    fun stripBom(s: String): String = if (s.isNotEmpty() && s[0] == '\uFEFF') s.substring(1) else s
}
