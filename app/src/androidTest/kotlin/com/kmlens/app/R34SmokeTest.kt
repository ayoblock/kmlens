package com.kmlens.app

import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** R34：左列圖標（WMS/MBTiles）、內核入口、MbtilesSource 瓦片翻轉與元數據。 */
@RunWith(AndroidJUnit4::class)
class R34SmokeTest {

    private fun probeOnce(web: android.webkit.WebView, expr: String, awaitReady: Boolean): String? {
        val result = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        var tries = 0
        val runnable = object : Runnable {
            override fun run() {
                web.evaluateJavascript(expr) { v ->
                    val flat = v?.replace("\\\"", "\"") ?: ""
                    val ok = if (awaitReady) flat.contains("\"built\":") && !flat.contains("\"built\":-1")
                             else v != null
                    if (ok) { result.set(v); latch.countDown() }
                }
                if (++tries < 60 && latch.count > 0) handler.postDelayed(this, 500)
                else latch.countDown()
            }
        }
        handler.postDelayed(runnable, 500)
        latch.await(35, TimeUnit.SECONDS)
        return result.get()?.replace("\\\"", "\"")
    }

    @Test fun kernelExposesR34EntryPoints() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // probeOnce 內部阻塞等待，不可放進 onActivity（會卡死主線程，evaluate 回調無法投遞）
            val holder = arrayOfNulls<android.webkit.WebView>(1)
            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                holder[0] = field.get(activity) as android.webkit.WebView
            }
            val web = holder[0] ?: throw AssertionError("webView 未就緒")
            val expr = "JSON.stringify({" +
                "built:(typeof feats!=='undefined'?feats.filter(f=>f.fg).length:-1)," +
                "leftbar:!!document.getElementById('leftbar')," +
                "wms:!!document.getElementById('wmsbtn'),mbt:!!document.getElementById('mbtbtn')," +
                "mask:!!document.getElementById('wmsmask')," +
                "wmsfn:(typeof L!=='undefined'&&typeof L.tileLayer.wms==='function')," +
                "mbtf:(typeof window.__kmlensMbtiles==='function')," +
                "rot:(typeof map!=='undefined'&&typeof map.setBearing==='function')," +
                "reload:!!document.getElementById('reloadbtn')," +
                "shot:(typeof window.KmlensHost!=='undefined'&&typeof window.KmlensHost.exportSnapshot==='function')," +
                "rel:(typeof window.KmlensHost!=='undefined'&&typeof window.KmlensHost.reload==='function')})"
            val first = probeOnce(web, expr, awaitReady = true)
            // 打開 WMS 對話框驗證可見性切換
            val second = probeOnce(
                web,
                "document.getElementById('wmsbtn').click();JSON.stringify({hidden:document.getElementById('wmsmask').hidden})",
                awaitReady = false
            )
            val s = (first ?: "null") + " ||| " + (second ?: "null")
            assertTrue("R34 探針未就緒: $s", s.contains("\"leftbar\":true"))
            assertTrue(s.contains("\"wms\":true")); assertTrue(s.contains("\"mbt\":true"))
            assertTrue(s.contains("\"mask\":true")); assertTrue(s.contains("\"wmsfn\":true"))
            assertTrue(s.contains("\"mbtf\":true")); assertTrue(s.contains("\"rot\":true"))
            assertTrue("KmlensHost.exportSnapshot 缺失", s.contains("\"shot\":true"))
            assertTrue("KmlensHost.reload 缺失", s.contains("\"rel\":true"))
            assertTrue("WMS 對話框未打開", s.contains("\"hidden\":false"))
        }
    }

    @Test fun mbtilesSourceMetadataAndTileFlip() {
        val context = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        val f = File(context.cacheDir, "r34_test.mbtiles")
        f.delete()
        val db = SQLiteDatabase.openOrCreateDatabase(f, null)
        db.execSQL("CREATE TABLE metadata (name TEXT, value TEXT)")
        db.execSQL("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "format"); put("value", "png") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "bounds"); put("value", "-1,-1,1,1") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "minzoom"); put("value", "0") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "maxzoom"); put("value", "2") })
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0, 0, 0, 0)
        fun putTile(z: Int, x: Int, tmsY: Int) {
            db.insert("tiles", null, android.content.ContentValues().apply {
                put("zoom_level", z); put("tile_column", x); put("tile_row", tmsY); put("tile_data", png) })
        }
        putTile(2, 1, 2)   // TMS y=2 → XYZ y=1（2^2-1-2）
        putTile(2, 0, 0)   // TMS y=0 → XYZ y=3
        db.close()

        val src = MbtilesSource.open(context, Uri.parse("file://${f.absolutePath}"), "r34_test.mbtiles")
        assertEquals("png", src.ext)
        assertEquals(0, src.minZoom); assertEquals(2, src.maxZoom)
        assertNotNull(src.bounds); assertEquals(4, src.bounds!!.size)
        assertEquals(-1.0, src.bounds!![0], 1e-9)
        // XYZ → TMS 翻轉
        assertNotNull(src.tile(2, 1, 1))
        assertNotNull(src.tile(2, 0, 3))
        assertNull(src.tile(2, 1, 2))   // 未存的 XYZ 行
        assertEquals("image/png", MbtilesSource.sniffMime(png))
        assertNull(MbtilesSource.sniffMime(byteArrayOf(1, 2, 3)))
        src.close()
        f.delete()
    }

    @Test fun mbtilesVectorTilesRejected() {
        val context = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        val f = File(context.cacheDir, "r34_vec.mbtiles")
        f.delete()
        val db = SQLiteDatabase.openOrCreateDatabase(f, null)
        db.execSQL("CREATE TABLE metadata (name TEXT, value TEXT)")
        db.execSQL("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "format"); put("value", "pbf") })
        db.close()
        try {
            MbtilesSource.open(context, Uri.parse("file://${f.absolutePath}"), "r34_vec.mbtiles")
            org.junit.Assert.fail("矢量瓦片应被拒绝")
        } catch (e: java.io.IOException) {
            assertTrue(e.message!!.contains("矢量瓦片"))
        } finally {
            f.delete()
        }
    }

    /**
     * MBTiles 全鏈路：cache 構造瓦片包 → 反射 openMbtiles → 內核 __kmlensMbtiles 掛層 →
     * 從頁面 fetch 同源 /mbtiles/ 瓦片 URL 斷言 200（WebViewAssetLoader 攔截 + TMS 翻轉）。
     */
    @Test fun mbtilesFullChainThroughAssetLoader() {
        val context = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        // 構造 4×4 PNG 瓦片包：z2 共 16 塊全存（TMS 行序），bounds 覆蓋全球
        val f = File(context.cacheDir, "r34_chain.mbtiles")
        f.delete()
        val db = SQLiteDatabase.openOrCreateDatabase(f, null)
        db.execSQL("CREATE TABLE metadata (name TEXT, value TEXT)")
        db.execSQL("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "format"); put("value", "png") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "bounds"); put("value", "-180,-85,180,85") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "minzoom"); put("value", "2") })
        db.insert("metadata", null, android.content.ContentValues().apply {
            put("name", "maxzoom"); put("value", "2") })
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0)
        for (x in 0 until 4) for (y in 0 until 4) {
            db.insert("tiles", null, android.content.ContentValues().apply {
                put("zoom_level", 2); put("tile_column", x); put("tile_row", y); put("tile_data", png) })
        }
        db.close()

        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            val holder = arrayOfNulls<android.webkit.WebView>(1)
            val activityRef = arrayOfNulls<MainActivity>(1)
            scenario.onActivity { activity ->
                activityRef[0] = activity
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                holder[0] = field.get(activity) as android.webkit.WebView
            }
            val web = holder[0] ?: throw AssertionError("webView 未就緒")
            // 反射調 openMbtiles(uri, name)（private，繞過 SAF 選擇器）
            val m = MainActivity::class.java.getDeclaredMethod("openMbtiles", Uri::class.java, String::class.java)
            m.isAccessible = true
            val invokeErr = AtomicReference<String?>(null)
            scenario.onActivity { activity ->
                try {
                    m.invoke(activity, Uri.parse("file://${f.absolutePath}"), "r34_chain.mbtiles")
                } catch (e: Throwable) {
                    invokeErr.set(e.toString() + (e.cause?.let { " / cause: $it" } ?: ""))
                }
            }
            assertEquals("openMbtiles 反射調用失敗", null, invokeErr.get())
            val handler = android.os.Handler(android.os.Looper.getMainLooper())
            val result = AtomicReference<String?>(null)
            val latch = CountDownLatch(1)
            var tries = 0
            val probe = object : Runnable {
                override fun run() {
                    // 關鍵：本機 WebView 的 evaluateJavascript 不等待 Promise（Promise 序列化為 "{}"）。
                    // 改為 JS 側後台 fetch 寫全局變量，Kotlin 輪詢該變量。
                    web.evaluateJavascript(
                        "(function(){ if (typeof map==='undefined') return JSON.stringify({waiting:1});" +
                            " if (!window.__r34p){ window.__r34p='pending';" +
                            " fetch('https://appassets.androidplatform.net/mbtiles/2/1/1.png')" +
                            " .then(function(r){ return r.arrayBuffer().then(function(b){" +
                            " window.__r34p=JSON.stringify({status:r.status,bytes:b.byteLength," +
                            " fed:!!window.__kmlensHostFed,mbt:(typeof window.__kmlensMbtiles)," +
                            " called:window.__kmlensMbtilesCalled||0," +
                            " layers:Object.keys(map._layers).map(function(k){var l=map._layers[k];return (l.constructor&&l.constructor.name||'?')+':'+String(l._url||l._wmsUrl||'');})," +
                            " err:(document.getElementById('err')||{}).textContent||null," +
                            " st:(document.getElementById('status')||{}).textContent||null}); }); })" +
                            " .catch(function(e){ window.__r34p=JSON.stringify({err:String(e)}); }); }" +
                            " return JSON.stringify({probe:window.__r34p}); })()"
                    ) { v ->
                        val flat = v?.replace("\\\"", "\"") ?: ""
                        if (flat.contains("waiting") || flat.contains("\"pending\"")) {
                            if (++tries < 40) handler.postDelayed(this, 500)
                            else { result.set(v); latch.countDown() }
                        } else {
                            result.set(v); latch.countDown()
                        }
                    }
                }
            }
            handler.postDelayed(probe, 800)
            latch.await(30, TimeUnit.SECONDS)
            // 兩層 JSON 編碼（evaluateJavascript → probe JSON → __r34p JSON），需雙重去轉義
            val raw = result.get()?.replace("\\\\\"", "\"")?.replace("\\\"", "\"") ?: "null"
            // 壳层状态诊断：pageReady / pendingJs 队列 / mbtSource
            var shell = ""
            try {
                val act = activityRef[0]!!
                val prF = MainActivity::class.java.getDeclaredField("pageReady"); prF.isAccessible = true
                val pjF = MainActivity::class.java.getDeclaredField("pendingJs"); pjF.isAccessible = true
                val msF = MainActivity::class.java.getDeclaredField("mbtSource"); msF.isAccessible = true
                shell = " pageReady=" + prF.get(act) + " pendingJs=" + (pjF.get(act) as List<*>).size +
                    " mbtSource=" + (msF.get(act) != null)
            } catch (e: Throwable) { shell = " shell-diag-err:" + e }
            assertTrue("MBTiles 鏈路探針未就緒: $raw |$shell", raw.contains("\"status\":200"))
            assertTrue("瓦片字節不對（應為 12 字節 PNG 頭）: $raw", raw.contains("\"bytes\":12"))
            assertTrue("內核未掛 MBTiles 圖層: $raw", raw.contains("mbtiles/{z}"))
            f.delete()
        }
    }
}
