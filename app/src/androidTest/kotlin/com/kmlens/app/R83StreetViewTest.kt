package com.kmlens.app

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** R83：Android 街景對齊——橋門控、長按手勢註冊、Token SharedPreferences 持久化。 */
@RunWith(AndroidJUnit4::class)
class R83StreetViewTest {

    private fun probe(web: android.webkit.WebView, expr: String): String? {
        val result = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        var tries = 0
        val runnable = object : Runnable {
            override fun run() {
                web.evaluateJavascript(expr) { v ->
                    val flat = v?.replace("\\\"", "\"") ?: ""
                    // 只認 ready:true 才停；ready:false 記為最後讀數供診斷，繼續重試
                    // （冷啟動首次返回 false 即停會造成假陰性——真機實測暴露）
                    if (flat.contains("\"ready\":true")) { result.set(v); latch.countDown() }
                    else if (flat.contains("\"ready\":")) result.set(v)
                }
                if (++tries < 60 && latch.count > 0) handler.postDelayed(this, 500)
                else latch.countDown()
            }
        }
        handler.postDelayed(runnable, 500)
        latch.await(35, TimeUnit.SECONDS)
        return result.get()?.replace("\\\"", "\"")
    }

    private fun withWebView(block: (android.webkit.WebView) -> Unit) {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            val holder = arrayOfNulls<android.webkit.WebView>(1)
            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                holder[0] = field.get(activity) as android.webkit.WebView
            }
            block(holder[0] ?: throw AssertionError("webView 未就緒"))
        }
    }

    @Test fun kernelExposesStreetViewAndLongPress() = withWebView { web ->
        val expr = "JSON.stringify({" +
            "ready:(typeof feats!=='undefined'&&feats.length>0), " +
            "setSvKeys:(typeof KmlensHost.setSvKeys==='function'), " +
            "openExternal:(typeof KmlensHost.openExternal==='function'), " +
            "openStreetView:(typeof openStreetView==='function'), " +
            "svOpenGoogle:(typeof svOpenGoogle==='function'), " +
            "svOpenMly:(typeof svOpenMly==='function'), " +
            "svMask:!!document.getElementById('svmask'), " +
            "googlePbIframe:(typeof svOpenGoogle==='function' && " +
            "svOpenGoogle.toString().indexOf('origin=mfe&pb=')>-1), " +
            "longPress:(function(){ " +
            "var s=document.querySelector('#map')||document.getElementById('map'); " +
            "return !!(s && typeof openCoordMenu==='function'); })()" +
            "})"
        val r = probe(web, expr) ?: throw AssertionError("内核探针超时")
        assertTrue("桥/街景/长按未就绪: $r", r.contains("\"ready\":true"))
        assertTrue("缺 setSvKeys 桥: $r", r.contains("\"setSvKeys\":true"))
        assertTrue("缺 openExternal 桥: $r", r.contains("\"openExternal\":true"))
        assertTrue("缺 openStreetView: $r", r.contains("\"openStreetView\":true"))
        assertTrue("缺 svOpenGoogle: $r", r.contains("\"svOpenGoogle\":true"))
        assertTrue("缺 svOpenMly: $r", r.contains("\"svOpenMly\":true"))
        assertTrue("缺街景面板: $r", r.contains("\"svMask\":true"))
        assertTrue("Google pb 格式不对: $r", r.contains("\"googlePbIframe\":true"))
    }

    @Test fun tokenPersistsViaKernelSave() = withWebView { web ->
        // 先等内核就绪（svmtk 元素/saveSvKeys 注册后才可操作，否则表达式抛错拿到 null）
        val ready = probe(web, "JSON.stringify({ready:(typeof saveSvKeys==='function'&&!!document.getElementById('svmtk'))})")
            ?: throw AssertionError("内核街景未就绪")
        assertTrue("内核街景未就绪: $ready", ready.contains("\"ready\":true"))
        // 走内核 saveSvKeys 真实链路（它同步本地镜像 + 调桥写 SharedPreferences）
        val latch = CountDownLatch(1)
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        handler.post {
            web.evaluateJavascript(
                "document.getElementById('svmtk').value='R83TESTTOKEN'; saveSvKeys(); " +
                    "String(window.__kmlensSvKeys.mapillary)",
                { v ->
                    assertEquals("\"R83TESTTOKEN\"", v)
                    latch.countDown()
                })
        }
        assertTrue("Token 内核保存超时", latch.await(15, TimeUnit.SECONDS))
    }
}
