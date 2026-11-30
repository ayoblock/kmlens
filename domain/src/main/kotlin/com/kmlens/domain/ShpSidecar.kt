package com.kmlens.domain

/**
 * R9：shapefile 散檔案的 sidecar 配對（D14-5）。
 *
 * 同一份 shapefile 的一組檔案共用「檔名前綴」：Ming_Stations_2016.shp / .shx / .dbf / .prj / .qpj / .cpg。
 * 本對象只做純字串層的前綴分組與角色判定，不碰 I/O（SAF 讀取在 app 層）。
 */
object ShpSidecar {

    /** 構成 shapefile 資料集的副檔案副檔名（.shp 為幾何主檔） */
    val PARTS = listOf("shp", "shx", "dbf", "prj", "qpj", "cpg")

    /** 座標系副檔優先序：.prj 為標準，.qpj 為 QGIS 變體 */
    val CRS_PRIORITY = listOf("prj", "qpj")

    fun ext(name: String): String {
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return ""
        return name.substring(dot + 1).lowercase()
    }

    /** 去掉最後一個副檔名 */
    fun baseName(name: String): String {
        val dot = name.lastIndexOf('.')
        if (dot <= 0) return name
        return name.substring(0, dot)
    }

    fun isPart(name: String): Boolean = ext(name) in PARTS

    /** 依前綴分組（同前綴的檔案歸為一組） */
    fun groupByPrefix(names: List<String>): Map<String, List<String>> {
        val out = LinkedHashMap<String, MutableList<String>>()
        for (n in names) {
            if (!isPart(n)) continue
            out.getOrPut(baseName(n)) { ArrayList() }.add(n)
        }
        return out
    }

    /** 組內取指定副檔名（副檔名優先序由 caller 決定） */
    fun pick(group: List<String>, extName: String): String? =
        group.firstOrNull { ext(it) == extName }

    /** 組內的主幾何檔 */
    fun pickShp(group: List<String>): String? = pick(group, "shp")

    /** 組內的座標系檔（.prj 優先，其次 .qpj） */
    fun pickCrs(group: List<String>): String? {
        for (e in CRS_PRIORITY) pick(group, e)?.let { return it }
        return null
    }
}
