//! 最近文件（对齐 Android RecentsListCodec 语义：按时间戳降序取前 10 条，去重按 uri）。
//! 桌面端存储于 `$XDG_STATE_HOME/kmlens/recents.json`（缺省 `~/.local/state/kmlens/`），
//! 测试可用 `KMLENS_STATE_DIR` 覆盖。

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const MAX_ENTRIES: usize = 10;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Entry {
    pub uri: String,
    #[serde(rename = "displayName")]
    pub display_name: String,
    pub timestamp: i64,
}

pub fn state_dir() -> PathBuf {
    if let Ok(d) = std::env::var("KMLENS_STATE_DIR") {
        return PathBuf::from(d);
    }
    let base = std::env::var("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
            PathBuf::from(home).join(".local/state")
        });
    base.join("kmlens")
}

fn recents_file() -> PathBuf {
    state_dir().join("recents.json")
}

pub fn load() -> Vec<Entry> {
    let Ok(text) = std::fs::read_to_string(recents_file()) else {
        return Vec::new();
    };
    let list: Vec<Entry> = serde_json::from_str(&text).unwrap_or_default();
    let mut list: Vec<Entry> = list.into_iter().filter(|e| !e.uri.is_empty()).collect();
    list.sort_by(|a, b| b.timestamp.cmp(&a.timestamp));
    list.truncate(MAX_ENTRIES);
    list
}

/// 记录一次打开：去重后置顶，超过上限截断。
pub fn record(uri: &str, display_name: &str) {
    let now = now_ms();
    let mut list: Vec<Entry> = load().into_iter().filter(|e| e.uri != uri).collect();
    list.insert(0, Entry { uri: uri.to_string(), display_name: display_name.to_string(), timestamp: now });
    list.truncate(MAX_ENTRIES);
    save(&list);
}

pub fn clear() {
    let _ = std::fs::remove_file(recents_file());
}

fn save(list: &[Entry]) {
    if let Some(dir) = recents_file().parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Ok(json) = serde_json::to_string(list) {
        let _ = std::fs::write(recents_file(), json);
    }
}

/// 内核 getRecents() 需要的形态：[{"uri":…,"displayName":…}, …]（无 timestamp 字段）。
pub fn kernel_json() -> String {
    let items: Vec<String> = load()
        .iter()
        .map(|e| {
            format!(
                "{{\"uri\":{},\"displayName\":{}}}",
                crate::codec::json_quote(&e.uri),
                crate::codec::json_quote(&e.display_name)
            )
        })
        .collect();
    format!("[{}]", items.join(","))
}

/// 文件对话框的默认打开目录：最近一次打开文件的所在目录（跨会话持久）。
pub fn last_dir() -> Option<PathBuf> {
    load().first().and_then(|e| {
        Path::new(&e.uri)
            .parent()
            .filter(|p| p.is_dir())
            .map(|p| p.to_path_buf())
    })
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// 测试专用：KMLENS_STATE_DIR 为进程级共享，settings/recents 测试必须共用同一把锁串行执行。
#[cfg(test)]
pub(crate) fn state_test_lock() -> &'static std::sync::Mutex<()> {
    use std::sync::{Mutex as StdMutex, OnceLock};
    static LOCK: OnceLock<StdMutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| StdMutex::new(()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex as StdMutex;

    /// 环境变量为进程级共享，两个测试并行时会互相污染：测试串行执行。
    fn state_lock() -> &'static StdMutex<()> {
        super::state_test_lock()
    }

    fn temp_state(tag: &str) {
        let dir = std::env::temp_dir().join(format!("kmlens-test-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::env::set_var("KMLENS_STATE_DIR", &dir);
    }

    #[test]
    fn record_dedupe_and_cap() {
        let _g = state_lock().lock().unwrap();
        temp_state("cap");
        for i in 0..15 {
            record(&format!("/tmp/f{i}.kml"), &format!("f{i}"));
        }
        let list = load();
        assert_eq!(list.len(), MAX_ENTRIES);
        assert_eq!(list[0].uri, "/tmp/f14.kml");
        record("/tmp/f3.kml", "f3");
        let list = load();
        assert_eq!(list[0].uri, "/tmp/f3.kml");
        assert_eq!(list.len(), MAX_ENTRIES);
        clear();
        assert!(load().is_empty());
    }

    #[test]
    fn kernel_json_shape() {
        let _g = state_lock().lock().unwrap();
        temp_state("shape");
        record("/tmp/a.kml", "「深圳」数据.kml");
        let json = kernel_json();
        assert!(json.starts_with('[') && json.ends_with(']'));
        assert!(json.contains("\"uri\":\"/tmp/a.kml\""));
        assert!(json.contains("\"displayName\":\"「深圳」数据.kml\""));
        assert!(!json.contains("timestamp"));
        clear();
    }

    #[test]
    fn last_dir_follows_latest_entry() {
        let _g = state_lock().lock().unwrap();
        temp_state("lastdir");
        let base = std::env::temp_dir().join(format!("kmlens-ld-{}", std::process::id()));
        std::fs::create_dir_all(&base).unwrap();
        assert!(last_dir().is_none());
        record(&base.join("x.gpkg").to_string_lossy(), "x");
        assert_eq!(last_dir(), Some(base.clone()));
        let other = std::env::temp_dir();
        record(&other.join("y.kml").to_string_lossy(), "y");
        assert_eq!(last_dir(), Some(other.clone()));
        clear();
        assert!(last_dir().is_none());
        std::fs::remove_dir_all(&base).ok();
    }
}
