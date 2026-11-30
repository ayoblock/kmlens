package com.kmlens.domain

/**
 * D-打开白名单：按扩展名放行 kml/kmz/xml/txt。
 * 无扩展名、语义名兜底一律拒绝——不信任 provider 传来的任何信息。
 */
object DisplayNameWhitelist {
    val ALLOWED_EXTENSIONS = setOf("kml", "kmz", "xml", "txt")

    /** 返回 true 表示允许打开。null/空名/无扩展名 → 拒绝。 */
    fun allow(name: String?): Boolean {
        if (name.isNullOrBlank()) return false
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return false
        val ext = name.substring(dot + 1).lowercase()
        return ext in ALLOWED_EXTENSIONS
    }
}
