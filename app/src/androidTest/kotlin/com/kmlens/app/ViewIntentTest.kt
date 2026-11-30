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
    private fun openAndProbe(intent: Intent, expectSuffix: String? = null, expectErr: Boolean = false): Quad {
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
                                "zerr:(window.__zipErr||'')," +
                                "recents:(window.KmlensHost?KmlensHost.getRecents():null)})",
                            { value ->
                                // 还原 evaluateJavascript 的外层 JSON 编码（内层 recents 仍保留转义）
                                val text = value?.trim('"')?.replace("\\\"", "\"")
                                ds.set(Regex("\"ds\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "—")
                                feats.set(Regex("\"feats\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "")
                                err.set(Regex("\"err\":\"([^\"]*)\"").find(text ?: "")?.groupValues?.get(1) ?: "")
                                full.set(text ?: "")
                                if ((expectSuffix != null && ds.get()!!.endsWith(expectSuffix)) ||
                                    (expectErr && err.get()!!.isNotEmpty()) ||
                                    (expectSuffix == null && !expectErr && feats.get()!!.isNotEmpty())
                                ) latch.countDown()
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
            val q = openAndProbe(intent, expectSuffix = ".kml")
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
            val (ds, feats, _, _) = openAndProbe(intent, expectSuffix = ".kmz")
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
            val (_, _, err, _) = openAndProbe(intent, expectErr = true)
            assertTrue("白名单拒绝提示未出现: err=$err", err.contains("不支持的文件类型"))
        } finally {
            cleanup(uri)
        }
    }

    // ============ R6：GeoJSON / GeoPackage / zip shapefile ============

    @Test fun opensGeoJsonViaViewIntent() {
        val geojson = """
            {"type":"FeatureCollection","name":"R6 测试",
             "features":[
               {"type":"Feature","properties":{"name":"GeoJson点A","layer":"标记"},
                "geometry":{"type":"Point","coordinates":[113.7544,23.0207]}},
               {"type":"Feature","properties":{"name":"GeoJson点B","layer":"标记"},
                "geometry":{"type":"Point","coordinates":[113.3245,23.1066]}}
             ]}
        """.trimIndent()
        val name = "r6smoke-${System.currentTimeMillis()}.geojson"
        val uri = insertToMediaStore(name, "application/geo+json",
            geojson.toByteArray(Charsets.UTF_8))
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/geo+json")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val (ds, feats, _, _) = openAndProbe(intent, expectSuffix = ".geojson")
            assertTrue("GeoJSON 文件名不符: $ds", ds.endsWith(".geojson"))
            assertTrue("GeoJSON 要素未渲染: $feats",
                feats.contains("GeoJson点A") && feats.contains("GeoJson点B"))
        } finally {
            cleanup(uri)
        }
    }

    private fun gpkgBytes(): ByteArray {
        val f = java.io.File(context.cacheDir, "r6test.gpkg")
        val db = android.database.sqlite.SQLiteDatabase.openOrCreateDatabase(f, null)
        db.execSQL("CREATE TABLE gpkg_contents (table_name TEXT, data_type TEXT, identifier TEXT," +
            "description TEXT, last_change TEXT, min_x REAL, min_y REAL, max_x REAL, max_y REAL, srs_id INTEGER)")
        db.execSQL("CREATE TABLE gpkg_geometry_columns (table_name TEXT, column_name TEXT," +
            "geometry_type_name TEXT, srs_id INTEGER, z TINYINT, m TINYINT)")
        db.execSQL("CREATE TABLE pts (fid INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, geom BLOB)")
        db.execSQL("INSERT INTO gpkg_contents VALUES ('pts','features','pts','', '2026-01-01'," +
            "113.0,22.0,114.0,24.0,4326)")
        db.execSQL("INSERT INTO gpkg_geometry_columns VALUES ('pts','geom','Point',4326,0,0)")
        // GPKG point blob：GP 头 + 4 double envelope + WKB point（全小端）
        fun blob(x: Double, y: Double): ByteArray {
            val b = java.nio.ByteBuffer.allocate(8 + 32 + 21).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            b.put('G'.code.toByte()); b.put('P'.code.toByte()); b.put(0); b.put(0x01)
            b.putInt(4326)
            b.putDouble(x); b.putDouble(y); b.putDouble(x); b.putDouble(y) // envelope
            b.put(0x01.toByte()); b.putInt(1); b.putDouble(x); b.putDouble(y) // WKB point LE
            return b.array()
        }
        val st = db.compileStatement("INSERT INTO pts (name, geom) VALUES (?, ?)")
        st.bindString(1, "GPKG点A"); st.bindBlob(2, blob(113.7544, 23.0207)); st.executeInsert()
        st.bindString(1, "GPKG点B"); st.bindBlob(2, blob(113.3245, 23.1066)); st.executeInsert()
        db.close()
        return f.readBytes().also { f.delete() }
    }

    @Test fun opensGpkgViaViewIntent() {
        val name = "r6smoke-${System.currentTimeMillis()}.gpkg"
        val uri = insertToMediaStore(name, "application/geopackage+sqlite", gpkgBytes())
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/geopackage+sqlite")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val (ds, feats, _, _) = openAndProbe(intent, expectSuffix = ".gpkg")
            assertTrue("GPKG 文件名不符: $ds", ds.endsWith(".gpkg"))
            assertTrue("GPKG 要素未渲染: $feats",
                feats.contains("GPKG点A") && feats.contains("GPKG点B"))
        } finally {
            cleanup(uri)
        }
    }

    private fun zipBytesOf(vararg entries: Pair<String, ByteArray>): ByteArray {
        val bos = ByteArrayOutputStream()
        ZipOutputStream(bos).use { zos ->
            entries.forEach { (n, b) ->
                // STORED + 显式 size/crc：Java 默认 DEFLATED 走 data descriptor（本地头无尺寸），
                // shpjs 内置 zip 读取器不兼容该形态
                val e = ZipEntry(n).apply {
                    method = ZipEntry.STORED
                    size = b.size.toLong(); compressedSize = b.size.toLong()
                    crc = java.util.zip.CRC32().apply { update(b) }.value
                }
                zos.putNextEntry(e); zos.write(b); zos.closeEntry()
            }
        }
        return bos.toByteArray()
    }

    /** 最小 Point .shp：100 字节头 + 1 条记录（shapefile 整数除长度字段外均为小端）。 */
    private fun minimalPointShp(points: List<Pair<Double, Double>>): ByteArray {
        val header = java.nio.ByteBuffer.allocate(100)
        header.position(24)
        header.putInt((100 + points.size * 28) / 2)          // 文件长度（word，大端）
        header.order(java.nio.ByteOrder.LITTLE_ENDIAN)
        header.putInt(1000)                                   // 版本
        header.putInt(1)                                      // shape type = Point
        header.putDouble(points.minOf { it.first }); header.putDouble(points.minOf { it.second })
        header.putDouble(points.maxOf { it.first }); header.putDouble(points.maxOf { it.second })
        header.position(68); header.put(ByteArray(32))
        val body = java.nio.ByteBuffer.allocate(points.size * 28)
        points.forEachIndexed { i, (x, y) ->
            body.putInt(i + 1)                                // 记录号（大端）
            body.putInt(10)                                   // 内容长度 word（大端）
            body.order(java.nio.ByteOrder.LITTLE_ENDIAN)
            body.putInt(1); body.putDouble(x); body.putDouble(y)
            body.order(java.nio.ByteOrder.BIG_ENDIAN)
        }
        return header.array() + body.array()
    }

    @Test fun opensShapefileZipViaViewIntent() {
        val shp = minimalPointShp(listOf(113.7544 to 23.0207, 113.3245 to 23.1066))
        val zip = zipBytesOf("pts.shp" to shp)
        val name = "r6smoke-${System.currentTimeMillis()}.zip"
        val uri = insertToMediaStore(name, "application/octet-stream", zip)
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setDataAndType(uri, "application/octet-stream")
                .setClassName(context, "com.kmlens.app.MainActivity")
            val (ds, feats, err, full) = openAndProbe(intent, expectSuffix = ".zip")
            val zerr = Regex("\"zerr\":\"([^\"]*)\"").find(full)?.groupValues?.get(1) ?: ""
            assertTrue("zip 文件名不符: $ds, err=$err, zerr=$zerr, feats=$feats", ds.endsWith(".zip"))
            assertTrue("shapefile 要素未渲染: $feats", feats.isNotEmpty())
        } finally {
            cleanup(uri)
        }
    }
}
