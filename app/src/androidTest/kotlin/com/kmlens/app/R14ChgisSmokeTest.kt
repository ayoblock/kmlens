package com.kmlens.app

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * R14 仪器冒烟：CHGIS V6 時代政區點（万级要素）全链路。
 *
 * 測試資料：CHGIS_V6_Time_Counties.zip（CHGIS V6 時代縣級政區點，10522 點 / 23 欄位 /
 * dbf 3.3MB / GBK（.cpg 標註 936）/ WGS84 / NAME_CH 中文名 / BEG_YR-END_YR 年代）。
 *
 * 覆蓋：①zip 形態 shapefile 原生解壓（ShpZipExtractor）+ 組裝（GBK 編碼判別）；
 *      ②內核 shpjs 渲染 10522 點（万级效能留痕）；
 *      ③R14 命名：NAME_CH 為預設元素名（中文，非拼音 NAME_PY）；
 *      ④R13 featTime：BEG_YR/END_YR 數值年代 → 時間軸。
 */
@RunWith(AndroidJUnit4::class)
class R14ChgisSmokeTest {

    private val base = "CHGIS_V6_Time_Counties"
    private val expectedCount = 10522

    private fun evalJs(scenario: ActivityScenario<MainActivity>, expr: String): String {
        val result = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        scenario.onActivity { activity ->
            val field = MainActivity::class.java.getDeclaredField("webView")
            field.isAccessible = true
            val web = field.get(activity) as android.webkit.WebView
            web.evaluateJavascript(expr) { v ->
                result.set(v)
                latch.countDown()
            }
        }
        latch.await(30, TimeUnit.SECONDS)
        return result.get()?.trim('"')?.replace("\\\"", "\"") ?: ""
    }

    @Test fun chgisZipRenders10kPointsWithNameChAndTimeline() {
        // ① zip 原生解压 + 组装（GBK 判别）
        val instr = InstrumentationRegistry.getInstrumentation()
        val zipBytes = instr.context.assets.open("$base.zip").use { it.readBytes() }
        val extracted = com.kmlens.domain.ShpZipExtractor.extract(zipBytes)
        assertTrue("zip 解壓失敗（缺 .shp）", extracted != null)
        val payload = ShapefileSidecars.assembleFromBytes(
            base, extracted!!.shpBytes, extracted.dbfBytes, extracted.prjText, extracted.cpgText
        )
        assertTrue("幾何未組裝", payload.shpBase64.isNotEmpty())
        assertTrue("屬性表未組裝", payload.dbfBase64.isNotEmpty())
        assertEquals("GBK 編碼未識別（.cpg=936）", "gbk", payload.cpg)
        assertTrue("不應報告缺失: ${payload.missing}", payload.missing.isEmpty())

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // ② 等待内核与 shpjs 就绪
            var ready = ""
            val readyDeadline = System.currentTimeMillis() + 30000
            while (System.currentTimeMillis() < readyDeadline) {
                ready = evalJs(scenario,
                    "JSON.stringify({L:(typeof L),shp:(typeof window.__onKmlensShapefile)," +
                        "shpjs:(typeof shp)})")
                if (ready.contains("\"L\":\"object\"") && ready.contains("\"shpjs\":\"function\"")) break
                Thread.sleep(500)
            }
            assertTrue("内核未就绪: $ready", ready.contains("\"L\":\"object\""))
            assertTrue("shpjs 未載入: $ready", ready.contains("\"shpjs\":\"function\""))

            // ③ 推送 payload（shp 287KB + dbf 3.3MB base64 ≈ 4.5MB，与主流程 pushShapefilePayload 同路徑）
            val t0 = System.currentTimeMillis()
            evalJs(scenario,
                "window.__onKmlensShapefile('" + base + "'," +
                    org.json.JSONObject.quote(payload.shpBase64) + "," +
                    org.json.JSONObject.quote(payload.dbfBase64) + ",'" +
                    payload.cpg + "'," + org.json.JSONObject.quote(payload.prj) + ");" +
                    "'pushed'")

            // ④ 轮询渲染结果（万级要素给足 120s）
            var raw = ""
            var elapsedMs = -1L
            for (i in 0 until 120) {
                Thread.sleep(1000)
                raw = evalJs(scenario,
                    "JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                        "unnamed:(typeof feats!=='undefined'?feats.filter(f=>!f.name||/^要素 \\d+\$/.test(f.name)||f.name==='(無名)').length:-1)," +
                        "first:(typeof feats!=='undefined'&&feats[0]?feats[0].name:null)," +
                        "withTime:(typeof feats!=='undefined'?feats.filter(f=>f.tb!=null).length:-1)," +
                        "err:(document.getElementById('err')||{}).textContent||null})")
                val n = Regex("\"n\":(\\d+)").find(raw)?.groupValues?.get(1)?.toInt() ?: -1
                if (n == expectedCount) {
                    elapsedMs = System.currentTimeMillis() - t0
                    break
                }
            }
            assertTrue("未渲染 $expectedCount 點，最後狀態: $raw", raw.contains("\"n\":$expectedCount"))
            assertTrue("渲染中斷錯誤: $raw", raw.contains("\"err\":null"))
            // ③ NAME_CH 命名：全部有名、首要素為中文（非拼音）
            assertEquals("存在未命名要素: $raw", 0,
                Regex("\"unnamed\":(\\d+)").find(raw)?.groupValues?.get(1)?.toInt() ?: -1)
            val firstName = Regex("\"first\":\"(.*?)\"").find(raw)?.groupValues?.get(1) ?: ""
            assertTrue("首要素名非中文（NAME_CH 未生效）: $firstName",
                firstName.matches(Regex(".*[\\u4e00-\\u9fa5].*")))
            // ④ featTime：BEG_YR/END_YR → 時間軸
            val withTime = Regex("\"withTime\":(\\d+)").find(raw)?.groupValues?.get(1)?.toInt() ?: 0
            assertTrue("年代欄位未映射時間軸: $raw", withTime > expectedCount / 2)
            println("R14 CHGIS $expectedCount 點渲染耗時 ${elapsedMs}ms（含 shpjs 解析與分層構建）")
        }
    }
}
