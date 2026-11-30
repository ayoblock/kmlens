package com.kmlens.domain

/**
 * R9：极简 XML 解析（纯 Kotlin，无第三方依赖）。
 *
 * 背景：domain 是纯 Kotlin JVM 模块（禁 Android 依赖），JVM 单测需可直接运行，
 * 而 Android 侧无 javax.xml.parsers；因此用最小扫描器自实现，
 * 只覆盖 GPX/KML 所需的元素、属性、文本、CDATA、注释与实体。
 */
internal class XmlNode(
    val name: String,
    val attrs: Map<String, String>,
    val children: MutableList<XmlNode> = mutableListOf()
) {
    val text: StringBuilder = StringBuilder()

    fun attr(name: String): String? = attrs[name]

    fun child(name: String): XmlNode? = children.firstOrNull { it.name == name }

    fun childrenNamed(name: String): List<XmlNode> = children.filter { it.name == name }

    /** 子元素文本（trim 后） */
    fun textOf(name: String): String = child(name)?.text?.toString()?.trim().orEmpty()
}

internal object MiniXml {

    /** 解析为根节点；畸形 XML 抛 IllegalArgumentException（附中文原因） */
    fun parse(src: String): XmlNode {
        var i = 0
        val n = src.length
        val stack = ArrayList<XmlNode>()
        var root: XmlNode? = null

        fun appendText(t: String) {
            if (t.isEmpty()) return
            stack.lastOrNull()?.text?.append(t)
        }

        while (i < n) {
            val lt = src.indexOf('<', i)
            if (lt < 0) {
                appendText(decodeEntities(src.substring(i)))
                break
            }
            if (lt > i) appendText(decodeEntities(src.substring(i, lt)))
            i = lt
            when {
                src.startsWith("<!--", i) -> {
                    val end = src.indexOf("-->", i + 4)
                    if (end < 0) throw IllegalArgumentException("XML 註釋未閉合")
                    i = end + 3
                }
                src.startsWith("<![CDATA[", i) -> {
                    val end = src.indexOf("]]>", i + 9)
                    if (end < 0) throw IllegalArgumentException("CDATA 未閉合")
                    appendText(src.substring(i + 9, end))
                    i = end + 3
                }
                src.startsWith("<?", i) -> {
                    val end = src.indexOf("?>", i + 2)
                    if (end < 0) throw IllegalArgumentException("XML 聲明未閉合")
                    i = end + 2
                }
                src.startsWith("<!", i) -> {
                    val end = src.indexOf('>', i)
                    if (end < 0) throw IllegalArgumentException("XML 聲明未閉合")
                    i = end + 1
                }
                src.startsWith("</", i) -> {
                    val end = src.indexOf('>', i)
                    if (end < 0) throw IllegalArgumentException("結束標籤未閉合")
                    val name = src.substring(i + 2, end).trim()
                    val top = stack.removeLastOrNull()
                        ?: throw IllegalArgumentException("標籤不匹配：$name")
                    if (top.name != name)
                        throw IllegalArgumentException("標籤不匹配：期望 ${top.name}，實得 $name")
                    i = end + 1
                }
                else -> {
                    var j = i + 1
                    val nameStart = j
                    while (j < n && !src[j].isWhitespace() && src[j] != '>' && src[j] != '/') j++
                    val name = src.substring(nameStart, j)
                    if (name.isEmpty()) throw IllegalArgumentException("標籤名為空")
                    val attrs = HashMap<String, String>()
                    var selfClose = false
                    while (true) {
                        while (j < n && src[j].isWhitespace()) j++
                        if (j >= n) throw IllegalArgumentException("標籤未閉合：$name")
                        if (src[j] == '/') {
                            selfClose = true
                            j++
                            continue
                        }
                        if (src[j] == '>') {
                            j++
                            break
                        }
                        val aStart = j
                        while (j < n && !src[j].isWhitespace() && src[j] != '=' &&
                            src[j] != '>' && src[j] != '/'
                        ) j++
                        val aName = src.substring(aStart, j)
                        while (j < n && src[j].isWhitespace()) j++
                        if (j < n && src[j] == '=') {
                            j++
                            while (j < n && src[j].isWhitespace()) j++
                            if (j >= n || (src[j] != '"' && src[j] != '\''))
                                throw IllegalArgumentException("屬性值未加引號：$aName")
                            val quote = src[j]
                            j++
                            val vStart = j
                            while (j < n && src[j] != quote) j++
                            if (j >= n) throw IllegalArgumentException("屬性值未閉合：$aName")
                            attrs[aName] = decodeEntities(src.substring(vStart, j))
                            j++
                        } else if (aName.isNotEmpty()) {
                            attrs[aName] = ""
                        }
                    }
                    val node = XmlNode(name, attrs)
                    val parent = stack.lastOrNull()
                    if (parent != null) parent.children.add(node)
                    else if (root == null) root = node
                    if (!selfClose) stack.add(node)
                    i = j
                }
            }
        }
        if (stack.isNotEmpty()) throw IllegalArgumentException("XML 標籤未閉合：${stack.last().name}")
        return root ?: throw IllegalArgumentException("空 XML")
    }

    /** 实体解码：&amp; &lt; &gt; &quot; &apos; &#NN; &#xNN; */
    fun decodeEntities(s: String): String {
        if (s.indexOf('&') < 0) return s
        val sb = StringBuilder(s.length)
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '&') {
                val semi = s.indexOf(';', i + 1)
                if (semi > i + 1 && semi - i <= 12) {
                    val ent = s.substring(i + 1, semi)
                    val rep: String? = when {
                        ent == "amp" -> "&"
                        ent == "lt" -> "<"
                        ent == "gt" -> ">"
                        ent == "quot" -> "\""
                        ent == "apos" -> "'"
                        ent.startsWith("#x") || ent.startsWith("#X") ->
                            ent.substring(2).toIntOrNull(16)?.toChar()?.toString()
                        ent.startsWith("#") ->
                            ent.substring(1).toIntOrNull()?.toChar()?.toString()
                        else -> null
                    }
                    if (rep != null) {
                        sb.append(rep)
                        i = semi + 1
                        continue
                    }
                }
            }
            sb.append(c)
            i++
        }
        return sb.toString()
    }
}
