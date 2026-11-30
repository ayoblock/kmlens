package com.kmlens.app

import android.content.ContentResolver
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import android.util.Base64
import com.kmlens.domain.DbfCodec
import com.kmlens.domain.ShpSidecar
import com.kmlens.domain.TextCodec
import java.io.IOException

/**
 * R9：shapefile 散檔案的 sidecar 配對與組裝（D14-5）。
 *
 * 配對策略：同一份 shapefile 的檔案共用檔名前綴（Ming_Stations_2016.*）。
 * Android SAF 的單檔授權無法枚舉同目錄兄弟（無父目錄權限），因此採三層降級：
 *  ① 已綁定工作目錄（OpenDocumentTree）→ 在 tree 內按前綴配對；
 *  ② 對話框引導「綁定資料夾」→ 綁定後回到 ①；
 *  ③ 對話框引導「多選檔案」→ 一次選 .shp/.dbf/.prj/.cpg，按前綴分組。
 *
 * 組裝結果直接餵給 shpjs 的物件入參（{shp, dbf, cpg, prj}），無需造 zip。
 */
object ShapefileSidecars {

    /** 組裝好的載荷（base64 供 JS 端還原為 ArrayBuffer） */
    class Payload(
        val name: String,
        val shpBase64: String,
        val dbfBase64: String,
        val cpg: String,
        val prj: String,
        val missing: List<String>
    )

    /** shapefile 需要的副檔（.shx 非必需：shpjs 直接解析 .shp） */
    private val OPTIONAL = listOf("dbf", "prj", "qpj", "cpg")

    /**
     * 組裝 sidecar 組。
     * @param sidecars 副檔名 → URI（dbf/prj/qpj/cpg/shx）
     */
    fun assemble(
        resolver: ContentResolver,
        name: String,
        shpUri: Uri,
        sidecars: Map<String, Uri>
    ): Payload {
        val shpBytes = read(resolver, shpUri) ?: throw IOException("無法讀取幾何檔：$name")
        val dbfBytes = sidecars["dbf"]?.let { read(resolver, it) }
        val prjText = (sidecars["prj"] ?: sidecars["qpj"])?.let { readText(resolver, it) }
        val cpgText = sidecars["cpg"]?.let { readText(resolver, it) }?.trim()

        // 編碼判定：有 .cpg 用之；否則按 DBF **記錄區**探測（檔頭是二進位，不能整檔校驗）
        val cpg = when {
            !cpgText.isNullOrEmpty() -> DbfCodec.normalizeCpg(cpgText) ?: "UTF-8"
            dbfBytes != null -> DbfCodec.detect(dbfBytes).cpgTag
            else -> ""
        }

        val missing = ArrayList<String>()
        if (dbfBytes == null) missing.add(".dbf（屬性表）")
        if (prjText.isNullOrBlank()) missing.add(".prj（座標系，預設 WGS84）")

        return Payload(
            name = name,
            shpBase64 = Base64.encodeToString(shpBytes, Base64.NO_WRAP),
            dbfBase64 = if (dbfBytes != null) Base64.encodeToString(dbfBytes, Base64.NO_WRAP) else "",
            cpg = cpg,
            prj = prjText.orEmpty(),
            missing = missing
        )
    }

    /**
     * 由已解壓的位元組組裝載荷（zip 形態路徑）。
     *
     * 為何 zip 走這條路而不用 shpjs 的 zip 分支？
     * shpjs 6.1.0 的 zip 解析依賴 `DecompressionStream('deflate-raw')`，
     * 該 API 在 Chrome/WebView 103+ 才可用；Android 系統 WebView 停在 97 時
     * 會直接拋 `s is not a function`。故 zip 一律由原生 java.util.zip 解壓，
     * 再以物件入參餵給 shpjs。
     */
    fun assembleFromBytes(
        name: String,
        shpBytes: ByteArray,
        dbfBytes: ByteArray?,
        prjText: String?,
        cpgText: String?
    ): Payload {
        val cpg = when {
            !cpgText.isNullOrBlank() -> DbfCodec.normalizeCpg(cpgText) ?: "UTF-8"
            dbfBytes != null -> DbfCodec.detect(dbfBytes).cpgTag
            else -> ""
        }
        val missing = ArrayList<String>()
        if (dbfBytes == null) missing.add(".dbf（屬性表）")
        if (prjText.isNullOrBlank()) missing.add(".prj（座標系，預設 WGS84）")

        return Payload(
            name = name,
            shpBase64 = Base64.encodeToString(shpBytes, Base64.NO_WRAP),
            dbfBase64 = if (dbfBytes != null) Base64.encodeToString(dbfBytes, Base64.NO_WRAP) else "",
            cpg = cpg,
            prj = prjText.orEmpty(),
            missing = missing
        )
    }

    /** 在已綁定的工作目錄（tree）內按前綴配對 */
    fun findInTree(
        resolver: ContentResolver,
        treeUri: Uri,
        prefix: String
    ): Map<String, Uri> {
        val out = LinkedHashMap<String, Uri>()
        runCatching {
            // tree URI（ACTION_OPEN_DOCUMENT_TREE 返回）必須用 getTreeDocumentId；
            // getDocumentId 對 tree URI 取不到 id，query 恒空（真機實測缺陷）
            val docId = if (treeUri.pathSegments.contains("tree")) {
                DocumentsContract.getTreeDocumentId(treeUri)
            } else {
                DocumentsContract.getDocumentId(treeUri)
            }
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            resolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID
                ),
                null, null, null
            )?.use { c: Cursor ->
                while (c.moveToNext()) {
                    val display = c.getString(0) ?: continue
                    val childId = c.getString(1) ?: continue
                    if (ShpSidecar.baseName(display) != prefix) continue
                    val ext = ShpSidecar.ext(display)
                    if (ext !in ShpSidecar.PARTS) continue
                    out[ext] = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
                }
            }
        }
        return out
    }

    /** 多選結果：依前綴分組，取含 .shp 的那一組 */
    fun groupSelections(
        resolver: ContentResolver,
        uris: List<Uri>
    ): Pair<Uri, Map<String, Uri>>? {
        val items = uris.mapNotNull { uri ->
            val name = queryName(resolver, uri) ?: return@mapNotNull null
            if (!ShpSidecar.isPart(name)) return@mapNotNull null
            name to uri
        }
        if (items.isEmpty()) return null
        val groups = ShpSidecar.groupByPrefix(items.map { it.first })
        for ((prefix, names) in groups) {
            if (names.none { ShpSidecar.ext(it) == "shp" }) continue
            val map = LinkedHashMap<String, Uri>()
            for (n in names) {
                val uri = items.first { it.first == n }.second
                map[ShpSidecar.ext(n)] = uri
            }
            val shp = map["shp"] ?: continue
            return shp to map
        }
        return null
    }

    fun queryName(resolver: ContentResolver, uri: Uri): String? = runCatching {
        resolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c: Cursor ->
                if (c.moveToFirst()) c.getString(0) else null
            }
    }.getOrNull()

    fun read(resolver: ContentResolver, uri: Uri): ByteArray? = runCatching {
        resolver.openInputStream(uri)?.use { it.readBytes() }
    }.getOrNull()

    fun readText(resolver: ContentResolver, uri: Uri): String? {
        val bytes = read(resolver, uri) ?: return null
        return TextCodec.decode(bytes).text
    }
}
