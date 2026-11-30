package com.kmlens.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DisplayNameWhitelistTest {
    @Test fun `放行白名单扩展名`() {
        for (n in listOf("a.kml", "b.KMZ", "c.xml", "d.TXT", "多字节文件名.kml",
                "e.geojson", "f.JSON", "g.gpkg", "h.ZIP",
                "i.gpx", "j.CSV", "k.geojsonl", "l.ndjson", "m.jsonl", "n.SHP"))
            assertTrue(n, DisplayNameWhitelist.allow(n))
    }

    @Test fun `拒绝非白名单扩展名`() {
        for (n in listOf("a.exe", "c.tif", "d.kml.txt.bak", "x.html"))
            assertFalse(n, DisplayNameWhitelist.allow(n))
    }

    @Test fun `无扩展名与畸形名拒绝`() {
        for (n in listOf(null, "", "  ", "noext", ".hidden", "ends.", "点.名称"))
            assertFalse("${n ?: "null"}", DisplayNameWhitelist.allow(n))
    }
}

class KmzEntrySelectorTest {
    private val doc = KmzEntry("doc.kml", 100)
    private val nestedDoc = KmzEntry("files/doc.kml", 100)

    @Test fun `优先 doc_kml`() {
        val entries = listOf(KmzEntry("images/a.png", 9000), KmzEntry("other/big.kml", 5000), doc)
        assertEquals(doc, KmzEntrySelector.select(entries))
    }

    @Test fun `doc_kml 不区分大小写与目录前缀`() {
        val upper = KmzEntry("DOC.KML", 1)
        assertEquals(upper, KmzEntrySelector.select(listOf(upper, nestedDoc)))
        assertEquals(nestedDoc, KmzEntrySelector.select(listOf(nestedDoc, upper)))
    }

    @Test fun `无 doc_kml 时取最大 kml`() {
        val big = KmzEntry("big.kml", 9999)
        assertEquals(big, KmzEntrySelector.select(listOf(KmzEntry("s.kml", 1), big, KmzEntry("z.jpg", 8888))))
    }

    @Test fun `无 kml 或空列表返回 null`() {
        assertNull(KmzEntrySelector.select(emptyList()))
        assertNull(KmzEntrySelector.select(listOf(KmzEntry("a.png", 1), KmzEntry("b.txt", 2))))
    }
}

class RecentsListCodecTest {
    @Test fun `编解码往返`() {
        val list = listOf(
            RecentEntry("content://a", "甲.kml", 1000L),
            RecentEntry("content://b", "乙.kmz", 2000L)
        )
        val back = RecentsListCodec.decode(RecentsListCodec.encode(list))
        assertEquals(list.sortedByDescending { it.timestamp }, back)
    }

    @Test fun `上限 10 条`() {
        val list = (1..15L).map { RecentEntry("content://$it", "f$it.kml", it) }
        assertEquals(10, RecentsListCodec.encode(list).let(RecentsListCodec::decode).size)
        assertEquals(15, RecentsListCodec.decode(RecentsListCodec.encode(list)).first().timestamp)
    }

    @Test fun `反序列化按时间降序去重截断`() {
        val json = """[{"uri":"u1","displayName":"a.kml","timestamp":5},
            {"uri":"u2","displayName":"b.kmz","timestamp":9}]"""
        val back = RecentsListCodec.decode(json)
        assertEquals(listOf(RecentEntry("u2", "b.kmz", 9), RecentEntry("u1", "a.kml", 5)), back)
    }

    @Test fun `损坏输入安全返回`() {
        for (bad in listOf(null, "", "[]", "[broken", """[{"uri":"u"}]""", "not json"))
            assertTrue(RecentsListCodec.decode(bad).isEmpty())
    }

    @Test fun `特殊字符转义往返`() {
        val e = RecentEntry("content://x?\"q=1\\2", "名字\"引号\".kml", 42)
        assertEquals(e, RecentsListCodec.decode(RecentsListCodec.encode(listOf(e))).single())
    }
}

class IntentMimeMatcherTest {
    @Test fun `标准 MIME 放行`() {
        for (m in IntentMimeMatcher.MIME_WHITELIST) assertTrue(m, IntentMimeMatcher.canHandle(m, null))
    }

    @Test fun `扩展名兜底`() {
        assertTrue(IntentMimeMatcher.canHandle("*/*", "route.kml"))
        assertTrue(IntentMimeMatcher.canHandle("application/octet-stream", "route.kmz"))
        assertTrue(IntentMimeMatcher.canHandle(null, "route.KML"))
        assertTrue(IntentMimeMatcher.canHandle("application/geo+json", "pts.geojson"))
        assertTrue(IntentMimeMatcher.canHandle("*/*", "pts.GeoJSON"))
        assertTrue(IntentMimeMatcher.canHandle(null, "layers.gpkg"))
        assertFalse(IntentMimeMatcher.canHandle("*/*", "photo.jpg"))
    }

    @Test fun `冲突与畸形拒绝`() {
        assertFalse(IntentMimeMatcher.canHandle("image/jpeg", "route.kml"))
        assertFalse(IntentMimeMatcher.canHandle("*/*", null))
        assertFalse(IntentMimeMatcher.canHandle("*/*", ""))
        assertFalse(IntentMimeMatcher.canHandle("*/*", "noext"))
        assertFalse(IntentMimeMatcher.canHandle("*/*", "file.txt.xml.exe"))
    }
}

class AssetFileMapTest {
    @Test fun `必需清单完整则无缺失`() {
        assertTrue(AssetFileMap.findMissing(AssetFileMap.REQUIRED_ASSETS.keys.toList()).isEmpty())
    }

    @Test fun `漏打包可检出`() {
        val missing = AssetFileMap.findMissing(AssetFileMap.REQUIRED_ASSETS.keys.toList() - "kmlens/leaflet/leaflet.js")
        assertEquals(listOf("kmlens/leaflet/leaflet.js"), missing)
    }

    @Test fun `空打包全部缺失`() {
        assertEquals(AssetFileMap.REQUIRED_ASSETS.size, AssetFileMap.findMissing(emptyList()).size)
    }
}
