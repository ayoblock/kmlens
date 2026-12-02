package com.kmlens.app

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import java.io.File
import java.io.IOException

/**
 * R34：MBTiles（栅格瓦片包）只读数据源。
 *
 * SAF 授权的是 content URI 拿不到真实路径，先拷贝到 cacheDir 再以 framework
 * SQLite 只读打开（android.database.sqlite 无 FD 直开通道，拷贝是等价代价）。
 * 仅支持栅格瓦片（png/jpg/webp）；矢量瓦片（pbf/mvt）按桌面端边界一致拒绝。
 * 瓦片存储为 TMS 行序，tile() 内做 Y 翻转（2^z-1-y），内核按 XYZ 模板自然消费。
 */
class MbtilesSource private constructor(
    private val db: SQLiteDatabase,
    val displayName: String,
    val ext: String,
    val bounds: DoubleArray?,
    val minZoom: Int,
    val maxZoom: Int
) {
    companion object {
        private val MAGIC_PNG = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47)   // ‰PNG
        private val MAGIC_JPG = byteArrayOf(0xFF.toByte(), 0xD8.toByte())

        fun open(context: Context, uri: Uri, displayName: String): MbtilesSource {
            val dst = File(context.cacheDir, "kmlens_current.mbtiles")
            context.contentResolver.openInputStream(uri)?.use { input ->
                dst.outputStream().use { input.copyTo(it) }
            } ?: throw IOException("无法读取 $uri")
            val db = SQLiteDatabase.openDatabase(
                dst.absolutePath, null, SQLiteDatabase.OPEN_READONLY
            )
            val md = HashMap<String, String>()
            db.rawQuery("SELECT name, value FROM metadata", null).use { c ->
                while (c.moveToNext()) md[c.getString(0)?.trim()?.lowercase() ?: ""] = c.getString(1) ?: ""
            }
            if (!hasTilesTable(db)) {
                db.close()
                throw IOException("缺少 tiles 表（非 MBTiles 或结构异常）")
            }
            val fmt = (md["format"] ?: "").trim().lowercase()
            if (fmt.contains("pbf") || fmt.contains("mvt") || fmt.contains("vector")) {
                db.close()
                throw IOException("矢量瓦片（pbf/mvt）不支援，僅支援柵格瓦片")
            }
            val bounds = md["bounds"]?.split(",")?.mapNotNull { it.trim().toDoubleOrNull() }
                ?.takeIf { it.size == 4 }?.toDoubleArray()
            val minZoom = md["minzoom"]?.trim()?.toIntOrNull() ?: 0
            val maxZoom = md["maxzoom"]?.trim()?.toIntOrNull() ?: 22
            val ext = extOf(fmt, db) ?: run {
                db.close(); throw IOException("無法識別瓦片格式（fmt=$fmt）")
            }
            return MbtilesSource(db, displayName, ext, bounds, minZoom, maxZoom)
        }

        private fun hasTilesTable(db: SQLiteDatabase): Boolean =
            db.rawQuery(
                "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='tiles'", null
            ).use { c -> c.moveToFirst() && c.getInt(0) > 0 }

        /** format 元数据优先；缺失或不可识别时取首块瓦片字节头嗅探 */
        private fun extOf(fmt: String, db: SQLiteDatabase): String? = when (fmt) {
            "png" -> "png"
            "jpg", "jpeg" -> "jpg"
            "webp" -> "webp"
            else -> db.rawQuery("SELECT tile_data FROM tiles LIMIT 1", null).use { c ->
                if (!c.moveToFirst()) null
                else sniffMime(c.getBlob(0))?.let { mime ->
                    when (mime) {
                        "image/png" -> "png"
                        "image/jpeg" -> "jpg"
                        "image/webp" -> "webp"
                        else -> null
                    }
                }
            }
        }

        /** 瓦片字节头 → MIME（PNG / JPEG / WebP），未知返回 null */
        fun sniffMime(b: ByteArray): String? {
            if (b.size < 12) return null
            if (b.startsWith(MAGIC_PNG)) return "image/png"
            if (b.startsWith(MAGIC_JPG)) return "image/jpeg"
            if (b[0] == 'R'.code.toByte() && b[1] == 'I'.code.toByte() &&
                b[2] == 'F'.code.toByte() && b[3] == 'F'.code.toByte() &&
                b[8] == 'W'.code.toByte() && b[9] == 'E'.code.toByte() &&
                b[10] == 'B'.code.toByte() && b[11] == 'P'.code.toByte()
            ) return "image/webp"
            return null
        }

        private fun ByteArray.startsWith(prefix: ByteArray): Boolean {
            if (size < prefix.size) return false
            for (i in prefix.indices) if (this[i] != prefix[i]) return false
            return true
        }
    }

    /**
     * 按 XYZ 取瓦片（内部翻转为 TMS 行序）；无该瓦片返回 null（内核按 404 处理）。
     */
    fun tile(z: Int, x: Int, yXyz: Int): ByteArray? {
        if (z < 0 || z > 30 || x < 0 || yXyz < 0) return null
        val tmsY = (1 shl z) - 1 - yXyz
        return db.rawQuery(
            "SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?",
            arrayOf(z.toString(), x.toString(), tmsY.toString())
        ).use { c -> if (c.moveToFirst()) c.getBlob(0) else null }
    }

    fun close() {
        runCatching { db.close() }
    }
}
