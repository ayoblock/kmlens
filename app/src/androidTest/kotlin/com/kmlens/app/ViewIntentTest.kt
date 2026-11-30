package com.kmlens.app

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * R2 全链路冒烟：MediaStore 插入样例 → ACTION_VIEW intent 拉起 Kmlens → 断言渲染与最近文件。
 */
@RunWith(AndroidJUnit4::class)
class ViewIntentTest {

    private val context: Context get() = ApplicationProvider.getApplicationContext()
    private val sampleKml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2">
          <Document><name>R2 测试数据</name>
            <Placemark><name>测试点A</name>
              <Point><coordinates>113.7544,23.0207,0</coordinates></Point>
            </Placemark>
            <Placemark><name>测试点B</name>
              <Point><coordinates>113.3245,23.1066,0</coordinates></Point>
            </Placemark>
          </Document>
        </kml>
    """.trimIndent().trim()

    private fun kmzOf(kml: String): ByteArray {
        val bos = ByteArrayOutputStream()
        ZipOutputStream(bos).use { zos ->
            zos.putNextEntry(ZipEntry("doc.kml"))
            zos.write(kml.toByteArray(Charsets.UTF_8))
            zos.closeEntry()
        }
        return bos.toByteArray()
    }

    private fun insertToMediaStore(name: String, mime: String, bytes: ByteArray): Uri {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
        }
        val uri = context.contentResolver.insert(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI, values
        ) ?: throw IllegalStateException("MediaStore 插入失败")
        context.contentResolver.openOutputStream(uri)!!.use { it.write(bytes) }
        return uri
    }

    private fun cleanup(uri: Uri) {
        runCatching { context.contentResolver.delete(uri, null, null) }
    }

    /** 拉起 VIEW intent 并轮询内核状态，返回 (ds, feats 概要, err, 全量诊断文本)。 */
    private fun openAndProbe(intent: Intent): Quad {
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val ds = AtomicReference("—")
        val feats = AtomicReference("")
        val err = AtomicReference("")
        val full = AtomicReference("")
        val latch = CountDownLatch(1)

        ActivityScenario.launch<MainActivity>(intent).use { scenario ->
            scenario.onActivity { activity ->
                val field = MainActivity::class.java.getDeclaredField("webView")
                field.isAccessible = true
                val web = field.get(activity) as android.webkit.WebView
                val handler = Handler(Looper.getMainLooper())
                var tries = 0
                val probe = object : Runnable {
                    override fun run() {
                        web.evaluateJavascript(
                            "JSON.stringify({ds:(document.getElementById('dsname')||{}).textContent," +
                                "feats:(typeof feats!=='undefined'?feats.map(f=>f.name).join(';'):null)," +
                                "err:(document.getElementById('err')||{}).textContent," +
                                "errShown:(document.getElementById('err')||{}).style.display," +
                                "recents:(window.KmlensHost?KmlensHost.getRecents():null)})",
                            { value ->
                                // 还原 evaluateJavascript 的外层 JSON 编码（内层 recents 仍保留转义）
                                val text = value?.trim('"')?.replace("\\\"", "\"")
                                ds.set(Regex("\"ds\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "—")
                                feats.set(Regex("\"feats\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "")
                                err.set(Regex("\"err\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "")
                                full.set(text ?: "")
                                if (feats.get()!!.isNotEmpty()) latch.countDown()
                            }
                        )
                        if (++tries < 60 && latch.count > 0) handler.postDelayed(this, 500)
                        else latch.countDown()
                    }
                }
                handler.postDelayed(probe, 500)
            }
            assertTrue("30 秒内未完成渲染", latch.await(35, TimeUnit.SECONDS))
        }
        return Quad(ds.get()!!, feats.get()!!, err.get()!!, full.get()!!)
    }

    data class Quad(val ds: String, val feats: String, val err: String, val full: String)

    @Test fun opensKmlViaViewIntent() {
        val name = "r2smoke-${System.currentTimeMillis()}.kml"
        val uri = insertToMediaStore(name, "application/vnd.google-earth.kml+xml",
            sampleKml.toByteArray(Charsets.UTF_8))
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/vnd.google-earth.kml+xml")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val q = openAndProbe(intent)
            assertTrue("文件名不符: ${q.ds}", q.ds.endsWith(".kml"))
            assertTrue("要素未渲染: ${q.feats}", q.feats.contains("测试点A") && q.feats.contains("测试点B"))
            assertTrue("最近文件未记录: ${q.full}", q.full.contains(name))
        } finally {
            cleanup(uri)
        }
    }

    @Test fun opensKmzViaViewIntent() {
        val name = "r2smoke-${System.currentTimeMillis()}.kmz"
        val uri = insertToMediaStore(name, "application/vnd.google-earth.kmz", kmzOf(sampleKml))
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/vnd.google-earth.kmz")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val (ds, feats, _, _) = openAndProbe(intent)
            assertTrue("KMZ 文件名不符: $ds", ds.endsWith(".kmz"))
            assertTrue("KMZ 要素未渲染: $feats", feats.contains("测试点A") && feats.contains("测试点B"))
        } finally {
            cleanup(uri)
        }
    }

    @Test fun rejectsNonWhitelistedFile() {
        val name = "r2bad-${System.currentTimeMillis()}.exe"
        val uri = insertToMediaStore(name, "application/octet-stream", byteArrayOf(1, 2, 3))
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/octet-stream")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val (_, _, err, _) = openAndProbe(intent)
            assertTrue("白名单拒绝提示未出现: err=$err", err.contains("不支持的文件类型"))
        } finally {
            cleanup(uri)
        }
    }
}
