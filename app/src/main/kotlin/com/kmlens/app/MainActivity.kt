package com.kmlens.app

import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.lifecycleScope
import androidx.webkit.WebViewAssetLoader
import com.kmlens.domain.CsvConverter
import com.kmlens.domain.DisplayNameWhitelist
import com.kmlens.domain.EsriJsonConverter
import com.kmlens.domain.GeoJsonSeq
import com.kmlens.domain.GpxConverter
import com.kmlens.domain.KmzExtractor
import com.kmlens.domain.RecentsListCodec
import com.kmlens.domain.RecentEntry
import com.kmlens.domain.ShpSidecar
import com.kmlens.domain.ShpZipExtractor
import com.kmlens.domain.TextCodec
import com.kmlens.domain.TopoJsonConverter
import com.kmlens.domain.WktParser
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "Kmlens"
        private const val PREFS = "kmlens"
        private const val KEY_RECENTS = "recents"
        private const val KEY_TREE = "work_tree"
        /** R83：街景 Mapillary Token（Android 对桌面街景对齐；SharedPreferences 跨重启持久化） */
        private const val KEY_SV_KEYS = "sv_keys"
        private val SAF_MIMES = arrayOf(
            "application/vnd.google-earth.kml+xml",
            "application/vnd.google-earth.kmz",
            "application/geo+json",
            "application/geopackage+sqlite",
            "text/xml",
            "application/gpx+xml",
            "text/csv",
            "*/*"
        )
    }

    private lateinit var webView: WebView
    private val jsonQuote get() = { s: String -> JSONObject.quote(s) }
    private val prefs by lazy { getSharedPreferences(PREFS, MODE_PRIVATE) }
    private val pendingJs = mutableListOf<String>()
    @Volatile private var pageReady = false
    /** R34：当前文件（🔄 重载经 SAF URI 重读）；MBTiles 瓦片源（WebView 后台线程并发读取） */
    @Volatile private var curUri: Uri? = null
    @Volatile private var mbtSource: MbtilesSource? = null

    /** SAF OpenDocument（实现文档 §2）：EXTRA_INITIAL_URI 由系统记忆，MIME 过滤 + 代码白名单兜底 */
    private val openDocument =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) {
                try {
                    contentResolver.takePersistableUriPermission(
                        uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                    )
                } catch (e: SecurityException) {
                    Log.w(TAG, "takePersistableUriPermission 失败: $e")
                }
                openByUri(uri, persistRecents = true)
            } else {
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
            }
        }

    // ============ R9：shapefile 散檔案 sidecar 流程（D14-5 三层降级）============

    /** 待組裝的 .shp（等待 sidecar 配對） */
    private var pendingShpUri: Uri? = null
    private var pendingShpName: String? = null

    /** 降级③：一次多選 .shp/.shx/.dbf/.prj/.cpg，按前綴分組 */
    private val openMultiple =
        registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
            if (uris.isNullOrEmpty()) {
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
                return@registerForActivityResult
            }
            lifecycleScope.launch {
                try {
                    val grouped = withContext(Dispatchers.IO) {
                        ShapefileSidecars.groupSelections(contentResolver, uris)
                    }
                    if (grouped == null) {
                        toast("多選中未找到 .shp 檔案")
                        pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
                        return@launch
                    }
                    val (shpUri, sidecars) = grouped
                    val name = ShapefileSidecars.queryName(contentResolver, shpUri) ?: "shapefile"
                    deliverShapefile(name, shpUri, sidecars)
                } catch (e: Exception) {
                    Log.e(TAG, "多選 shapefile 失敗", e)
                    toast("無法開啟 shapefile：${e.message}")
                    pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
                }
            }
        }

    /** 降级②：綁定工作資料夾（tree 授權），綁定後回到降级① */
    private val openTree =
        registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { treeUri ->
            if (treeUri == null) {
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
                return@registerForActivityResult
            }
            try {
                contentResolver.takePersistableUriPermission(
                    treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (e: SecurityException) {
                Log.w(TAG, "tree 授權失敗: $e")
            }
            prefs.edit().putString(KEY_TREE, treeUri.toString()).apply()
            val pending = pendingShpUri
            val name = pendingShpName
            if (pending != null && name != null) {
                assembleFromTree(pending, name, treeUri)
            } else {
                toast("已綁定工作資料夾")
            }
        }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // 深色主題打磨（R3）；R35 改 edge-to-edge：系統欄透明，內容繪入狀態欄底下，
        // 側欄經內核 3k 補償規則（html.kmlens-edge）延伸至狀態欄且圖標原位
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = android.graphics.Color.TRANSPARENT

        val assetLoader = WebViewAssetLoader.Builder()
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(this))
            // R34：MBTiles 瓦片供给——同源 URL，模板 {z}/{x}/{y}.<ext>；TMS 翻转在 MbtilesSource.tile 内
            .addPathHandler("/mbtiles/", WebViewAssetLoader.PathHandler { path ->
                val src = mbtSource ?: return@PathHandler null
                val m = Regex("^/?(\\d+)/(\\d+)/(\\d+)\\.(png|jpg|jpeg|webp)$").find(path)
                    ?: return@PathHandler null
                val (zs, xs, ys) = m.destructured
                val bytes = src.tile(zs.toInt(), xs.toInt(), ys.toInt())
                    ?: return@PathHandler null
                WebResourceResponse(
                    MbtilesSource.sniffMime(bytes) ?: "image/png", null,
                    ByteArrayInputStream(bytes)
                )
            })
            .build()

        webView = WebView(this)
        setContentView(webView)

        // R35：insets 橋——狀態欄/導航條/鍵盤高度（CSS px）推給內核 __kmlensSetInset；
        // 旋轉/分屏/鍵盤彈出時系統重派 insets 自動重推。鍵盤可見時 bottom 取 ime 與導航條較大者，
        // 內核 body padding-bottom 抬升時間軸條保輸入框可見
        ViewCompat.setOnApplyWindowInsetsListener(webView) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            val density = resources.displayMetrics.density
            val top = (bars.top / density).toInt()
            val bottom = (maxOf(bars.bottom, ime.bottom) / density).toInt()
            pushJs("__kmlensSetInset($top,$bottom)")
            insets
        }

        webView.settings.javaScriptEnabled = true
        webView.settings.domStorageEnabled = true
        webView.settings.allowFileAccess = false
        webView.settings.allowContentAccess = false
        webView.addJavascriptInterface(Bridge(), "KmlensHost")
        webView.setBackgroundColor(0xFF0D1117.toInt())

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView, request: WebResourceRequest
            ): WebResourceResponse? = assetLoader.shouldInterceptRequest(request.url)

            override fun onPageFinished(view: WebView, url: String) {
                pageReady = true
                // R83：注入街景 Token 镜像（内核 svKeysGet 注入优先，与桌面 shim 同约定）
                val svJson = try {
                    JSONObject(prefs.getString(KEY_SV_KEYS, null) ?: "{}").optString("mapillary", "")
                } catch (_: Exception) { "" }
                view.evaluateJavascript(
                    "window.__kmlensSvKeys = ${JSONObject().put("mapillary", svJson)};", null)
                val queued = synchronized(pendingJs) { pendingJs.toList().also { pendingJs.clear() } }
                queued.forEach { view.evaluateJavascript(it, null) }
            }
        }

        webView.loadUrl("https://appassets.androidplatform.net/assets/kmlens/index.html")

        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_VIEW && intent.data != null) {
            openByUri(intent.data!!, persistRecents = true, mime = intent.type)
        }
    }

    // ============ 文件打开链路（工作线程读 → 主线程喂 JS）============

    private fun openByUri(uri: Uri, persistRecents: Boolean, mime: String? = null) {
        lifecycleScope.launch {
            try {
                var name = queryDisplayName(uri) ?: uri.lastPathSegment ?: "未命名"
                if (!name.contains('.')) {
                    // 部分 provider（如媒体库数字 ID URI）不返回 displayName：按标准 MIME 补推扩展名（D7 边界内的兜底）
                    val ext = when (mime?.lowercase()) {
                        "application/vnd.google-earth.kmz" -> ".kmz"
                        "application/vnd.google-earth.kml+xml" -> ".kml"
                        "application/geo+json" -> ".geojson"
                        "application/geopackage+sqlite" -> ".gpkg"
                        "application/gpx+xml" -> ".gpx"
                        "text/csv" -> ".csv"
                        "application/zip" -> ".zip"
                        "text/xml" -> ".xml"
                        else -> ""
                    }
                    if (ext.isNotEmpty()) name += ext
                }
                if (!DisplayNameWhitelist.allow(name)) {
                    toast("不支持的文件类型：$name")
                    return@launch
                }
                curUri = uri   // R34：记录当前文件（🔄 重载通道）
                // R34：MBTiles 走独立链路（SQLite 元数据 + 瓦片 URL 模板，不经文本 payload）
                if (name.endsWith(".mbtiles", ignoreCase = true)) {
                    if (persistRecents) saveRecent(uri, name)
                    openMbtiles(uri, name)
                    return@launch
                }
                // R9：.shp 走 sidecar 配對流程（單檔授權無法枚舉同目錄兄弟）
                if (name.endsWith(".shp", ignoreCase = true)) {
                    if (persistRecents) saveRecent(uri, name)
                    openShapefile(uri, name)
                    return@launch
                }
                // R9：zip 形态 shapefile —— 原生解压 → sidecar 配對 → 走 __onKmlensShapefile
                // （不用 shpjs 的 zip 分支：其 DecompressionStream('deflate-raw') 需 WebView 103+）
                if (name.endsWith(".zip", ignoreCase = true)) {
                    openZippedShapefile(uri, name, persistRecents)
                    return@launch
                }
                // R6：kmz 原生解压（D6）/ gpkg 原生转 GeoJSON（D12），
                // R9：gpx 原生转 GeoJSON / csv 原生转 GeoJSON（UTF-8 → GBK 探測），
                // GeoJSONSeq/NDJSON 交內核逐行解析，其餘按 UTF-8 文本直讀
                var note: String? = null
                val payload = withContext(Dispatchers.IO) {
                    val bytes = readBytes(uri) ?: throw IOException("无法读取 $uri")
                    when {
                        name.endsWith(".kmz", ignoreCase = true) ->
                            KmzExtractor.extract(bytes).text
                        name.endsWith(".gpkg", ignoreCase = true) ->
                            GpkgConverter.convertToGeoJson(bytes)
                        name.endsWith(".gpx", ignoreCase = true) -> {
                            val r = GpxConverter.convert(TextCodec.decode(bytes).text)
                            note = "GPX：${r.points} 點 / ${r.lines} 線"
                            r.geoJson
                        }
                        name.endsWith(".csv", ignoreCase = true) -> {
                            val r = CsvConverter.convert(TextCodec.decode(bytes).text)
                            note = "已載入 ${r.loaded} 點" + if (r.skipped > 0) "，跳過 ${r.skipped} 行" else ""
                            r.geoJson
                        }
                        // R13：.wkt 文本文件（QGIS/CHGIS 生态，逐行 WKT → 任意类型几何）
                        name.endsWith(".wkt", ignoreCase = true) -> {
                            val r = WktParser.convertFile(TextCodec.decode(bytes).text)
                            note = "已載入 ${r.loaded} 幾何" + if (r.skipped > 0) "，跳過 ${r.skipped} 行" else ""
                            r.geoJson
                        }
                        // R34：TopoJSON（arcs delta + transform 解码）/ ESRIJSON（ArcGIS REST）
                        name.endsWith(".topojson", ignoreCase = true) -> {
                            val r = TopoJsonConverter.convert(String(bytes, Charsets.UTF_8))
                            note = "TopoJSON：${r.loaded} 要素" + if (r.skipped > 0) "，跳過 ${r.skipped} 個" else ""
                            r.geoJson
                        }
                        name.endsWith(".esrijson", ignoreCase = true) -> {
                            val r = EsriJsonConverter.convert(String(bytes, Charsets.UTF_8))
                            note = "ESRIJSON：${r.loaded} 要素" + if (r.skipped > 0) "，跳過 ${r.skipped} 個" else ""
                            r.geoJson
                        }
                        GeoJsonSeq.isSeqExt(name) ->
                            String(bytes, Charsets.UTF_8)
                        else -> String(bytes, Charsets.UTF_8)
                    }
                }
                if (persistRecents) saveRecent(uri, name)
                // R59 3y 对齐：来源 tooltip——树顶行 hover 显示打开时的文件名（树顶显示的是 KML 内部
                // Document/Folder 名，与文件名可能不同）；Android 无文件系统路径，来源即文件名。
                pushJs("window.__onKmlensFile(${jsonQuote(name)}, ${jsonQuote(payload)}); window.__kmlensSetSrc && window.__kmlensSetSrc(${jsonQuote(name)}, ${jsonQuote(name)})")
                note?.let { toast(it) }
            } catch (e: Exception) {
                Log.e(TAG, "打开失败: $uri", e)
                toast("无法打开：${e.message}")
            }
        }
    }

    // ============ R9：shapefile 散檔案 sidecar 配對 ============

    /**
     * 打開 zip 形態的 shapefile：原生 java.util.zip 解壓 → sidecar 配對 → 內核 shpjs。
     *
     * 不走 shpjs 自身的 zip 分支：該分支依賴 `DecompressionStream('deflate-raw')`，
     * 需 Chrome/WebView 103+，Android 系統 WebView（97）會拋 `s is not a function`。
     */
    private fun openZippedShapefile(uri: Uri, name: String, persistRecents: Boolean) {
        lifecycleScope.launch {
            try {
                val bytes = withContext(Dispatchers.IO) { readBytes(uri) }
                    ?: throw IOException("无法读取 $uri")
                val zp = withContext(Dispatchers.IO) { ShpZipExtractor.extract(bytes) }
                    ?: throw IOException("壓縮包內未找到 shapefile（.shp）")
                val sp = withContext(Dispatchers.IO) {
                    // 資料集名沿用 zip 檔名（R6 行為；基底名只用於 sidecar 配對）
                    ShapefileSidecars.assembleFromBytes(
                        name, zp.shpBytes, zp.dbfBytes, zp.prjText, zp.cpgText
                    )
                }
                if (persistRecents) saveRecent(uri, name)
                pushShapefilePayload(sp)
                if (sp.missing.isNotEmpty()) {
                    toast("缺少附屬檔案：" + sp.missing.joinToString("、"))
                }
            } catch (e: Exception) {
                Log.e(TAG, "zip shapefile 開啟失敗", e)
                toast("無法開啟 shapefile：${e.message}")
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
            }
        }
    }

    /** 打開 .shp：先試已綁定工作目錄（降级①），再引導綁定（②）或多選（③） */
    private fun openShapefile(uri: Uri, name: String) {
        pendingShpUri = uri
        pendingShpName = name
        val tree = prefs.getString(KEY_TREE, null)
        if (tree.isNullOrBlank()) {
            showSidecarDialog(uri, name)
            return
        }
        lifecycleScope.launch {
            val found = withContext(Dispatchers.IO) {
                ShapefileSidecars.findInTree(
                    contentResolver, Uri.parse(tree), ShpSidecar.baseName(name)
                )
            }
            val shpInTree = found["shp"]
            if (shpInTree != null) {
                deliverShapefile(name, shpInTree, found)
            } else {
                showSidecarDialog(uri, name)
            }
        }
    }

    /** 對話框：綁定資料夾 / 多選檔案 / 取消。
     *  用三個獨立按鈕而非 setItems 列表——真機（ColorOS/WebView 97 機型）實測
     *  setItems 的 ListView 區域不渲染（對話框只剩標題+正文），按鈕欄相容性最好。 */
    private fun showSidecarDialog(uri: Uri, name: String) {
        runOnUiThread {
            val cancel = {
                pendingShpUri = null
                pendingShpName = null
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
            }
            AlertDialog.Builder(this)
                .setTitle("shapefile 需要同名附屬檔案")
                .setMessage("「$name」為散檔案形狀（shapefile）。Android 單檔授權無法讀取同目錄的 .dbf/.prj，請選擇取得方式。")
                .setPositiveButton("綁定資料夾") { _, _ -> openTree.launch(null) }
                .setNeutralButton("多選檔案") { _, _ -> openMultiple.launch(SAF_MIMES) }
                .setNegativeButton("取消") { _, _ -> cancel() }
                .setOnCancelListener { cancel() }
                .show()
        }
    }

    /** 降级②落地：綁定 tree 後在 tree 內按前綴配對 */
    private fun assembleFromTree(shpUri: Uri, name: String, treeUri: Uri) {
        lifecycleScope.launch {
            try {
                val found = withContext(Dispatchers.IO) {
                    ShapefileSidecars.findInTree(
                        contentResolver, treeUri, ShpSidecar.baseName(name)
                    )
                }
                val shpInTree = found["shp"]
                if (shpInTree == null) {
                    toast("綁定資料夾內未找到同名檔案（${ShpSidecar.baseName(name)}.*）")
                    showSidecarDialog(shpUri, name)
                    return@launch
                }
                deliverShapefile(name, shpInTree, found)
            } catch (e: Exception) {
                Log.e(TAG, "tree 配對失敗", e)
                toast("無法開啟 shapefile：${e.message}")
            }
        }
    }

    /** 組裝並餵給內核 shpjs（{shp, dbf, cpg, prj} 物件入參） */
    private fun deliverShapefile(name: String, shpUri: Uri, sidecars: Map<String, Uri>) {
        lifecycleScope.launch {
            try {
                val payload = withContext(Dispatchers.IO) {
                    ShapefileSidecars.assemble(contentResolver, name, shpUri, sidecars)
                }
                pushShapefilePayload(payload)
                if (payload.missing.isNotEmpty()) {
                    toast("缺少附屬檔案：" + payload.missing.joinToString("、"))
                }
                pendingShpUri = null
                pendingShpName = null
            } catch (e: Exception) {
                Log.e(TAG, "shapefile 組裝失敗", e)
                toast("無法開啟 shapefile：${e.message}")
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
            }
        }
    }

    /** 把已組裝的 shapefile 載荷推給內核 */
    private fun pushShapefilePayload(payload: ShapefileSidecars.Payload) {
        pushJs(
            "window.__onKmlensShapefile(${jsonQuote(payload.name)}, ${jsonQuote(payload.shpBase64)}, " +
                "${jsonQuote(payload.dbfBase64)}, ${jsonQuote(payload.cpg)}, ${jsonQuote(payload.prj)})"
        )
    }

    // ============ R34：MBTiles 瓦片包 ============

    /** 打開 .mbtiles：拷貝到 cache → SQLite 只讀元數據/瓦片 → 內核 __kmlensMbtiles 建疊層 */
    private fun openMbtiles(uri: Uri, name: String) {
        lifecycleScope.launch {
            try {
                val src = withContext(Dispatchers.IO) { MbtilesSource.open(this@MainActivity, uri, name) }
                val old = mbtSource
                mbtSource = src
                withContext(Dispatchers.IO) { old?.close() }
                val boundsJson = src.bounds?.let { "[${it.joinToString(",")}]" } ?: "null"
                Log.d(TAG, "MBTiles 元數據就緒，推送內核: ext=${src.ext} bounds=$boundsJson")
                pushJs(
                    "window.__kmlensMbtiles && window.__kmlensMbtiles(" +
                        "${jsonQuote(name)}, 'https://appassets.androidplatform.net/mbtiles/{z}/{x}/{y}.${src.ext}', " +
                        "$boundsJson, ${src.minZoom}, ${src.maxZoom})"
                )
            } catch (e: Exception) {
                Log.e(TAG, "MBTiles 開啟失敗", e)
                toast("無法開啟 MBTiles：${e.message}")
                pushJs("window.__onKmlensCancel && window.__onKmlensCancel()")
            }
        }
    }

    private suspend fun readBytes(uri: Uri): ByteArray? = runCatching {
        contentResolver.openInputStream(uri)?.use { it.readBytes() }
    }.getOrNull()

    private fun queryDisplayName(uri: Uri): String? = runCatching {
        contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
        )?.use { c: Cursor ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    private fun toast(msg: String) {
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
        pushJs("typeof ERR === 'function' && ERR(${jsonQuote(msg)})")
    }

    private fun pushJs(expr: String) {
        runOnUiThread {
            if (!this::webView.isInitialized) return@runOnUiThread
            if (pageReady) webView.evaluateJavascript(expr, null)
            else synchronized(pendingJs) { pendingJs.add(expr) }
        }
    }

    // ============ 最近文件 ============

    private fun loadRecents(): List<RecentEntry> =
        RecentsListCodec.decode(prefs.getString(KEY_RECENTS, null))

    private fun saveRecent(uri: Uri, displayName: String) {
        val now = System.currentTimeMillis()
        val list = loadRecents().filter { it.uri != uri.toString() }
        val updated = RecentsListCodec.encode(
            listOf(RecentEntry(uri.toString(), displayName, now)) + list
        )
        prefs.edit().putString(KEY_RECENTS, updated).apply()
    }

    // ============ JS 桥（实现文档 §1；R8 keep 见 proguard-rules.pro）============

    inner class Bridge {
        @JavascriptInterface
        fun pickFile() {
            runOnUiThread { openDocument.launch(SAF_MIMES) }
        }

        @JavascriptInterface
        fun openExternalError(msg: String?) {
            toast(msg ?: "未知错误")
        }

        @JavascriptInterface
        fun getRecents(): String {
            val arr = JSONArray()
            loadRecents().forEach { e ->
                arr.put(JSONObject().put("uri", e.uri).put("displayName", e.displayName))
            }
            return arr.toString()
        }

        @JavascriptInterface
        fun openRecent(uri: String) {
            runOnUiThread { openByUri(Uri.parse(uri), persistRecents = false) }
        }

        /** R14：清空最近檔案列表 */
        @JavascriptInterface
        fun clearRecents() {
            prefs.edit().remove(KEY_RECENTS).apply()
        }

        /** R34：🔄 重載——宿主重讀當前文件（內核 __kmlensHostFed 門控優先走此路徑） */
        @JavascriptInterface
        fun reload() {
            runOnUiThread {
                val u = curUri ?: return@runOnUiThread
                openByUri(u, persistRecents = false)
            }
        }

        /** R34：📷 截圖——WebView 渲染內容存入相簿 Pictures/Kmlens */
        @JavascriptInterface
        fun exportSnapshot() {
            runOnUiThread { captureSnapshot() }
        }

        /** R83：街景 Mapillary Token 持久化（內核 saveSvKeys 雙寫 localStorage + 此橋） */
        @JavascriptInterface
        fun setSvKeys(json: String?) {
            val token = try {
                JSONObject(json ?: "{}").optString("mapillary", "")
            } catch (_: Exception) { "" }
            prefs.edit().putString(KEY_SV_KEYS, JSONObject().put("mapillary", token).toString()).apply()
        }

        /** R83：跳轉網頁版——僅放行 http/https，系統瀏覽器打開（與桌面 openExternal 橋同契約） */
        @JavascriptInterface
        fun openExternal(url: String?) {
            if (url.isNullOrBlank()) return
            val uri = try { Uri.parse(url) } catch (_: Exception) { return }
            if (uri.scheme != "http" && uri.scheme != "https") return
            runOnUiThread {
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (e: Exception) {
                    toast("无法打开浏览器：${e.message ?: "无可用浏览器"}")
                }
            }
        }
    }

    // ============ R34：截圖（PixelCopy API 26+ 優先，走合成器含 GPU 內容；低版本回退 draw）============

    private fun captureSnapshot() {
        if (!this::webView.isInitialized || webView.width == 0) {
            pushJs("typeof ERR === 'function' && ERR('截圖失敗：畫面尚未就緒')")
            return
        }
        val bmp = Bitmap.createBitmap(webView.width, webView.height, Bitmap.Config.ARGB_8888)
        if (Build.VERSION.SDK_INT >= 26) {
            try {
                // PixelCopy 無 View 重載：按 WebView 在窗口中的區域拷貝（走合成器，含 GPU 內容）
                val loc = IntArray(2)
                webView.getLocationOnScreen(loc)
                val rect = android.graphics.Rect(loc[0], loc[1], loc[0] + webView.width, loc[1] + webView.height)
                PixelCopy.request(
                    window, rect, bmp,
                    PixelCopy.OnPixelCopyFinishedListener { r ->
                        if (r == PixelCopy.SUCCESS) saveBitmap(bmp)
                        else {
                            webView.draw(Canvas(bmp))   // PixelCopy 偶發失敗回退 draw
                            saveBitmap(bmp)
                        }
                    },
                    Handler(Looper.getMainLooper())
                )
                return
            } catch (e: Exception) {
                Log.w(TAG, "PixelCopy 失敗，回退 draw", e)
            }
        }
        webView.draw(Canvas(bmp))
        saveBitmap(bmp)
    }

    private fun saveBitmap(bmp: Bitmap) {
        try {
            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "kmlens_$stamp.png")
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                if (Build.VERSION.SDK_INT >= 29) {
                    put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Kmlens")
                }
            }
            val out = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            if (out == null) {
                pushJs("typeof ERR === 'function' && ERR('截圖失敗：無法寫入相簿')")
                return
            }
            contentResolver.openOutputStream(out)?.use { os ->
                bmp.compress(Bitmap.CompressFormat.PNG, 100, os)
            }
            pushJs("typeof STATUS === 'function' && STATUS('截圖已存：相簿 Pictures/Kmlens（kmlens_$stamp.png）')")
        } catch (e: Exception) {
            Log.e(TAG, "截圖保存失敗", e)
            pushJs("typeof ERR === 'function' && ERR('截圖失敗：' + ${jsonQuote(e.message ?: "未知")})")
        }
    }
}
