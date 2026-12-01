//! 文本解码与 JS 字符串字面量引用。
//!
//! 语义对齐 Android `domain/TextCodec.kt`：UTF-8（严格）→ GBK → Latin-1，均剥 BOM。
//! `json_quote` 语义对齐 `RecentsListCodec.jsonString`（JSON 字符串转义，
//! 同时可直接用作 JS 字符串字面量，因为 JS 字符串转义是 JSON 转义的超集）。

use encoding_rs::GBK;

/// 严格 UTF-8 解码；失败返回 None（不用替换字符掩盖数据损坏）。
fn utf8_strict(bytes: &[u8]) -> Option<String> {
    std::str::from_utf8(bytes).ok().map(|s| s.to_string())
}

/// GBK 严格解码；`had_errors` 为真时返回 None。
fn gbk_strict(bytes: &[u8]) -> Option<String> {
    let (cow, _, had_errors) = GBK.decode(bytes);
    if had_errors { None } else { Some(cow.into_owned()) }
}

/// Latin-1 无损解码（任何字节序列都可解）。
fn latin1(bytes: &[u8]) -> String {
    let (cow, _, _) = encoding_rs::WINDOWS_1252.decode(bytes);
    cow.into_owned()
}

/// 剥 UTF-8 BOM。
pub fn strip_bom(s: &str) -> String {
    s.strip_prefix('\u{FEFF}').map(|s| s.to_string()).unwrap_or_else(|| s.to_string())
}

/// 解码策略：UTF-8 严格 → GBK 严格 → Latin-1。返回 (文本, 实际使用的字符集名)。
pub fn decode_text(bytes: &[u8]) -> (String, &'static str) {
    if let Some(s) = utf8_strict(bytes) {
        return (strip_bom(&s), "UTF-8");
    }
    if let Some(s) = gbk_strict(bytes) {
        return (strip_bom(&s), "GBK");
    }
    (strip_bom(&latin1(bytes)), "Latin-1")
}

/// JSON/JS 字符串字面量转义（含双引号包裹）。
pub fn json_quote(v: &str) -> String {
    let mut out = String::with_capacity(v.len() + 2);
    out.push('"');
    for c in v.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utf8_normal() {
        let (s, cs) = decode_text("深圳展览馆".as_bytes());
        assert_eq!(s, "深圳展览馆");
        assert_eq!(cs, "UTF-8");
    }

    #[test]
    fn gbk_fallback() {
        let (s, cs) = decode_text(&[0xC9, 0xEE, 0xDB, 0xDA]); // "深圳" 的 GBK
        assert_eq!(s, "深圳");
        assert_eq!(cs, "GBK");
    }

    #[test]
    fn bom_stripped() {
        let bytes: Vec<u8> = [0xEF, 0xBB, 0xBF].iter().chain(b"abc").copied().collect();
        let (s, _) = decode_text(&bytes);
        assert_eq!(s, "abc");
    }

    #[test]
    fn quote_escapes() {
        assert_eq!(json_quote("a\"b\\c\n"), "\"a\\\"b\\\\c\\n\"");
        assert_eq!(json_quote("\u{1}"), "\"\\u0001\"");
    }

    #[test]
    fn quote_cjk_passthrough() {
        assert_eq!(json_quote("深"), "\"深\"");
    }
}
