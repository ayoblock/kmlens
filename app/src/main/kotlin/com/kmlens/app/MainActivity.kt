package com.kmlens.app

import android.annotation.SuppressLint
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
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
import androidx.lifecycle.lifecycleScope
import androidx.webkit.WebViewAssetLoader
import com.kmlens.domain.DisplayNameWhitelist
import com.kmlens.domain.KmzExtractor
import com.kmlens.domain.RecentsListCodec
import com.kmlens.domain.RecentEntry
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

class MainActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "Kmlens"
        private const val PREFS = "kmlens"
        private const val KEY_RECENTS = "recents"
        private val SAF_MIMES = arrayOf(
            "application/vnd.google-earth.kml+xml",
            "application/vnd.google-earth.kmz",
            "application/geo+json",
            "application/geopackage+sqlite",
            "text/xml",
            "*/*"
        )
    }

    private lateinit var webView: WebView
    private val jsonQuote get() = { s: String -> JSONObject.quote(s) }
    private val prefs by lazy { getSharedPreferences(PREFS, MODE_PRIVATE) }
    private val pendingJs = mutableListOf<String>()
    @Volatile private var pageReady = false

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

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // 深色主题打磨（R3）：系统栏随内核底色
        window.statusBarColor = 0xFF0D1117.toInt()
        window.navigationBarColor = 0xFF0D1117.toInt()

        val assetLoader = WebViewAssetLoader.Builder()
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(this))
            .build()

        webView = WebView(this)
        setContentView(webView)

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
                        "text/xml" -> ".xml"
                        else -> ""
                    }
                    if (ext.isNotEmpty()) name += ext
                }
                if (!DisplayNameWhitelist.allow(name)) {
                    toast("不支持的文件类型：$name")
                    return@launch
                }
                // R6：kmz 原生解压（D6）/ gpkg 原生转 GeoJSON（D12）/ zip 交 shpjs（base64 通道），
                // 其余按 UTF-8 文本直读
                val payload = withContext(Dispatchers.IO) {
                    val bytes = readBytes(uri) ?: throw IOException("无法读取 $uri")
                    when {
                        name.endsWith(".kmz", ignoreCase = true) ->
                            KmzExtractor.extract(bytes).text
                        name.endsWith(".gpkg", ignoreCase = true) ->
                            GpkgConverter.convertToGeoJson(bytes)
                        name.endsWith(".zip", ignoreCase = true) ->
                            android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)
                        else -> String(bytes, Charsets.UTF_8)
                    }
                }
                if (persistRecents) saveRecent(uri, name)
                pushJs("window.__onKmlensFile(${jsonQuote(name)}, ${jsonQuote(payload)})")
            } catch (e: Exception) {
                Log.e(TAG, "打开失败: $uri", e)
                toast("无法打开：${e.message}")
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
    }
}
