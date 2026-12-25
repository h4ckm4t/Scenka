//! Where Scenka keeps its files (the XDG folders).

use std::path::PathBuf;

fn base(variable: &str, fallback: &str) -> PathBuf {
    // The specification: a relative path in the variable does not count.
    std::env::var_os(variable)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(fallback))
}

/// Imported videos, one folder each.
pub fn scenes() -> PathBuf {
    base("XDG_DATA_HOME", ".local/share").join("scenka/Scenes")
}

/// Unfinished imports.
pub fn imports() -> PathBuf {
    base("XDG_DATA_HOME", ".local/share").join("scenka/Import")
}

/// yt-dlp and deno, downloaded by Scenka.
pub fn tools() -> PathBuf {
    base("XDG_DATA_HOME", ".local/share").join("scenka/bin")
}

pub fn config() -> PathBuf {
    base("XDG_CONFIG_HOME", ".config").join("scenka/config.json")
}

pub fn autostart() -> PathBuf {
    base("XDG_CONFIG_HOME", ".config").join("autostart/scenka.desktop")
}

/// Where the running wallpaper listens for commands.
pub fn socket() -> PathBuf {
    base("XDG_RUNTIME_DIR", ".cache").join("scenka.sock")
}
