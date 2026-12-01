package com.kmlens.app

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.kmlens.domain.CsvConverter
import com.kmlens.domain.GpxConverter
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * R9 仪器冒烟：格式扩展（GPX / CSV / GeoJSONSeq / gx:Track / 散檔案 shapefile 桥）。
 *
 * 断言锁定的是「R9 新增能力的存在与可用」，防止后续改动误删内核补丁；
 * SAF 多選/樹選擇等互動落點屬真機人工驗證邊界。
 */
@RunWith(AndroidJUnit4::class)
class R9FormatSmokeTest {

    private val gpx = """<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="t" xmlns="http://www.topografix.com/GPX/1/1">
  <metadata><name>測試軌跡</name></metadata>
  <wpt lat="22.5431" lon="114.0579"><name>起點</name><time>2024-05-01T08:00:00Z</time></wpt>
  <trk><name>主線</name><trkseg>
    <trkpt lat="22.5431" lon="114.0579"><time>2024-05-01T08:00:00Z</time></trkpt>
    <trkpt lat="22.5441" lon="114.0589"><time>2024-05-01T08:00:30Z</time></trkpt>
    <trkpt lat="22.5451" lon="114.0599"><time>2024-05-01T08:01:00Z</time></trkpt>
  </trkseg></trk>
</gpx>"""

    private val gxTrackKml = """<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
<Document><name>gxTrackTest</name>
<Placemark><name>gx航跡</name><gx:Track>
  <when>2024-05-01T08:00:00Z</when><gx:coord>114.05 22.54 0</gx:coord>
  <when>2024-05-01T08:01:00Z</when><gx:coord>114.06 22.55 0</gx:coord>
  <when>2024-05-01T08:02:00Z</when><gx:coord>114.07 22.56 0</gx:coord>
</gx:Track></Placemark>
</Document></kml>"""

    /** 取 WebView 并执行 JS，返回二次编码还原后的字符串 */
    private fun eval(scenario: ActivityScenario<MainActivity>, js: String, timeoutMs: Long = 20000): String {
        val result = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        scenario.onActivity { activity ->
            val field = MainActivity::class.java.getDeclaredField("webView")
            field.isAccessible = true
            val web = field.get(activity) as android.webkit.WebView
            web.evaluateJavascript(js) { value ->
                result.set(value)
                latch.countDown()
            }
        }
        latch.await(timeoutMs, TimeUnit.SECONDS)
        return result.get()?.trim('"')?.replace("\\\"", "\"") ?: ""
    }

    /**
     * 等待內核就緒（WebView 載入 index.html 是異步的，ActivityScenario.launch 返回時腳本未必已執行）。
     * 就緒判據：L 與 R9 補丁對象同時存在。
     */
    private fun awaitKernel(scenario: ActivityScenario<MainActivity>, timeoutMs: Long = 30000): String {
        val probe = AtomicReference<String?>(null)
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val raw = eval(
                scenario,
                "JSON.stringify({L:(typeof L),seq:(typeof parseGeoJsonSeq)," +
                    "shp:(typeof window.__onKmlensShapefile)," +
                    "ready:document.readyState})"
            )
            probe.set(raw)
            if (raw.contains("\"L\":\"object\"") && raw.contains("\"seq\":\"function\"")) return raw
            Thread.sleep(500)
        }
        return probe.get() ?: ""
    }

    @Test fun r9KernelPatchesRegistered() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            val ready = awaitKernel(scenario)
            assertTrue("內核未就緒: $ready", ready.contains("\"L\":\"object\""))
            val raw = eval(
                scenario,
                "JSON.stringify({seq:(typeof parseGeoJsonSeq),gx:(typeof gxTrack)," +
                    "props:(typeof propsTable),xd:(typeof extendedData),shp:(typeof window.__onKmlensShapefile)," +
                    "fn:(typeof featName),icon:(typeof L!=='undefined'&&typeof L.icon)})"
            )
            assertTrue("R9 补丁未注册: $raw", raw.contains("\"seq\":\"function\""))
            assertTrue("R9 gxTrack 缺失: $raw", raw.contains("\"gx\":\"function\""))
            assertTrue("R9 propsTable 缺失: $raw", raw.contains("\"props\":\"function\""))
            assertTrue("R9 extendedData 缺失: $raw", raw.contains("\"xd\":\"function\""))
            assertTrue("R9 shapefile 散档桥缺失: $raw", raw.contains("\"shp\":\"function\""))
            assertTrue("R9 要素命名启发式缺失: $raw", raw.contains("\"fn\":\"function\""))
            // R9 修复回归：IconStyle 不含 <Icon> 时 K.txt(null,...) 崩溃（真机堆栈实证）——
            // 运行时行为断言：无 <Icon> 的 IconStyle 解析不抛异常且正常返回
            val fixRaw = eval(
                scenario,
                "(function(){try{" +
                    "var d=new DOMParser().parseFromString('<Style><IconStyle><scale>2</scale></IconStyle></Style>','application/xml');" +
                    "var o=parseStyleEl(d.documentElement,{});" +
                    "return JSON.stringify({ok:1,scale:o.scale||null});" +
                    "}catch(e){return JSON.stringify({ok:0,err:e.message});}})()"
            )
            assertTrue("IconStyle 无 <Icon> 解析崩溃（判空修复缺失）: $fixRaw", fixRaw.contains("\"ok\":1"))
        }
    }

    @Test fun r9GeoJsonSeqDispatchByExtension() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitKernel(scenario)
            val lines = """{"type":"Feature","properties":{"name":"A"},"geometry":{"type":"Point","coordinates":[114.05,22.54]}}
{"type":"Feature","properties":{"name":"B"},"geometry":{"type":"Point","coordinates":[114.06,22.55]}}"""
            val raw = eval(
                scenario,
                "(function(){try{" +
                    "var p = parseData(" + JSONObject.quote(lines) + ", 'x.geojsonl');" +
                    "return JSON.stringify({n:p.feats.length,names:p.feats.map(f=>f.name).join(',')});" +
                    "}catch(e){return JSON.stringify({err:e.message});}})()"
            )
            assertTrue("GeoJSONSeq 未按扩展名派发: $raw", raw.contains("\"n\":2"))
            assertTrue("GeoJSONSeq 要素名缺失: $raw", raw.contains("A,B"))
        }
    }

    @Test fun r9GpxViaNativeConverterRenders() {
        val geo = GpxConverter.convert(gpx).geoJson
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitKernel(scenario)
            val raw = eval(
                scenario,
                "(function(){try{" +
                    "window.__onKmlensFile('track.gpx', " + JSONObject.quote(geo) + ");" +
                    "return JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                    "names:(typeof feats!=='undefined'?feats.map(f=>f.name+'['+f.kind+']').join(';'):'')," +
                    "tb:(typeof feats!=='undefined'&&feats[0]?feats[0].tb:null)," +
                    "err:(document.getElementById('err')||{}).textContent||null});" +
                    "}catch(e){return JSON.stringify({err:e.message});}})()"
            )
            assertTrue("GPX 未渲染: $raw", raw.contains("\"n\":2"))
            assertTrue("GPX 线要素类型应为 line: $raw", raw.contains("[line]"))
            assertTrue("GPX 未进年份时间轴: $raw", raw.contains("\"tb\":2024"))
        }
    }

    @Test fun r9CsvViaNativeConverterRenders() {
        val geo = CsvConverter.convert("name,lat,lon\n深圳展覽館,22.5431,114.0579\n").geoJson
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitKernel(scenario)
            val raw = eval(
                scenario,
                "(function(){try{" +
                    "window.__onKmlensFile('pts.csv', " + JSONObject.quote(geo) + ");" +
                    "return JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                    "names:(typeof feats!=='undefined'?feats.map(f=>f.name).join(';'):'')," +
                    "err:(document.getElementById('err')||{}).textContent||null," +
                    "tbl:(typeof propsTable==='function'?propsTable({name:'深圳展覽館',lat:'22.5431',lon:'114.0579'}).indexOf('22.5431')>-1:false)});" +
                    "}catch(e){return JSON.stringify({err:e.message});}})()"
            )
            assertTrue("CSV 未渲染: $raw", raw.contains("\"n\":1"))
            assertTrue("CSV 要素名缺失: $raw", raw.contains("深圳展覽館"))
            assertTrue("CSV 属性表未包含列值: $raw", raw.contains("\"tbl\":true"))
        }
    }

    /**
     * R13：CSV-WKT 几何列 + CHGIS 年代字段 → 时间轴全链路。
     * QGIS「导出 CSV（WKT）」+ CHGIS BEG_YR/END_YR 是同一工作流的两个关键形态，
     * 断言锁定：WKT 几何解析、年代启发式（featTime）映射 tb/te、负数年（公元前）保留。
     */
    @Test fun r13CsvWktWithYearsMapsToTimeline() {
        val geo = CsvConverter.convert(
            "name,geom,BEG_YR,END_YR\n" +
                "A城,POINT (114.05 22.55),-221,1911\n" +
                "B城,POINT (113.3 23.1),1912,1949\n"
        ).geoJson
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitKernel(scenario)
            val raw = eval(
                scenario,
                "(function(){try{" +
                    "window.__onKmlensFile('chgis.csv', " + JSONObject.quote(geo) + ");" +
                    "return JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                    "times:(typeof feats!=='undefined'?feats.map(f=>f.name+':'+f.tb+'-'+f.te).join(';'):'')," +
                    "hasTime:(typeof feats!=='undefined'&&feats.length?feats.some(f=>f.tb!=null):null)," +
                    "err:(document.getElementById('err')||{}).textContent||null});" +
                    "}catch(e){return JSON.stringify({err:e.message});}})()"
            )
            assertTrue("CSV-WKT 未渲染: $raw", raw.contains("\"n\":2"))
            assertTrue("负数年丢失: $raw", raw.contains("A城:-221-1911"))
            assertTrue("年代区间丢失: $raw", raw.contains("B城:1912-1949"))
            assertTrue("时间轴未激活: $raw", raw.contains("\"hasTime\":true"))
        }
    }

    @Test fun r9GxTrackRendersAsLineWithTime() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            awaitKernel(scenario)
            val raw = eval(
                scenario,
                "(function(){try{" +
                    "window.__onKmlensFile('track.kml', " + JSONObject.quote(gxTrackKml) + ");" +
                    "return JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                    "kind:(typeof feats!=='undefined'&&feats[0]?feats[0].kind:null)," +
                    "tb:(typeof feats!=='undefined'&&feats[0]?feats[0].tb:null)," +
                    "built:(typeof feats!=='undefined'?feats.filter(f=>f.fg).length:-1)," +
                    "err:(document.getElementById('err')||{}).textContent||null});" +
                    "}catch(e){return JSON.stringify({err:e.message});}})()"
            )
            assertTrue("gx:Track 未生成要素: $raw", raw.contains("\"n\":1"))
            assertTrue("gx:Track 未识别为线要素: $raw", raw.contains("\"kind\":\"line\""))
            assertTrue("gx:Track 未进年份时间轴: $raw", raw.contains("\"tb\":2024"))
        }
    }
}
