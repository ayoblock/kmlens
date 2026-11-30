package com.kmlens.app

import android.annotation.SuppressLint
import android.os.Bundle
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.webkit.WebViewAssetLoader
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebViewClient

class MainActivity : AppCompatActivity() {

    private lateinit var webView: WebView

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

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
                view.evaluateJavascript("window.__kmlensReady = true", null)
            }
        }

        webView.loadUrl("https://appassets.androidplatform.net/assets/kmlens/index.html")
    }

    /** JS 桥规范（实现文档 §1）：R1 先落 openExternalError；pickFile 等随 R2 SAF 链路扩展。 */
    inner class Bridge {
        @JavascriptInterface
        fun openExternalError(msg: String?) {
            Toast.makeText(this@MainActivity, msg ?: "未知错误", Toast.LENGTH_SHORT).show()
        }
    }
}
