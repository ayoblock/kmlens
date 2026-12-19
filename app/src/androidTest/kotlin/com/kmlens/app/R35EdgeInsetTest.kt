package com.kmlens.app

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * R35/R36：edge-to-edge——頂部元素整體避讓狀態欄（html.kmlens-edge）且圖標原位；
 * R36 修訂：側欄不再延伸進狀態欄（top:0 + 標頭 padding 拉伸改為整體 top 補償），
 *          #attr 版權行獨佔 #bar 最底一行居左（Android 特改）。
 *
 * 斷言鏈（探針輪詢內核就緒後取數；probe 不可放進 onActivity——會卡死主線程致
 * evaluateJavascript 回調無法投遞，同 R34 教訓）：
 *  1. html 具 kmlens-edge 類、--kmlens-top/--kmlens-bottom 為宿主推送的 CSS px 值（>0，真機狀態欄可見）
 *  2. 側欄 top ≈ topInset + 12（整體避讓，標頭 padding 恢復默認 10px——R36 撤銷 R35 的拉伸）
 *  3. 📌 sidepin 相對側欄頂 ≈ 11（1px 邊框 + 10px 標頭 padding，原位）
 *  4. zoombox / bmwrap 屏幕 y ≈ topInset + 12（浮層原位）
 *  5. shotbox 底邊 ≈ viewport 高 - bottomInset - 12（body padding-bottom 避讓導航條後自動原位）
 *  6. #attr 版權精簡「底圖 © Esri」右下內聯（R38 撤銷 R36 獨佔行）
 */
@RunWith(AndroidJUnit4::class)
class R35EdgeInsetTest {

    @Test fun sidebarReachesStatusBarAndIconsStayPut() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            // onActivity 僅取引用與宿主側 insets（CSS px，與 pushJs 同一換算），不做阻塞等待
            val holder = arrayOfNulls<android.webkit.WebView>(1)
            val insetsBox = arrayOfNulls<Pair<Int, Int>>(1) // (topCss, bottomCss)
            scenario.onActivity { activity ->
                val wv = MainActivity::class.java.getDeclaredField("webView").apply {
                    isAccessible = true
                }.get(activity) as android.webkit.WebView
                holder[0] = wv
                val insets = androidx.core.view.ViewCompat.getRootWindowInsets(wv)!!
                val bars = insets.getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars())
                val density = activity.resources.displayMetrics.density
                insetsBox[0] = Pair(
                    (bars.top / density).toInt(),
                    (bars.bottom / density).toInt()
                )
            }
            val web = holder[0] ?: throw AssertionError("webView 未就緒")
            val (topCss, bottomCss) = insetsBox[0]!!

            val expr = "(function(){if(!document.getElementById('sidepin')||" +
                "typeof window.__kmlensSetInset!=='function')return JSON.stringify({waiting:1});" +
                "var d=document.documentElement;" +
                "var pin=document.getElementById('sidepin').getBoundingClientRect();" +
                "var side=document.getElementById('side').getBoundingClientRect();" +
                "var hd=document.querySelector('.sidehd');" +
                "var zb=document.getElementById('zoombox').getBoundingClientRect();" +
                "var sb=document.getElementById('shotbox').getBoundingClientRect();" +
                "var lb=document.getElementById('leftbar').getBoundingClientRect();" +
                "var bw=document.getElementById('bmwrap').getBoundingClientRect();" +
                "var bar=document.getElementById('bar').getBoundingClientRect();" +
                "var at=document.getElementById('attr').getBoundingClientRect();" +
                "return JSON.stringify({cls:d.classList.contains('kmlens-edge')," +
                "topVar:parseFloat(getComputedStyle(d).getPropertyValue('--kmlens-top'))," +
                "botVar:parseFloat(getComputedStyle(d).getPropertyValue('--kmlens-bottom'))," +
                "sideTop:side.top,pinTop:pin.top," +
                "hdPad:parseFloat(getComputedStyle(hd).paddingTop)," +
                "zbTop:zb.top,lbTop:lb.top,bwTop:bw.top,sbBottom:sb.bottom," +
                "barTop:bar.top,barLeft:bar.left,barRight:bar.right," +
                "atTop:at.top,atLeft:at.left,atRight:at.right," +
                "atText:document.getElementById('attr').textContent," +
                "mainBottom:document.getElementById('main').getBoundingClientRect().bottom," +
                "barBottom:document.getElementById('bar').getBoundingClientRect().bottom," +
                "vh:d.clientHeight});})()"

            val result = AtomicReference<String?>(null)
            val latch = CountDownLatch(1)
            val handler = android.os.Handler(android.os.Looper.getMainLooper())
            var tries = 0
            val runnable = object : Runnable {
                override fun run() {
                    web.evaluateJavascript(expr) { v ->
                        val flat = v?.replace("\\\"", "\"") ?: ""
                        // 就緒條件：守衛通過（waiting 繼續輪詢；cls false 也落地，斷言透出診斷）
                        if (flat.contains("\"cls\":")) { result.set(v); latch.countDown() }
                    }
                    if (++tries < 60 && latch.count > 0) handler.postDelayed(this, 500)
                    else latch.countDown()
                }
            }
            handler.postDelayed(runnable, 500)
            latch.await(35, TimeUnit.SECONDS)

            val raw = result.get()?.replace("\\\"", "\"") ?: "null"
            val json = org.json.JSONObject(
                raw.trim().removePrefix("\"").removeSuffix("\"")
            )
            val msg = "topCss=$topCss bottomCss=$bottomCss raw=$raw"
            assertTrue("kmlens-edge 未啟用: $msg", json.getBoolean("cls"))
            assertTrue("topVar 應等於宿主推送值: $msg",
                Math.abs(json.getDouble("topVar") - topCss) < 1.0)
            assertTrue("botVar 應等於宿主推送值: $msg",
                Math.abs(json.getDouble("botVar") - bottomCss) < 1.0)
            // R36：側欄整體避讓——top = topInset + 12（不再延伸進狀態欄）
            assertTrue("側欄未避讓狀態欄（top 應為 topInset+12）: $msg",
                Math.abs(json.getDouble("sideTop") - (topCss + 12)) < 4.0)
            // R36：標頭 padding 恢復默認 10px（R35 的 22px+top 拉伸已撤銷）
            assertTrue("側欄標頭 padding 未恢復默認: $msg",
                Math.abs(json.getDouble("hdPad") - 10.0) < 3.0)
            // 📌 原位：相對側欄頂 ≈ 11（1px 邊框 + 10px 標頭 padding）
            val pinOffset = json.getDouble("pinTop") - json.getDouble("sideTop")
            assertTrue("sidepin 未原位: $msg", Math.abs(pinOffset - 11.0) < 6.0)
            // zoombox 原位：topInset + 12
            assertTrue("zoombox 未原位: $msg",
                Math.abs(json.getDouble("zbTop") - (topCss + 12)) < 4.0)
            // bmwrap（底圖切換器，左上浮層）原位：topInset + 12
            assertTrue("bmwrap 未原位: $msg",
                Math.abs(json.getDouble("bwTop") - (topCss + 12)) < 4.0)
            // 底部避讓：#bar（工具條，body 流內最底元素）底邊 = vh - bottomInset
            assertTrue("#bar 底邊未避讓導航條: $msg",
                Math.abs(json.getDouble("barBottom") -
                    (json.getDouble("vh") - json.getDouble("botVar"))) < 2.0)
            // shotbox 原位：相對 #main 底邊 12px（其上方有 #panel 時間軸條，不能拿 vh 直算）
            assertTrue("shotbox 未原位: $msg",
                Math.abs(json.getDouble("sbBottom") -
                    (json.getDouble("mainBottom") - 12)) < 4.0)
            // 左列圖標居中補償生效（精確值受 #panel 高度影響，斷言下界）
            assertTrue("leftbar 居中補償未生效: $msg",
                json.getDouble("lbTop") >= topCss * 0.4)
            // R38：#attr 版權精簡為「底圖 © Esri」（文本契約不變）
            assertTrue("#attr 文本未精簡: $msg",
                json.getString("atText") == "底圖 © Esri")
            // R93：#attr 改底部獨立單行條（用戶拍板）——左對齊貼左緣、佔滿整行（原 R38 右下內聯契約廢止）
            assertTrue("#attr 未貼左（左緣應小於 #bar 寬度 5%）: $msg",
                json.getDouble("atLeft") < json.getDouble("barLeft") +
                    (json.getDouble("barRight") - json.getDouble("barLeft")) * 0.05)
            assertTrue("#attr 不在 #bar 內底部獨立行: $msg",
                json.getDouble("atTop") > json.getDouble("barTop"))
        }
    }
}
