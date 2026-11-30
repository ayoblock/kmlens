package com.kmlens.app

import android.database.sqlite.SQLiteDatabase
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * R6：GeoPackage → GeoJSON 原生转换（D12）。
 * 仿 D6 KMZ 先例：原生侧解包，产物 GeoJSON 文本走既有 __onKmlensFile 桥，包体零增长。
 * 限制：仅 feature 数据表；SRS 仅 WGS84（4326），否则拒绝——不做重投影。
 */
object GpkgConverter {

    /** 主入口：gpkg 字节 → GeoJSON FeatureCollection 文本。失败抛 IllegalArgumentException。 */
    fun convertToGeoJson(bytes: ByteArray): String {
        val tmp = File.createTempFile("kmlens_gpkg_", ".gpkg")
        try {
            tmp.writeBytes(bytes)
            SQLiteDatabase.openDatabase(tmp.absolutePath, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                return convert(db)
            }
        } finally {
            tmp.delete()
        }
    }

    private fun convert(db: SQLiteDatabase): String {
        val tables = mutableListOf<Triple<String, String, Int>>() // table, geomCol, srs
        db.rawQuery(
            "SELECT c.table_name, gc.column_name, c.srs_id " +
                "FROM gpkg_contents c LEFT JOIN gpkg_geometry_columns gc ON c.table_name = gc.table_name " +
                "WHERE c.data_type = 'features'", null
        ).use { c ->
            while (c.moveToNext()) {
                tables.add(Triple(c.getString(0), c.getString(1) ?: "", c.getInt(2)))
            }
        }
        if (tables.isEmpty()) throw IllegalArgumentException("無要素數據表（data_type=features）")

        val features = JSONArray()
        for ((table, geomCol, srs) in tables) {
            if (srs != 4326) {
                throw IllegalArgumentException("僅支援 WGS84（srs_id=4326），此檔 $table 為 $srs")
            }
            appendTableFeatures(db, table, geomCol, features)
        }
        if (features.length() == 0) throw IllegalArgumentException("檔案內無可解析要素")
        return JSONObject().put("type", "FeatureCollection").put("features", features).toString()
    }

    private fun appendTableFeatures(db: SQLiteDatabase, table: String, geomCol: String, out: JSONArray) {
        db.rawQuery("SELECT * FROM \"$table\"", null).use { c ->
            while (c.moveToNext()) {
                val geomIdx = if (geomCol.isNotEmpty()) c.getColumnIndex(geomCol) else -1
                val geomBlob: ByteArray? = if (geomIdx >= 0 && !c.isNull(geomIdx)) c.getBlob(geomIdx) else null
                val geometry = geomBlob?.let { runCatching { decodeGpkgGeometry(it) }.getOrNull() } ?: continue

                val props = JSONObject()
                for (i in 0 until c.columnCount) {
                    val col = c.getColumnName(i)
                    if (col == geomCol || c.isNull(i)) continue
                    when (c.getType(i)) {
                        android.database.Cursor.FIELD_TYPE_BLOB -> {}
                        else -> props.put(col, c.getString(i))
                    }
                }
                if (!props.has("name")) props.put("name", table)
                props.put("layer", table)
                out.put(
                    JSONObject()
                        .put("type", "Feature")
                        .put("geometry", geometry)
                        .put("properties", props)
                )
            }
        }
    }

    // ============ GPKG 二进制几何 ============

    /** GPKG geometry blob：'GP' magic + version + flags + srs_id + envelope + WKB。 */
    fun decodeGpkgGeometry(blob: ByteArray): JSONObject? {
        if (blob.size < 8 || blob[0] != 'G'.code.toByte() || blob[1] != 'P'.code.toByte()) {
            throw IllegalArgumentException("非 GPKG 幾何頭")
        }
        val flags = blob[3].toInt() and 0xFF
        if (flags and 0x10 != 0) return null // empty geometry
        val envIndicator = (flags shr 1) and 0x07
        val envDoubles = when (envIndicator) { 0 -> 4; 1 -> 6; 2 -> 6; 3 -> 8; 4 -> 8; else -> 4 }
        val headerOrder = if (flags and 0x01 != 0) ByteOrder.LITTLE_ENDIAN else ByteOrder.BIG_ENDIAN
        val srs = ByteBuffer.wrap(blob, 4, 4).order(headerOrder).int
        if (srs != 4326) throw IllegalArgumentException("幾何 srs=$srs 非 4326")
        val wkbStart = 8 + envDoubles * 8
        if (wkbStart >= blob.size) return null
        val bb = ByteBuffer.wrap(blob, wkbStart, blob.size - wkbStart)
        return parseWkb(bb)
    }

    /** 标准 WKB 递归解析；每个组件自带字节序标记，读完后 position 停在下一组件起点。 */
    private fun parseWkb(bb: ByteBuffer): JSONObject? {
        val bo = bb.get().toInt() and 0xFF
        bb.order(if (bo == 1) ByteOrder.LITTLE_ENDIAN else ByteOrder.BIG_ENDIAN)
        val rawType = bb.int
        val type = rawType and 0xFF
        when (type) {
            1 -> { // Point
                val x = bb.double; val y = bb.double
                return JSONObject().put("type", "Point").put("coordinates", JSONArray().put(x).put(y))
            }
            2 -> { // LineString
                val n = bb.int
                return JSONObject().put("type", "LineString").put("coordinates", readLine(bb, n))
            }
            3 -> { // Polygon
                val rings = JSONArray()
                val nr = bb.int
                repeat(nr) {
                    val n = bb.int
                    rings.put(readLine(bb, n))
                }
                return JSONObject().put("type", "Polygon").put("coordinates", rings)
            }
            4, 5, 6 -> { // MultiPoint / MultiLineString / MultiPolygon
                val n = bb.int
                val arr = JSONArray()
                repeat(n) {
                    val sub = parseWkb(bb)
                    if (sub != null) arr.put(sub)
                }
                val multiType = when (type) {
                    4 -> "MultiPoint"; 5 -> "MultiLineString"; else -> "MultiPolygon"
                }
                return JSONObject().put("type", multiType).put("coordinates", flattenMulti(type, arr))
            }
            7 -> { // GeometryCollection
                val n = bb.int
                val arr = JSONArray()
                repeat(n) {
                    val sub = parseWkb(bb)
                    if (sub != null) arr.put(JSONObject().put("type", sub.optString("type")).put("coordinates", sub.opt("coordinates")))
                }
                return JSONObject().put("type", "GeometryCollection").put("geometries", arr)
            }
            else -> throw IllegalArgumentException("不支援的 WKB 類型 $rawType")
        }
    }

    private fun readLine(bb: ByteBuffer, n: Int): JSONArray {
        val arr = JSONArray()
        repeat(n) {
            val x = bb.double; val y = bb.double
            arr.put(JSONArray().put(x).put(y))
        }
        return arr
    }

    /** Multi* 的 WKB 组件各自是完整几何，GeoJSON multi 需展平一层坐标。 */
    private fun flattenMulti(type: Int, arr: JSONArray): JSONArray {
        val out = JSONArray()
        for (i in 0 until arr.length()) {
            when (type) {
                4 -> out.put(arr.getJSONObject(i).getJSONArray("coordinates"))
                5 -> out.put(arr.getJSONObject(i).getJSONArray("coordinates"))
                else -> {
                    // MultiPolygon 组件是 Polygon：其 coordinates 已是环数组，直接上提
                    val polys = arr.getJSONObject(i).getJSONArray("coordinates")
                    for (j in 0 until polys.length()) out.put(polys.get(j))
                }
            }
        }
        return out
    }
}
