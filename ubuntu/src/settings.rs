//! 应用设置（宿主侧）：无边框开关（decorated）与代理（proxy）。
//! 桌面端存储于 `$XDG_STATE_HOME/kmlens/settings.json`（缺省 `~/.local/state/kmlens/`），
//! 测试可用 `KMLENS_STATE_DIR` 覆盖（与 recents 同目录）。
//!
//! 代理只作用于 WebKitGTK 的瓦片/资料请求（network session 级），不改系统代理；
//! 内核设置菜单经 KmlensHost.setProxy 桥写入，宿主启动时按持久化状态恢复。

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Settings {
    /// true = 常规窗口（带系统标题栏）；false = 无边框（移动靠 Super 拖拽/Alt+F7）
    #[serde(rename = "decorated", default = "default_true")]
    pub decorated: bool,
    #[serde(rename = "proxyOn", default)]
    pub proxy_on: bool,
    #[serde(rename = "proxyHost", default)]
    pub proxy_host: String,
    #[serde(rename = "proxyPort", default)]
    pub proxy_port: u16,
    /// R73 街景 Key（桌面专属）：百度地图 AK / Mapillary Access Token，空串 = 停用
    #[serde(rename = "svBaidu", default)]
    pub sv_baidu: String,
    #[serde(rename = "svMapillary", default)]
    pub sv_mapillary: String,
}

fn default_true() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            decorated: true,
            proxy_on: false,
            proxy_host: String::new(),
            proxy_port: 0,
            sv_baidu: String::new(),
            sv_mapillary: String::new(),
        }
    }
}

fn settings_file() -> PathBuf {
    super::recents::state_dir().join("settings.json")
}

pub fn load() -> Settings {
    let Ok(text) = std::fs::read_to_string(settings_file()) else {
        return Settings::default();
    };
    serde_json::from_str(&text).unwrap_or_default()
}

pub fn save(s: &Settings) {
    if let Some(dir) = settings_file().parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Ok(text) = serde_json::to_string_pretty(s) {
        let _ = std::fs::write(settings_file(), text);
    }
}

/// 内核 shim 注入用：代理状态的 JSON 字面量。
pub fn proxy_json_literal(s: &Settings) -> String {
    serde_json::json!({ "on": s.proxy_on, "host": s.proxy_host, "port": s.proxy_port }).to_string()
}

/// 内核 shim 注入用：街景 Key 的 JSON 字面量（键名与内核 svKeysGet 约定一致）。
pub fn sv_json_literal(s: &Settings) -> String {
    serde_json::json!({ "baidu": s.sv_baidu, "mapillary": s.sv_mapillary }).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 与 recents 测试共用同一把锁：KMLENS_STATE_DIR 是进程级环境变量，跨模块必须串行。
    fn guard() -> std::sync::MutexGuard<'static, ()> {
        crate::recents::state_test_lock()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn default_settings_have_decorated_window_and_no_proxy() {
        let _g = guard();
        std::env::set_var("KMLENS_STATE_DIR", "/tmp/kmlens_settings_test_default");
        let s = load();
        assert!(s.decorated);
        assert!(!s.proxy_on);
        assert!(s.proxy_host.is_empty());
        assert_eq!(s.proxy_port, 0);
    }

    #[test]
    fn save_and_load_roundtrip_and_proxy_literal() {
        let _g = guard();
        std::env::set_var("KMLENS_STATE_DIR", "/tmp/kmlens_settings_test_round");
        let s = Settings {
            decorated: false,
            proxy_on: true,
            proxy_host: "127.0.0.1".into(),
            proxy_port: 7890,
            sv_baidu: "testak".into(),
            sv_mapillary: String::new(),
        };
        save(&s);
        let back = load();
        assert_eq!(back, s);
        let lit = proxy_json_literal(&back);
        assert!(lit.contains(r#""on":true"#) && lit.contains("7890"), "proxy literal: {lit}");
        // R73：街景 Key 字面量键名与内核 svKeysGet 约定一致
        let sv = sv_json_literal(&back);
        assert!(sv.contains(r#""baidu":"testak""#) && sv.contains(r#""mapillary":""#), "sv literal: {sv}");
        // 非法 JSON 容错：读到默认值
        let dir = std::path::PathBuf::from("/tmp/kmlens_settings_test_bad");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("settings.json"), "{broken").unwrap();
        std::env::set_var("KMLENS_STATE_DIR", "/tmp/kmlens_settings_test_bad");
        assert_eq!(load(), Settings::default());
    }
}
