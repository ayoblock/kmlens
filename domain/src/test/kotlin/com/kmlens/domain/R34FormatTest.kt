package com.kmlens.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** R34：TopoJSON / ESRIJSON 转换器 */
class R34FormatTest {

    // ==================== TopoJSON ====================

    @Test
    fun topoTransformAndArcDeltaDecodesToPolygon() {
        // 正方形四边 delta 编码：[(0,0),(1,0),(1,1),(0,1),(0,0)]
        val text = """
        {"type":"Topology","transform":{"scale":[2,3],"translate":[100,50]},
         "arcs":[[[0,0],[1,0],[0,1],[-1,0],[0,-1]]],
         "objects":{"sq":{"type":"Polygon","arcs":[[0]],
           "properties":{"name":"四邊形","area":12}}}}
        """.trimIndent()
        val r = TopoJsonConverter.convert(text)
        assertEquals(1, r.loaded); assertEquals(0, r.skipped)
        // delta 解码绝对坐标：(0,0),(1,0),(1,1),(0,1),(0,0) → 乘 scale 加 translate
        // (100,50),(102,50),(102,53),(100,53),(100,50)
        assertTrue(r.geoJson.contains("[100,50]"))
        assertTrue(r.geoJson.contains("[102,53]"))
        assertTrue(r.geoJson.contains("\"Polygon\""))
        assertTrue(r.geoJson.contains("四邊形"))
        assertTrue(r.geoJson.contains("\"area\":12"))
    }

    @Test
    fun topoNegativeArcIndexReversesArc() {
        // 弧0: (0,0)→(1,0)；对象用负索引 -1（反向： (1,0)→(0,0)）
        val text = """
        {"type":"Topology","arcs":[[[0,0],[1,0]]],
         "objects":{"l":{"type":"LineString","arcs":[-1]}}}
        """.trimIndent()
        val r = TopoJsonConverter.convert(text)
        assertEquals(1, r.loaded)
        // 反向后首点应为 (1,0)
        assertTrue(r.geoJson.indexOf("[1,0]") < r.geoJson.indexOf("[0,0]"))
    }

    @Test
    fun topoGeometryCollectionMultiTypes() {
        val text = """
        {"type":"Topology","transform":{"scale":[1,1],"translate":[0,0]},
         "arcs":[[[0,0],[5,0]],[[5,5],[9,9]]],
         "objects":{"gc":{"type":"GeometryCollection","geometries":[
            {"type":"Point","coordinates":[3,4],"properties":{"nm":"P1"}},
            {"type":"MultiLineString","arcs":[[0],[1]]},
            {"type":"MultiPolygon","arcs":[[[[0]]],[[[1]]]]}
         ]}}}
        """.trimIndent()
        val r = TopoJsonConverter.convert(text)
        assertEquals(3, r.loaded); assertEquals(0, r.skipped)
        assertTrue(r.geoJson.contains("MultiLineString"))
        assertTrue(r.geoJson.contains("MultiPolygon"))
        assertTrue(r.geoJson.contains("P1"))
    }

    @Test
    fun topoArcStitchDropsDuplicateJunction() {
        // 两弧：(0,0)→(2,0)；(2,0)→(2,3)。拼接后 2,0 只出现一次
        val text = """
        {"type":"Topology","arcs":[[[0,0],[2,0]],[[2,0],[2,3]]],
         "objects":{"l":{"type":"LineString","arcs":[0,1]}}}
        """.trimIndent()
        val r = TopoJsonConverter.convert(text)
        assertEquals(1, r.loaded)
        assertEquals(1, Regex("\\[2,0]").findAll(r.geoJson).count())
    }

    @Test
    fun topoUnknownTypeCountsSkipped() {
        val text = """
        {"type":"Topology","arcs":[],"objects":{
          "bad":{"type":"Bezier","arcs":[]},
          "broken":{"type":"Polygon"},
          "ok":{"type":"Point","coordinates":[1,2]}}}
        """.trimIndent()
        val r = TopoJsonConverter.convert(text)
        assertEquals(1, r.loaded); assertEquals(2, r.skipped)
    }

    @Test
    fun topoRejectsNonTopology() {
        try {
            TopoJsonConverter.convert("""{"type":"FeatureCollection","features":[]}""")
            fail("应拒绝非 Topology")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("Topology"))
        }
        try {
            TopoJsonConverter.convert("not json at all")
            fail("应拒绝非法 JSON")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("解析失敗"))
        }
    }

    // ==================== ESRIJSON ====================

    @Test
    fun esriFeaturesTopLevelWgs84() {
        val text = """
        {"spatialReference":{"wkid":4326},
         "features":[
           {"attributes":{"name":"廣州塔","h":454.0},
            "geometry":{"x":113.323,"y":23.106}},
           {"attributes":{"nm":"路"},
            "geometry":{"paths":[[[113.0,23.0],[114.0,23.5],[114.2,23.6]]]}}]}
        """.trimIndent()
        val r = EsriJsonConverter.convert(text)
        assertEquals(2, r.loaded); assertEquals(0, r.skipped)
        assertTrue(r.geoJson.contains("\"Point\""))
        assertTrue(r.geoJson.contains("\"LineString\""))
        assertTrue(r.geoJson.contains("廣州塔"))
        assertTrue(r.geoJson.contains("\"h\":454"))
    }

    @Test
    fun esriMercatorWkid102100InverseTransform() {
        // Web Mercator 精确构造：lon=60° → x=R*π/3；lat=45° → y=R*ln(tan(3π/8))=R*ln(1+√2)
        val x = 6378137.0 * Math.PI / 3.0
        val y = 6378137.0 * Math.log(1.0 + Math.sqrt(2.0))
        val text = """
        {"spatialReference":{"wkid":102100},
         "features":[{"attributes":{"k":"m"},
            "geometry":{"x":$x,"y":$y}}]}
        """.trimIndent()
        val r = EsriJsonConverter.convert(text)
        assertEquals(1, r.loaded)
        val m = Regex("\"coordinates\":\\[([-0-9.]+),([-0-9.]+)\\]").find(r.geoJson)!!
        assertEquals(60.0, m.groupValues[1].toDouble(), 0.01)
        assertEquals(45.0, m.groupValues[2].toDouble(), 0.01)
    }

    @Test
    fun esriPolygonRingsAndEnvelope() {
        val text = """
        {"features":[
          {"attributes":{"t":"ring"},
           "geometry":{"rings":[[[0,0],[4,0],[4,4],[0,4],[0,0]],[[1,1],[3,1],[3,3],[1,3],[1,1]]]}},
          {"attributes":{"t":"env"},
           "geometry":{"xmin":10,"ymin":20,"xmax":14,"ymax":24}}]}
        """.trimIndent()
        val r = EsriJsonConverter.convert(text)
        assertEquals(2, r.loaded); assertEquals(0, r.skipped)
        assertEquals(2, Regex("\"Polygon\"").findAll(r.geoJson).count())
        assertTrue(r.geoJson.contains("[10,20]"))
        assertTrue(r.geoJson.contains("[14,24]"))
    }

    @Test
    fun esriFeatureSetWrapperAndSingleFeature() {
        val fs = """
        {"featureSet":{"features":[{"attributes":{"id":1},"geometry":{"x":1,"y":2}}]}}
        """.trimIndent()
        assertEquals(1, EsriJsonConverter.convert(fs).loaded)

        val single = """{"geometry":{"x":3,"y":4},"attributes":{"id":2}}"""
        val rs = EsriJsonConverter.convert(single)
        assertEquals(1, rs.loaded)
        assertTrue(rs.geoJson.contains("\"id\":2"))
    }

    @Test
    fun esriNullGeometryAndUnknownGeomCountSkipped() {
        val text = """
        {"features":[
          {"attributes":{"a":1},"geometry":null},
          {"attributes":{"a":2},"geometry":{"weird":1}},
          {"attributes":{"a":3},"geometry":{"x":1,"y":2}}]}
        """.trimIndent()
        val r = EsriJsonConverter.convert(text)
        assertEquals(1, r.loaded); assertEquals(2, r.skipped)
    }

    @Test
    fun esriUnsupportedSrsThrows() {
        val text = """
        {"spatialReference":{"wkid":27700},
         "features":[{"attributes":{},"geometry":{"x":1,"y":2}}]}
        """.trimIndent()
        try {
            EsriJsonConverter.convert(text)
            fail("应拒绝不支持的坐标系")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("27700"))
        }
    }

    @Test
    fun esriRejectsGarbage() {
        try {
            EsriJsonConverter.convert("""{"hello":"world"}""")
            fail("应拒绝无 features 结构")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("features"))
        }
    }
}
