package com.kmlens.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** R13：WKT → GeoJSON 几何（QGIS/CHGIS 生态，D18-1） */
class WktParserTest {

    @Test fun `POINT 解析`() {
        val g = WktParser.parse("POINT (114.0579 22.5431)")
        assertNotNull(g)
        assertTrue(g!!.contains("\"type\":\"Point\""))
        assertTrue(g.contains("[114.0579,22.5431]"))
    }

    @Test fun `小写类型与多余空白`() {
        // WKT 坐标对内用空格分隔（逗号只分隔元组），逗号紧跟坐标是非法形态
        val g = WktParser.parse("  point( 114.0  22.5 ) ")
        assertNotNull(g)
        assertTrue(g!!.contains("[114,22.5]"))
    }

    @Test fun `LINESTRING 解析`() {
        val g = WktParser.parse("LINESTRING (114 22, 114.1 22.1, 114.2 22.2)")
        assertNotNull(g)
        assertTrue(g!!.contains("\"type\":\"LineString\""))
        assertTrue(g.contains("[114.1,22.1]"))
    }

    @Test fun `POLYGON 含环`() {
        val g = WktParser.parse("POLYGON ((114 22, 115 22, 115 23, 114 22))")
        assertNotNull(g)
        assertTrue(g!!.contains("\"type\":\"Polygon\""))
        assertTrue(g.contains("[[["))  // rings 嵌套
    }

    @Test fun `MULTIPOINT 双形态`() {
        val a = WktParser.parse("MULTIPOINT ((114 22), (115 23))")
        val b = WktParser.parse("MULTIPOINT (114 22, 115 23)")
        assertNotNull(a); assertNotNull(b)
        assertTrue(a!!.contains("[114,22]"))
        assertTrue(b!!.contains("[115,23]"))
        assertEquals(
            a.replace(" ", ""), b.replace(" ", "")
        )
    }

    @Test fun `MULTIPOLYGON 嵌套`() {
        val g = WktParser.parse("MULTIPOLYGON (((114 22, 115 22, 115 23, 114 22)), ((116 22, 117 22, 117 23, 116 22)))")
        assertNotNull(g)
        assertTrue(g!!.contains("\"type\":\"MultiPolygon\""))
        assertTrue(g.contains("[[[")) 
    }

    @Test fun `Z 与 ZM 附加维被吞掉`() {
        val g = WktParser.parse("POINT Z (114 22 15)")
        assertNotNull(g)
        assertFalse(g!!.contains("15"))
        val g2 = WktParser.parse("LINESTRING ZM (114 22 1 2, 115 23 3 4)")
        assertNotNull(g2)
        assertFalse(g2!!.contains("3,4"))
    }

    @Test fun `GEOMETRYCOLLECTION 嵌套`() {
        val g = WktParser.parse("GEOMETRYCOLLECTION (POINT (114 22), LINESTRING (114 22, 115 23))")
        assertNotNull(g)
        assertTrue(g!!.contains("\"type\":\"GeometryCollection\""))
        assertTrue(g.contains("\"type\":\"Point\""))
        assertTrue(g.contains("\"type\":\"LineString\""))
    }

    @Test fun `EMPTY 几何`() {
        val g = WktParser.parse("POINT EMPTY")
        assertNotNull(g)
        assertTrue(g!!.contains("[]"))
        val g2 = WktParser.parse("MULTIPOLYGON EMPTY")
        assertNotNull(g2)
    }

    @Test fun `畸形输入返回 null 不抛异常`() {
        assertNull(WktParser.parse("POINT (114)"))
        assertNull(WktParser.parse("POINT (abc def)"))
        assertNull(WktParser.parse("LINESTRING (114 22"))
        assertNull(WktParser.parse("NOT_A_WKT (1 2)"))
        assertNull(WktParser.parse(""))
        assertNull(WktParser.parse("POINT (114 22) 尾部残留"))
    }

    @Test fun `looksLikeWkt 判定`() {
        assertTrue(WktParser.looksLikeWkt("POINT (1 2)"))
        assertTrue(WktParser.looksLikeWkt("point empty"))
        assertFalse(WktParser.looksLikeWkt("22.5,114.0"))
        assertFalse(WktParser.looksLikeWkt(""))
    }

    @Test fun `convertFile 逐行转 FeatureCollection`() {
        val r = WktParser.convertFile(
            "POINT (114 22)\nPOLYGON ((114 22, 115 22, 115 23, 114 22))\nPOINT (abc\n\n"
        )
        assertEquals(2, r.loaded)
        assertEquals(1, r.skipped)   // 有关键字但解析失败才计数；纯文本行忽略
        assertTrue(r.geoJson.contains("\"type\":\"FeatureCollection\""))
        assertTrue(r.geoJson.contains("WKT 1"))
        assertTrue(r.geoJson.contains("WKT 2"))
    }

    @Test fun `convertFile 容忍 id 前缀形态`() {
        val r = WktParser.convertFile("id\twkt\n1\tPOINT (114 22)\n2;POINT (115 23)\n")
        assertEquals(2, r.loaded)
        assertEquals(0, r.skipped)
    }

    @Test fun `convertFile 全坏行明确报错`() {
        try {
            WktParser.convertFile("POINT (abc\nPOLYGON ((x))\n")
            org.junit.Assert.fail("应抛出")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("无有效几何"))
        }
    }
}
