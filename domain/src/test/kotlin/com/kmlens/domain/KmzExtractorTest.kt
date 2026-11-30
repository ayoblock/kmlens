package com.kmlens.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class KmzExtractorTest {

    private fun kmz(vararg entries: Pair<String, String>): ByteArray {
        val bos = ByteArrayOutputStream()
        ZipOutputStream(bos).use { zos ->
            entries.forEach { (name, text) ->
                zos.putNextEntry(ZipEntry(name))
                zos.write(text.toByteArray(Charsets.UTF_8))
                zos.closeEntry()
            }
        }
        return bos.toByteArray()
    }

    @Test fun `提取 doc_kml`() {
        val bytes = kmz(
            "images/a.png" to "PNGDATA",
            "doc.kml" to "<kml><Document><name>doc</name></Document></kml>"
        )
        val r = KmzExtractor.extract(bytes)
        assertEquals("doc.kml", r.entryName)
        assertTrue(r.text.contains("<name>doc</name>"))
    }

    @Test fun `无 doc_kml 时取最大 kml`() {
        val big = "<kml>" + "x".repeat(5000) + "</kml>"
        val r = KmzExtractor.extract(kmz("small.kml" to "<kml/>", "big.kml" to big, "b.jpg" to "JPG"))
        assertEquals("big.kml", r.entryName)
    }

    @Test fun `无 kml 条目抛异常`() {
        val e = runCatching { KmzExtractor.extract(kmz("a.png" to "P", "b.txt" to "T")) }
            .exceptionOrNull()
        assertTrue(e is IllegalArgumentException)
    }

    @Test fun `目录条目被忽略`() {
        val bos = ByteArrayOutputStream()
        ZipOutputStream(bos).use { zos ->
            zos.putNextEntry(ZipEntry("nested/"))
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("nested/doc.kml"))
            zos.write("<kml/>".toByteArray())
            zos.closeEntry()
        }
        val r = KmzExtractor.extract(bos.toByteArray())
        assertEquals("nested/doc.kml", r.entryName)
    }
}
