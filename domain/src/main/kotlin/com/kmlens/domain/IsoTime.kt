package com.kmlens.domain

/**
 * R9：ISO 时间 → 十进制年（D14-1 / D14-4 共用）。
 *
 * 支持 "2024"、"2024-05"、"2024-05-01"、"2024-05-01T10:20:30Z"、"…+08:00"。
 * 不引入 java.time：minSdk 24 且 domain 为纯 Kotlin 模块，避免 API 26+ 依赖。
 * 输出十进制年供内核年份时间轴直接使用（与 KML 的年份语义一致）。
 */
object IsoTime {

    private val RE = Regex(
        "^(\\d{4})(?:-(\\d{1,2}))?(?:-(\\d{1,2}))?(?:[T ](\\d{1,2}):(\\d{2})(?::(\\d{2})(?:\\.\\d+)?)?)?" +
            "\\s*(Z|[+-]\\d{2}:?\\d{2})?\$"
    )

    fun decimalYear(raw: String?): Double? {
        val s = raw?.trim() ?: return null
        if (s.isEmpty()) return null
        val m = RE.find(s) ?: return null
        val year = m.groupValues[1].toInt()
        val month = m.groupValues[2].ifEmpty { "1" }.toInt()
        val day = m.groupValues[3].ifEmpty { "1" }.toInt()
        val hour = m.groupValues[4].ifEmpty { "0" }.toInt()
        val minute = m.groupValues[5].ifEmpty { "0" }.toInt()
        val second = m.groupValues[6].ifEmpty { "0" }.toInt()
        if (month !in 1..12 || day !in 1..31 || hour !in 0..23 ||
            minute !in 0..59 || second !in 0..60
        ) return null
        if (day > daysInMonth(year, month)) return null

        var sec = hour * 3600 + minute * 60 + second
        val tz = m.groupValues[7]
        if (tz.isNotEmpty() && tz != "Z") {
            val sign = if (tz[0] == '-') -1 else 1
            val digits = tz.substring(1).replace(":", "")
            val offset = digits.substring(0, 2).toInt() * 3600 + digits.substring(2, 4).toInt() * 60
            sec -= sign * offset
        }

        val days = daysInYear(year)
        var doy = day - 1
        for (mth in 1 until month) doy += daysInMonth(year, mth)
        var frac = sec / 86400.0
        while (frac < 0) {
            frac += 1.0
            doy -= 1
        }
        while (frac >= 1.0) {
            frac -= 1.0
            doy += 1
        }
        if (doy < 0 || doy >= days) return null
        return year + (doy + frac) / days
    }

    fun isLeap(y: Int): Boolean = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0

    fun daysInYear(y: Int): Int = if (isLeap(y)) 366 else 365

    fun daysInMonth(y: Int, m: Int): Int = when (m) {
        1, 3, 5, 7, 8, 10, 12 -> 31
        4, 6, 9, 11 -> 30
        2 -> if (isLeap(y)) 29 else 28
        else -> 0
    }
}
