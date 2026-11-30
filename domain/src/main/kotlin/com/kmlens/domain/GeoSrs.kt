package com.kmlens.domain

/**
 * R9：坐标系统一处理（D14-2）。
 *
 * 支持：WGS84(4326) 原样、Web Mercator(3857) 逆变换、CGCS2000(4490) 按恒等
 * （4490 与 WGS84 在本应用展示精度下差异为米级，界面须明示「按 WGS84 近似」）。
 * 其余 srs 明确拒绝，不做猜测性转换。
 */
object GeoSrs {

    const val WGS84 = 4326
    const val WEB_MERCATOR = 3857
    const val CGCS2000 = 4490

    /** Web Mercator 的有效纬度上限（正切圆柱投影数学边界） */
    const val MAX_LATITUDE = 85.05112878

    private const val R = 6378137.0
    private const val DEG = 180.0 / Math.PI

    val SUPPORTED = setOf(WGS84, WEB_MERCATOR, CGCS2000)

    fun isSupported(srsId: Int): Boolean = srsId in SUPPORTED

    fun describe(srsId: Int): String = when (srsId) {
        WGS84 -> "WGS84"
        WEB_MERCATOR -> "Web Mercator"
        CGCS2000 -> "CGCS2000（按 WGS84 近似）"
        else -> "EPSG:$srsId"
    }

    /**
     * 转到 WGS84（lon, lat）。
     * @return null 表示 srs 不支持或坐标越界（调用方须显式处理，不静默丢弃）
     */
    fun toWgs84(x: Double, y: Double, srsId: Int): DoubleArray? = when (srsId) {
        WGS84 -> doubleArrayOf(x, y)
        WEB_MERCATOR -> {
            // 反解：lon = x/R，lat = 2*atan(exp(y/R)) - π/2
            if (!x.isFinite() || !y.isFinite()) null
            else if (y > R * Math.PI || y < -R * Math.PI) null
            else {
                val lon = x / R * DEG
                val lat = (2.0 * Math.atan(Math.exp(y / R)) - Math.PI / 2.0) * DEG
                if (lat > MAX_LATITUDE || lat < -MAX_LATITUDE) null else doubleArrayOf(lon, lat)
            }
        }
        CGCS2000 -> doubleArrayOf(x, y)
        else -> null
    }
}
