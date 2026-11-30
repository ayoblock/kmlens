package com.kmlens.app

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** 仪器冒烟：WebView 壳加载本地资产内核，Leaflet 就绪且内置示例已挂载。 */
@RunWith(AndroidJUnit4::class)
class SmokeTest {

    @Test fun webViewShellLoadsKernel() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            val result = AtomicReference<String?>(null)
            val latch = CountDownLatch(1)

            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                val web = field.get(activity) as android.webkit.WebView
                val handler = android.os.Handler(android.os.Looper.getMainLooper())
                var tries = 0
                val probe = object : Runnable {
                    override fun run() {
                        web.evaluateJavascript(
                            "JSON.stringify({href:location.href,L:(typeof L),turf:(typeof turf)," +
                                "built:(typeof feats!=='undefined'?feats.filter(f=>f.fg).length:-1)," +
                                "ready:document.readyState," +
                                "map:!!document.querySelector('.leaflet-container')," +
                                "ds:(document.getElementById('dsname')||{}).textContent||null," +
                                "err:(document.getElementById('err')||{}).textContent||null," +
                                "picker:(document.getElementById('picker')||{}).style.display||'none'," +
                                "log:(document.getElementById('pklog')||{}).textContent||null," +
                                "status:(document.getElementById('count')||{}).textContent||null," +
                                "feats:(typeof feats!=='undefined'?feats.map(f=>f.name+'['+f.kind+']'+f.tb+'-'+f.te+(f.shown?'*':'')).join(';'):null)})",
                            { value ->
                                result.set(value)
                                if (value != null &&
                                    value.replace("\\\"", "\"").contains("\"built\":5")) latch.countDown()
                            }
                        )
                        if (++tries < 60 && latch.count > 0) {
                            handler.postDelayed(this, 500)
                        } else {
                            latch.countDown()
                        }
                    }
                }
                handler.postDelayed(probe, 500)
            }

            assertTrue("内核 30 秒内未就绪，最后状态: ${result.get()}", latch.await(35, TimeUnit.SECONDS))
            // evaluateJavascript 对返回值二次 JSON 编码，先还原引号
            val raw = result.get()!!.trim('"').replace("\\\"", "\"")
            println("SMOKE-DIAG: $raw")
            assertTrue("诊断: $raw", raw.contains("\"L\":\"object\""))
            assertTrue("turf 未加载（回放不可用），诊断: $raw", raw.contains("\"turf\":\"object\""))
            assertTrue("懒渲染未生效（示例要素应初始构建）: $raw", raw.contains("\"built\":5"))
            assertTrue("诊断: $raw", raw.contains("\"map\":true"))
            assertTrue("内置示例 5 要素未挂载，诊断: $raw",
                raw.contains("深圳展览馆") && raw.contains("东莞国贸") && raw.contains("广州塔") &&
                raw.contains("示例路线") && raw.contains("深圳福田行政区域"))
            assertTrue("诊断: $raw", !raw.contains("\"picker\":\"flex\""))
        }
    }
}
