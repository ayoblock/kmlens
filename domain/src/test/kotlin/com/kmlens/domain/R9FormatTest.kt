package com.kmlens.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.Charset

/** R9：坐标系统一（D14-2） */
class GeoSrsTest {
    @Test fun `4326 原样`() {
        val r = GeoSrs.toWgs84(114.05, 22.54, 4326)!!
        assertEquals(114.05, r[0], 1e-9)
        assertEquals(22.54, r[1], 1e-9)
    }

    @Test fun `3857 逆变换回经纬度`() {
        // x=12699547, y=2556000（Web Mercator）→ 114.081972E, 22.369946N
        val r = GeoSrs.toWgs84(12699547.0, 2556000.0, 3857)!!
        assertEquals(114.081972, r[0], 0.001)
        assertEquals(22.369946, r[1], 0.001)
    }

    @Test fun `4490 按恒等（米级近似）`() {
        val r = GeoSrs.toWgs84(114.05, 22.54, 4490)!!
        assertEquals(114.05, r[0], 1e-9)
        assertEquals(22.54, r[1], 1e-9)
    }

    @Test fun `不支持的 srs 返回 null`() {
        assertNull(GeoSrs.toWgs84(1.0, 1.0, 27700))
        assertNull(GeoSrs.toWgs84(1.0, 1.0, 0))
        assertTrue(!GeoSrs.isSupported(27700))
        assertTrue(GeoSrs.isSupported(4326) && GeoSrs.isSupported(3857) && GeoSrs.isSupported(4490))
    }

    @Test fun `3857 纬度越界返回 null（不静默夹取）`() {
        assertNull(GeoSrs.toWgs84(0.0, 1.0E8, 3857))
    }

    @Test fun `坐标系描述可读`() {
        assertEquals("WGS84", GeoSrs.describe(4326))
        assertTrue(GeoSrs.describe(4490).contains("近似"))
        assertEquals("EPSG:27700", GeoSrs.describe(27700))
    }
}

/** R9：极简 XML 解析 */
class MiniXmlTest {
    @Test fun `解析嵌套与属性`() {
        val root = MiniXml.parse("""<a x="1"><b y='2'>文字</b><c/></a>""")
        assertEquals("a", root.name)
        assertEquals("1", root.attr("x"))
        assertEquals("b", root.child("b")!!.name)
        assertEquals("文字", root.child("b")!!.text.toString().trim())
        assertEquals(1, root.childrenNamed("c").size)
    }

    @Test fun `实体解码`() {
        val root = MiniXml.parse("<a>&lt;x&gt; &amp; &quot;q&quot; &#65;</a>")
        assertEquals("<x> & \"q\" A", root.text.toString().trim())
    }

    @Test fun `CDATA 与注释被忽略`() {
        val root = MiniXml.parse("<a><!-- 注释 --><![CDATA[<raw>]]></a>")
        assertEquals("<raw>", root.text.toString().trim())
    }

    @Test fun `畸形 XML 抛错`() {
        for (bad in listOf("<a><b></a>", "<a", "not xml", "")) {
            try {
                MiniXml.parse(bad)
                throw AssertionError("应当抛错: $bad")
            } catch (e: IllegalArgumentException) {
                assertNotNull(e.message)
            }
        }
    }
}

/** R9：GPX → GeoJSON（D14-1） */
class GpxConverterTest {
    private val gpx = """<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="t" xmlns="http://www.topografix.com/GPX/1/1">
  <metadata><name>測試軌跡</name></metadata>
  <wpt lat="22.5431" lon="114.0579"><name>起點</name><ele>12.5</ele><time>2024-05-01T08:00:00Z</time></wpt>
  <trk><name>主線</name><trkseg>
    <trkpt lat="22.5431" lon="114.0579"><time>2024-05-01T08:00:00Z</time></trkpt>
    <trkpt lat="22.5441" lon="114.0589"><time>2024-05-01T08:00:30Z</time></trkpt>
    <trkpt lat="22.5451" lon="114.0599"><time>2024-05-01T08:01:00Z</time></trkpt>
  </trkseg></trk>
</gpx>"""

    @Test fun `航點與航跡皆轉出`() {
        val r = GpxConverter.convert(gpx)
        assertEquals(1, r.points)
        assertEquals(1, r.lines)
        assertTrue(r.geoJson.contains("\"FeatureCollection\""))
        assertTrue(r.geoJson.contains("\"測試軌跡\""))
        assertTrue(r.geoJson.contains("\"LineString\""))
        assertTrue(r.geoJson.contains("\"Point\""))
        assertTrue(r.geoJson.contains("114.0579"))
    }

    @Test fun `時間進十進制年區間`() {
        val r = GpxConverter.convert(gpx)
        assertTrue(r.geoJson.contains("timespan_begin"))
        val y = Regex("\"timespan_begin\":([0-9.]+)").find(r.geoJson)!!.groupValues[1].toDouble()
        assertEquals(2024.33, y, 0.02)
    }

    @Test fun `每個 trkseg 一條線`() {
        val two = gpx.replace(
            "</trkseg>",
            "</trkseg><trkseg><trkpt lat=\"22.55\" lon=\"114.06\"/><trkpt lat=\"22.56\" lon=\"114.07\"/></trkseg>"
        )
        val r = GpxConverter.convert(two)
        assertEquals(2, r.lines)
    }

    @Test fun `單點航跡不產出線要素`() {
        val one = """<gpx version="1.1"><trk><trkseg><trkpt lat="1" lon="2"/></trkseg></trk></gpx>"""
        try {
            GpxConverter.convert(one)
            throw AssertionError("应当抛错")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("無可解析要素"))
        }
    }

    @Test fun `非 gpx 根元素拒絕`() {
        try {
            GpxConverter.convert("<kml><Placemark/></kml>")
            throw AssertionError("应当抛错")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("根元素"))
        }
    }
}

/** R9：CSV 坐标表（D14-3） */
class CsvConverterTest {
    @Test fun `嗅探表头並解析點`() {
        val r = CsvConverter.convert("name,lat,lon,desc,time\n深圳展覽館,22.5431,114.0579,展覽館,2024-05-01\n")
        assertEquals(1, r.loaded)
        assertEquals(0, r.skipped)
        assertTrue(r.geoJson.contains("深圳展覽館"))
        assertTrue(r.geoJson.contains("\"timespan_begin\""))
    }

    @Test fun `壞行跳過並計數`() {
        val r = CsvConverter.convert("name,lat,lon\n甲,22.5,114.0\n乙,abc,def\n丙,22.6,114.1\n")
        assertEquals(2, r.loaded)
        assertEquals(1, r.skipped)
    }

    @Test fun `中文表頭與單列經緯度（值需加引號）`() {
        val r = CsvConverter.convert("名稱,經緯度\n深圳,\"114.0579,22.5431\"\n")
        assertEquals(1, r.loaded)
        assertTrue(r.geoJson.contains("114.0579"))
        assertTrue(r.geoJson.contains("22.5431"))
    }

    @Test fun `引號內含逗號仍能解析`() {
        val r = CsvConverter.convert("name,lat,lon\n\"深圳,南\",22.5,114.0\n")
        assertEquals(1, r.loaded)
        assertTrue(r.geoJson.contains("深圳,南"))
    }

    @Test fun `無經緯度列明確報錯`() {
        try {
            CsvConverter.convert("a,b,c\n1,2,3\n")
            throw AssertionError("应当抛错")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("經緯度"))
        }
    }

    @Test fun `表頭可出現在前數行`() {
        val r = CsvConverter.convert("# 匯出說明\n# 單位：度\nlat,lon\n22.5,114.0\n")
        assertEquals(1, r.loaded)
    }

    @Test fun `經緯度越界整行跳過`() {
        val r = CsvConverter.convert("lat,lon\n999,114\n22.5,114\n")
        assertEquals(1, r.loaded)
        assertEquals(1, r.skipped)
    }

    // ===== R13：WKT 几何列（QGIS 导出形态）=====

    @Test fun `WKT 几何列嗅探并解析点`() {
        val r = CsvConverter.convert("name,geom,BEG_YR,END_YR\nA城,POINT (114.05 22.55),-221,1911\n")
        assertEquals(1, r.loaded)
        assertTrue(r.geoJson.contains("\"type\":\"Point\""))
        assertTrue(r.geoJson.contains("[114.05,22.55]"))
        assertTrue(r.geoJson.contains("A城"))
        // 几何列本身不入属性
        assertFalse(r.geoJson.contains("POINT (114.05"))
    }

    @Test fun `WKT 多边形列与坏行计数`() {
        // 含逗号的 WKT 必须带引号（RFC4180 / QGIS 导出形态）；未引号的逗号会破坏行结构按坏行跳过
        val r = CsvConverter.convert(
            "name,geom\n甲,\"POLYGON ((114 22, 115 22, 115 23, 114 22))\"\n乙,NOT WKT\n丙,\"LINESTRING (114 22, 115 23)\"\n"
        )
        assertEquals(2, r.loaded)
        assertEquals(1, r.skipped)
        assertTrue(r.geoJson.contains("\"type\":\"Polygon\""))
        assertTrue(r.geoJson.contains("\"type\":\"LineString\""))
    }

    @Test fun `WKT 列与 BEG_YR 属性共存`() {
        val r = CsvConverter.convert(
            "name,the_geom,END_YR\n甲,POINT (114 22),1911\n"
        )
        assertEquals(1, r.loaded)
        assertTrue(r.geoJson.contains("1911"))
        assertFalse(r.geoJson.contains("the_geom\":"))
    }

    @Test fun `经纬列优先于 WKT 列（并存时不走 WKT）`() {
        val r = CsvConverter.convert("name,lat,lon,geom\n甲,22.5,114.0,POINT (999 999)\n")
        assertEquals(1, r.loaded)
        assertTrue(r.geoJson.contains("[114,22.5]"))
        assertFalse(r.geoJson.contains("[999,999]"))
    }
}

/** R9：編碼探測（D14-3） */
class TextCodecTest {
    @Test fun `UTF-8 直通`() {
        val d = TextCodec.decode("深圳".toByteArray(Charsets.UTF_8))
        assertEquals("UTF-8", d.charset)
        assertEquals("深圳", d.text)
    }

    @Test fun `GBK 位元組回退`() {
        val gbk = Charset.forName("GBK")
        val d = TextCodec.decode("云南府".toByteArray(gbk))
        assertEquals("GBK", d.charset)
        assertEquals("云南府", d.text)
    }

    @Test fun `BOM 去除`() {
        val bytes = ("﻿" + "a").toByteArray(Charsets.UTF_8)
        assertEquals("a", TextCodec.decode(bytes).text)
    }
}

/** R9：ISO 時間 → 十進制年 */
class IsoTimeTest {
    @Test fun `年份與日期`() {
        assertEquals(2024.0, IsoTime.decimalYear("2024")!!, 1e-9)
        val d = IsoTime.decimalYear("2024-05-01")!!
        assertEquals(2024.0 + 121.0 / 366.0, d, 1e-9)
    }

    @Test fun `時間戳與時區`() {
        val z = IsoTime.decimalYear("2024-05-01T08:00:00Z")!!
        val offset = IsoTime.decimalYear("2024-05-01T08:00:00+08:00")!!
        // +08:00 表示本地時 = UTC+8，故 UTC 早 8 小時；折算十進制年需除以年天數
        assertEquals(8.0 / 24.0 / 366.0, z - offset, 1e-12)
    }

    @Test fun `非法值返回 null`() {
        for (bad in listOf(null, "", "abc", "2024-13-01", "2024-02-30", "2024-05-01T25:00:00Z"))
            assertNull(bad, IsoTime.decimalYear(bad))
    }

    @Test fun `閏年判定`() {
        assertTrue(IsoTime.isLeap(2024))
        assertTrue(!IsoTime.isLeap(2023))
        assertEquals(29, IsoTime.daysInMonth(2024, 2))
        assertEquals(28, IsoTime.daysInMonth(2023, 2))
    }
}

/** R9：GeoJSONSeq 行切分（D14-4） */
class GeoJsonSeqTest {
    @Test fun `切行去空`() {
        val lines = GeoJsonSeq.splitLines("{\"a\":1}\n\n{\"b\":2}\r\n")
        assertEquals(2, lines.size)
        assertEquals("{\"b\":2}", lines[1])
    }

    @Test fun `副檔名判定`() {
        assertTrue(GeoJsonSeq.isSeqExt("a.GeoJSONL"))
        assertTrue(GeoJsonSeq.isSeqExt("b.ndjson"))
        assertTrue(GeoJsonSeq.isSeqExt("c.jsonl"))
        assertTrue(!GeoJsonSeq.isSeqExt("d.json"))
        assertTrue(!GeoJsonSeq.isSeqExt("e.geojson"))
    }
}

/** R9：shapefile sidecar 配對（D14-5） */
class ShpSidecarTest {
    private val names = listOf(
        "Ming_Stations_2016.shp", "Ming_Stations_2016.shx", "Ming_Stations_2016.dbf",
        "Ming_Stations_2016.prj", "Ming_Stations_2016.qpj", "other.shp"
    )

    @Test fun `依前綴分組`() {
        val g = ShpSidecar.groupByPrefix(names)
        assertEquals(2, g.size)
        assertEquals(5, g["Ming_Stations_2016"]!!.size)
        assertEquals(listOf("other.shp"), g["other"])
    }

    @Test fun `主幾何與座標系選取`() {
        val group = ShpSidecar.groupByPrefix(names)["Ming_Stations_2016"]!!
        assertEquals("Ming_Stations_2016.shp", ShpSidecar.pickShp(group))
        assertEquals("Ming_Stations_2016.prj", ShpSidecar.pickCrs(group))
    }

    @Test fun `缺 prj 時退回 qpj`() {
        val group = listOf("a.shp", "a.qpj")
        assertEquals("a.qpj", ShpSidecar.pickCrs(group))
    }

    @Test fun `非 sidecar 副檔名被忽略`() {
        assertTrue(!ShpSidecar.isPart("a.txt"))
        assertTrue(!ShpSidecar.isPart("readme"))
        assertEquals(emptyMap<String, List<String>>(), ShpSidecar.groupByPrefix(listOf("a.txt", "b.md")))
    }
}

/** R9：DBF 編碼探測（D14-5）—— 檔頭二進位不得污染記錄區判定 */
class DbfCodecTest {

    /** 構造最小 DBF：32 bytes 檔頭 + 欄位描述 + 記錄區 */
    private fun buildDbf(recordBytes: ByteArray, recordCount: Int = 1): ByteArray {
        val headerLen = 32 + 32 + 1 // 一個欄位描述 + 0x0D 終止
        val out = ByteArray(headerLen + recordBytes.size + 1)
        out[0] = 0x03
        out[4] = (recordCount and 0xFF).toByte()
        out[5] = ((recordCount shr 8) and 0xFF).toByte()
        out[8] = (headerLen and 0xFF).toByte()
        out[9] = ((headerLen shr 8) and 0xFF).toByte()
        out[10] = (recordBytes.size and 0xFF).toByte()
        out[11] = ((recordBytes.size shr 8) and 0xFF).toByte()
        // 欄位描述：NAME C 254
        val fd = 32
        "NAME".toByteArray().copyInto(out, fd)
        out[fd + 11] = 'C'.code.toByte()
        out[fd + 16] = 254.toByte()
        out[headerLen - 1] = 0x0D
        recordBytes.copyInto(out, headerLen)
        out[out.size - 1] = 0x1A
        return out
    }

    @Test fun `記錄區為 UTF-8 時判定 UTF-8`() {
        val bytes = buildDbf("雲南省".toByteArray(Charsets.UTF_8))
        val d = DbfCodec.detect(bytes)
        assertEquals("UTF-8", d.charset)
        assertEquals("UTF-8", d.cpgTag)
    }

    @Test fun `檔頭含非法 UTF-8 位元組也不影響判定`() {
        // 記錄數 1000 = 0x03E8 → 檔頭含 0xE8，對 UTF-8 非法
        val bytes = buildDbf("雲南省".toByteArray(Charsets.UTF_8), recordCount = 1000)
        assertTrue((bytes[4].toInt() and 0xFF) == 0xE8)
        assertEquals("UTF-8", DbfCodec.detect(bytes).charset)
    }

    @Test fun `記錄區為 GBK 時判定 GBK 且標籤為 gbk`() {
        val bytes = buildDbf("雲南省".toByteArray(charset("GBK")))
        val d = DbfCodec.detect(bytes)
        assertEquals("GBK", d.charset)
        assertEquals("gbk", d.cpgTag)
    }

    @Test fun `記錄區起點解析`() {
        val bytes = buildDbf("x".toByteArray())
        assertEquals(65, DbfCodec.recordOffset(bytes))
    }

    @Test fun `非法檔頭長度時回退 0`() {
        val bytes = ByteArray(64)
        assertEquals(0, DbfCodec.recordOffset(bytes))
    }

    @Test fun `cpg 標籤正規化`() {
        assertEquals("UTF-8", DbfCodec.normalizeCpg("UTF-8"))
        assertEquals("UTF-8", DbfCodec.normalizeCpg("utf-8"))
        assertEquals("gbk", DbfCodec.normalizeCpg("936"))
        assertEquals("gbk", DbfCodec.normalizeCpg("ANSI 936"))
        assertEquals("gbk", DbfCodec.normalizeCpg("GBK"))
        assertEquals("gbk", DbfCodec.normalizeCpg("GB2312"))
        assertEquals("big5", DbfCodec.normalizeCpg("950"))
        assertEquals("windows-1252", DbfCodec.normalizeCpg("ISO-8859-1"))
        assertEquals(null, DbfCodec.normalizeCpg(""))
        assertEquals(null, DbfCodec.normalizeCpg("KOI8-R"))
    }
}

/** R9：zip 形態 shapefile 原生解壓（D14-5 補充） */
class ShpZipExtractorTest {

    /** 構造最小 shapefile zip（含目錄前綴，模擬 QGIS 匯出） */
    private fun buildZip(prefix: String, includeDbf: Boolean, includePrj: Boolean): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(out).use { zos ->
            fun entry(name: String, data: ByteArray) {
                zos.putNextEntry(java.util.zip.ZipEntry(name))
                zos.write(data)
                zos.closeEntry()
            }
            entry("$prefix/", ByteArray(0))
            entry("$prefix/$prefix.shp", ByteArray(8) { 0 })
            if (includeDbf) entry("$prefix/$prefix.dbf", ByteArray(16) { 1 })
            if (includePrj) entry("$prefix/$prefix.prj", "GEOGCS[\"WGS 84\"]".toByteArray())
        }
        return out.toByteArray()
    }

    @Test fun `解壓並配對 sidecar`() {
        val zip = buildZip("Ming_Stations_2016", includeDbf = true, includePrj = true)
        val p = ShpZipExtractor.extract(zip)!!
        assertEquals("Ming_Stations_2016", p.name)
        assertEquals(8, p.shpBytes.size)
        assertEquals(16, p.dbfBytes!!.size)
        assertTrue(p.prjText!!.contains("GEOGCS"))
        assertEquals(null, p.cpgText)
    }

    @Test fun `缺 dbf 時 dbf 為 null`() {
        val zip = buildZip("a", includeDbf = false, includePrj = true)
        val p = ShpZipExtractor.extract(zip)!!
        assertEquals(null, p.dbfBytes)
    }

    @Test fun `qpj 與 prj 並存時以 prj 優先`() {
        val out = java.io.ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(out).use { zos ->
            fun entry(name: String, data: ByteArray) {
                zos.putNextEntry(java.util.zip.ZipEntry(name))
                zos.write(data)
                zos.closeEntry()
            }
            entry("t.shp", ByteArray(4))
            entry("t.prj", "PRJ_WKT".toByteArray())
            entry("t.qpj", "QPJ_WKT".toByteArray())
        }
        val p = ShpZipExtractor.extract(out.toByteArray())!!
        assertTrue(p.prjText!!.contains("PRJ_WKT"))
    }

    @Test fun `zip 內無 shp 時回傳 null`() {
        val out = java.io.ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(out).use { zos ->
            zos.putNextEntry(java.util.zip.ZipEntry("readme.txt"))
            zos.write("hi".toByteArray())
            zos.closeEntry()
        }
        assertEquals(null, ShpZipExtractor.extract(out.toByteArray()))
    }
}
