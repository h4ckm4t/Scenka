//! `scenka doctor`: what is needed to see why something does not work, ready to
//! be pasted into a message. No file names, no user name, no network.

use crate::gpu::Gpu;
use std::fs;

pub fn run() {
    let release = fs::read_to_string("/etc/os-release").unwrap_or_default();
    let system = release.lines().find_map(|l| l.strip_prefix("PRETTY_NAME=")).unwrap_or("?").trim_matches('"').to_owned();
    println!("Scenka {}", env!("CARGO_PKG_VERSION"));
    println!("System:     {system}, jądro {}", read("/proc/sys/kernel/osrelease"));
    let variable = |name: &str| std::env::var(name).unwrap_or_else(|_| "brak".into());
    println!("Pulpit:     {} ({}, {})", variable("XDG_CURRENT_DESKTOP"), variable("XDG_SESSION_TYPE"), variable("WAYLAND_DISPLAY"));

    if let Some(loaded) = nvidia_loaded() {
        println!("NVIDIA:     sterownik w jądrze {loaded}");
        if let Some(installed) = nvidia_installed().filter(|v| *v != loaded) {
            println!("            zainstalowany {installed}: po aktualizacji sterownika trzeba uruchomić komputer ponownie");
        }
    }
    match Gpu::new(None) {
        Ok(gpu) => println!("Grafika:    {}", gpu.name()),
        Err(error) => println!("Grafika:    {error}"),
    }
}

fn read(path: &str) -> String {
    fs::read_to_string(path).map(|s| s.trim().to_owned()).unwrap_or_else(|_| "?".into())
}

fn nvidia_loaded() -> Option<String> {
    fs::read_to_string("/sys/module/nvidia/version").ok().map(|s| s.trim().to_owned())
}

/// The version of the driver's libraries on disk, from the file name of one of them.
fn nvidia_installed() -> Option<String> {
    ["/usr/lib/x86_64-linux-gnu", "/usr/lib64", "/usr/lib"].iter().find_map(|folder| {
        fs::read_dir(folder).ok()?.flatten().find_map(|entry| {
            let name = entry.file_name().into_string().ok()?;
            name.strip_prefix("libnvidia-glcore.so.").filter(|v| v.contains('.')).map(str::to_owned)
        })
    })
}
