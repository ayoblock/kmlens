package com.kmlens.app

import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipInputStream

/**
 * R9 仪器冒烟：shapefile 散檔案 sidecar 組裝與渲染（D14-5）。
 *
 * 測試資料：Ming_Stations_2016（明代驛站 CHGIS，1000 點 / 18 欄位 / dbf 3.6MB / WGS84 / UTF-8 無 .cpg）。
 * 覆蓋：①原生組裝（.dbf 存在時自動探測 UTF-8→936 編碼、.prj 優先於 .qpj）；
 *      ②內核經 shpjs 渲染 1000 點（幾何路徑；DBF 4.8MB base64 不塞入 JS，改由 ① 驗證）。
 */
@RunWith(AndroidJUnit4::class)
class R9ShapefileSmokeTest {

    private val base = "Ming_Stations_2016"

    /**
     * 從 androidTest assets 解壓測試 zip 到快取目錄（模擬真機上的散檔案）。
     *
     * 注意：儀器測試與被測 App 同進程同 uid，測試包的 data 目錄不可寫，
     * 故一律寫入 targetContext 的快取目錄；assets 則仍從測試包讀取。
     */
    private fun extractFixture(): File {
        val instr = InstrumentationRegistry.getInstrumentation()
        val ctx = instr.context
        val target = instr.targetContext
        val dir = File(target.cacheDir, base).apply { mkdirs() }
        assertTrue("無法建立測試目錄：$dir", dir.isDirectory)
        val assets = ctx.assets.open("$base.zip")
        ZipInputStream(assets).use { zin ->
            while (true) {
                val e = zin.nextEntry ?: break
                if (e.isDirectory) continue
                val out = File(dir, File(e.name).name)
                out.outputStream().use { zin.copyTo(it) }
            }
        }
        return dir
    }

    @Test fun looseSidecarsAssembleWithDetectedEncoding() {
        val dir = extractFixture()
        val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
        val shp = File(dir, "$base.shp")
        val dbf = File(dir, "$base.dbf")
        val prj = File(dir, "$base.prj")
        val qpj = File(dir, "$base.qpj")
        assertTrue("测试数据缺失: $dir", shp.exists() && dbf.exists() && prj.exists())

        val payload = ShapefileSidecars.assemble(
            resolver, base, Uri.fromFile(shp),
            mapOf(
                "dbf" to Uri.fromFile(dbf),
                "prj" to Uri.fromFile(prj),
                "qpj" to Uri.fromFile(qpj)
            )
        )
        assertTrue("几何未組裝", payload.shpBase64.isNotEmpty())
        assertTrue("属性表未組裝", payload.dbfBase64.isNotEmpty())
        // DBF 为 UTF-8 且无 .cpg → 探测结果应为 UTF-8
        assertEquals("UTF-8", payload.cpg)
        // .prj 优先于 .qpj（WKT 文本）
        assertTrue("坐标系未讀取: ${payload.prj}", payload.prj.contains("GEOGCS"))
        assertTrue("不应报告缺失: ${payload.missing}", payload.missing.isEmpty())
    }

    /**
     * R9：命名启发式 —— DBF 欄位名多樣（無 name 欄位）時，
     * 內核應從 *_LABEL / *_NAME 之類欄位取到有意義的名稱。
     */
    @Test fun featNameHeuristicPicksLabelField() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            val result = AtomicReference<String?>(null)
            val latch = CountDownLatch(1)
            val holder = arrayOfNulls<android.webkit.WebView>(1)
            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                holder[0] = field.get(activity) as android.webkit.WebView
            }
            val web = holder[0] ?: throw AssertionError("webView 未就緒")
            val handler = android.os.Handler(android.os.Looper.getMainLooper())
            var tries = 0
            // 先輪詢內核就緒（featName 由補丁注入主腳本，頁面未就緒時一次性探針會落空）
            val probe = object : Runnable {
                override fun run() {
                    web.evaluateJavascript("typeof featName") { v ->
                        if (v != null && v.contains("function")) {
                            web.evaluateJavascript(
                                "JSON.stringify({a:featName({name:'直接名'},0)," +
                                    "b:featName({YZ_LABEL:'雲南府'},1)," +
                                    "c:featName({STATION_NAME:'驛站'},2)," +
                                    "d:featName({SRC:'PA_1903',YZ_ID:1},3)," +
                                    "e:featName({},4)," +
                                    "f:featName({NAME_PY:'Baode Zhou',NAME_CH:'保德州'},5)," +
                                    "g:featName({name:'Eng',NAME_CH:'中文'},6)})"
                            ) { r -> result.set(r); latch.countDown() }
                        } else if (++tries < 40) handler.postDelayed(this, 500)
                        else latch.countDown()
                    }
                }
            }
            handler.postDelayed(probe, 500)
            latch.await(25, TimeUnit.SECONDS)
            val raw = result.get()?.trim('"')?.replace("\\\"", "\"") ?: ""
            assertTrue("featName 未就绪: $raw", raw.contains("\"a\""))
            assertTrue("直接 name 未採用: $raw", raw.contains("\"a\":\"直接名\""))
            assertTrue("*_LABEL 欄位未採用: $raw", raw.contains("\"b\":\"雲南府\""))
            assertTrue("*_NAME 欄位未採用: $raw", raw.contains("\"c\":\"驛站\""))
            assertTrue("首個文字欄位未採用: $raw", raw.contains("\"d\":\"PA_1903\""))
            assertTrue("空屬性應回退序號: $raw", raw.contains("\"e\":\"要素 5\""))
            // R14：NAME_CH 优先于拼音 NAME_PY 与後綴欄位（p.name 直接名仍為最高優先，R9 既有設計）
            assertTrue("NAME_CH 未優先於 NAME_PY: $raw", raw.contains("\"f\":\"保德州\""))
            assertTrue("直接 name 應保持最高優先: $raw", raw.contains("\"g\":\"Eng\""))
        }
    }

    /**
     * R9：多選降級（③）—— 一次選 .shp/.dbf/.prj，按前綴分組。
     * 用真實 MediaStore URI 驗證 groupSelections + assemble 的完整鏈路。
     */
    @Test fun multiSelectGroupsByPrefixAndAssembles() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val resolver = ctx.contentResolver
        val dir = extractFixture()
        val inserted = ArrayList<Uri>()

        fun insert(name: String): Uri {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(android.provider.MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
            }
            val uri = resolver.insert(
                android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values
            ) ?: throw IllegalStateException("MediaStore 插入失敗")
            resolver.openOutputStream(uri)!!.use { out ->
                // 內容一律取同名夾具檔（混入檔僅檔名不同，用於驗證分組不誤配）
                val srcName = if (name.startsWith("other_")) {
                    name.removePrefix("other_").let { rest ->
                        // other_<base>.shp → <base>.shp
                        if (rest.startsWith(base)) rest else rest.substringAfterLast('_', rest)
                    }
                } else name
                File(dir, srcName).inputStream().use { it.copyTo(out) }
            }
            inserted.add(uri)
            return uri
        }

        try {
            val shpUri = insert("$base.shp")
            val dbfUri = insert("$base.dbf")
            val prjUri = insert("$base.prj")
            // 混入另一個前綴的檔案，驗證分組不會誤配
            val otherUri = insert("other_${base}.shp")

            val grouped = ShapefileSidecars.groupSelections(resolver, listOf(shpUri, dbfUri, prjUri, otherUri))
            assertTrue("多選未配對到 .shp：$grouped", grouped != null)
            val (pickedShp, sidecars) = grouped!!
            assertEquals("選錯了 .shp", shpUri, pickedShp)
            assertEquals(3, sidecars.size)
            assertTrue("缺少 .dbf", sidecars.containsKey("dbf"))
            assertTrue("缺少 .prj", sidecars.containsKey("prj"))

            val payload = ShapefileSidecars.assemble(resolver, base, pickedShp, sidecars)
            assertTrue("幾何未組裝", payload.shpBase64.isNotEmpty())
            assertTrue("屬性表未組裝", payload.dbfBase64.isNotEmpty())
            assertEquals("UTF-8", payload.cpg)
            assertTrue("不應報告缺失: ${payload.missing}", payload.missing.isEmpty())
        } finally {
            inserted.forEach { runCatching { resolver.delete(it, null, null) } }
        }
    }

    @Test fun shpGeometryRendersThousandPoints() {
        val dir = extractFixture()
        val resolver = InstrumentationRegistry.getInstrumentation().targetContext.contentResolver
        val shp = File(dir, "$base.shp")
        val payload = ShapefileSidecars.assemble(
            resolver, base, Uri.fromFile(shp), emptyMap()
        )
        assertTrue("缺少坐标系提示", payload.missing.any { it.contains(".prj") })

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // 等待内核就绪（WebView 异步加载 index.html；shp.min.js 也是异步 loadScriptSeq）
            var ready = ""
            val readyDeadline = System.currentTimeMillis() + 30000
            while (System.currentTimeMillis() < readyDeadline) {
                val probe = AtomicReference<String?>(null)
                val l0 = CountDownLatch(1)
                scenario.onActivity { activity ->
                    val field = MainActivity::class.java.getDeclaredField("webView")
                    field.isAccessible = true
                    val web = field.get(activity) as android.webkit.WebView
                    web.evaluateJavascript(
                        "JSON.stringify({L:(typeof L),shp:(typeof window.__onKmlensShapefile)," +
                            "shpjs:(typeof shp)})"
                    ) { v ->
                        probe.set(v)
                        l0.countDown()
                    }
                }
                l0.await(10, TimeUnit.SECONDS)
                ready = probe.get()?.trim('"')?.replace("\\\"", "\"") ?: ""
                if (ready.contains("\"L\":\"object\"") && ready.contains("\"shpjs\":\"function\"")) break
                Thread.sleep(500)
            }
            assertTrue("内核未就绪: $ready", ready.contains("\"L\":\"object\""))
            assertTrue("shpjs 未載入: $ready", ready.contains("\"shpjs\":\"function\""))

            val result = AtomicReference<String?>(null)
            val latch = CountDownLatch(1)
            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                val web = field.get(activity) as android.webkit.WebView
                val js = "window.__onKmlensShapefile('" + base + "'," +
                    org.json.JSONObject.quote(payload.shpBase64) + ",'" +
                    payload.dbfBase64 + "','" + payload.cpg + "','');" +
                    "JSON.stringify({pending:true});"
                web.evaluateJavascript(js) { value ->
                    result.set(value)
                    latch.countDown()
                }
            }
            latch.await(20, TimeUnit.SECONDS)

            // shpjs 为异步解析，轮询要素数量
            var raw = ""
            for (i in 0 until 40) {
                Thread.sleep(500)
                val probe = AtomicReference<String?>(null)
                val l2 = CountDownLatch(1)
                scenario.onActivity { activity ->
                    val field = MainActivity::class.java.getDeclaredField("webView")
                    field.isAccessible = true
                    val web = field.get(activity) as android.webkit.WebView
                    web.evaluateJavascript(
                        "JSON.stringify({n:(typeof feats!=='undefined'?feats.length:-1)," +
                            "unnamed:(typeof feats!=='undefined'?feats.filter(f=>!f.name||/^要素 \\d+\$/.test(f.name)||f.name==='(無名)').length:-1)," +
                            "first:(typeof feats!=='undefined'&&feats[0]?feats[0].name:null)," +
                            "err:(document.getElementById('err')||{}).textContent||null})"
                    ) { v ->
                        probe.set(v)
                        l2.countDown()
                    }
                }
                l2.await(10, TimeUnit.SECONDS)
                raw = probe.get()?.trim('"')?.replace("\\\"", "\"") ?: ""
                if (raw.contains("\"n\":1000")) break
            }
            assertTrue("散檔案未渲染 1000 點，最後狀態: $raw", raw.contains("\"n\":1000"))
            // 本用例刻意不帶 .dbf（3.6MB base64 過大），故要素名均為預設序號
            assertTrue("要素名應全為預設序號: $raw", raw.contains("\"unnamed\":1000"))
        }
    }
}
