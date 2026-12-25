//! The choice of scene and the way other commands talk to the running wallpaper.

use crate::{folders, scenes};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::fs;
use std::io::{ErrorKind, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

#[derive(Serialize, Deserialize, Default)]
pub struct Config {
    #[serde(default)]
    pub scene: Option<String>,
}

impl Config {
    pub fn load() -> Config {
        fs::read(folders::config()).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
    }

    pub fn save(&self) -> Result<(), String> {
        let text = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        write(&folders::config(), &text)
    }
}

/// Writes a small file whole or not at all.
pub fn write(path: &Path, text: &str) -> Result<(), String> {
    let fail = |e: std::io::Error| format!("{}: {e}", path.display());
    fs::create_dir_all(path.parent().unwrap_or(Path::new("."))).map_err(fail)?;
    let draft = path.with_extension("new");
    fs::write(&draft, text).and_then(|()| fs::rename(&draft, path)).map_err(fail)
}

/// A request to the running wallpaper.
#[derive(Debug, PartialEq)]
pub enum Request {
    Set(String),
    Stop,
    Status,
}

impl Request {
    fn parse(line: &str) -> Option<Request> {
        match line.trim_end_matches('\n').split_once(' ') {
            Some(("set", name)) if !name.is_empty() => Some(Request::Set(name.into())),
            None if line.trim() == "stop" => Some(Request::Stop),
            None if line.trim() == "status" => Some(Request::Status),
            _ => None,
        }
    }
}

/// The wallpaper's end. Only one can exist: a second wallpaper gets an error.
pub struct Listener {
    pub socket: UnixListener,
    path: PathBuf,
}

impl Listener {
    pub fn claim() -> Result<Listener, String> {
        let path = folders::socket();
        if UnixStream::connect(&path).is_ok() {
            return Err("tapeta już działa. Zmień scenę: scenka set SCENA, zakończ: scenka stop".into());
        }
        // Left behind by a crash: nobody answers there.
        let _ = fs::remove_file(&path);
        let fail = |e: std::io::Error| format!("{}: {e}", path.display());
        let socket = UnixListener::bind(&path).map_err(fail)?;
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).map_err(fail)?;
        socket.set_nonblocking(true).map_err(fail)?;
        Ok(Listener { socket, path })
    }

    /// The next waiting request and the connection to answer on.
    pub fn next(&self) -> Option<(Request, UnixStream)> {
        let (mut stream, _) = self.socket.accept().ok()?;
        // A client that connects and stays silent must not freeze the picture.
        stream.set_read_timeout(Some(Duration::from_millis(200))).ok()?;
        stream.set_write_timeout(Some(Duration::from_millis(200))).ok()?;
        let mut line = Vec::new();
        let mut buffer = [0u8; 1024];
        while !line.contains(&b'\n') && line.len() < 8192 {
            match stream.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(n) => line.extend_from_slice(&buffer[..n]),
            }
        }
        let request = Request::parse(std::str::from_utf8(&line).ok()?)?;
        Some((request, stream))
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

/// Sends a request to the running wallpaper; None when there is none.
pub fn send(line: &str) -> Option<Result<String, String>> {
    let mut stream = match UnixStream::connect(folders::socket()) {
        Ok(stream) => stream,
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::ConnectionRefused) => return None,
        Err(e) => return Some(Err(e.to_string())),
    };
    // Opening a video can take a while.
    let _ = stream.set_read_timeout(Some(Duration::from_secs(20)));
    let mut answer = String::new();
    let result = writeln!(stream, "{line}").and_then(|()| stream.read_to_string(&mut answer));
    Some(match (result, answer.trim_end().split_once(' ')) {
        (Err(e), _) => Err(format!("tapeta nie odpowiada: {e}")),
        (Ok(_), Some(("error", text))) => Err(text.into()),
        (Ok(_), Some((_, text))) => Ok(text.into()),
        (Ok(_), None) => Ok(String::new()),
    })
}

/// Shows a scene now and after the next login: tells the running wallpaper, or starts one.
pub fn set(name: &str) -> Result<String, String> {
    if name.contains('\n') {
        return Err("zła nazwa sceny".into());
    }
    // The wallpaper may run in another folder, so a file needs its full path.
    let content = scenes::open(name)?;
    let is_file = Path::new(name).is_file() && matches!(content, scenes::Content::Video(_)) && !folders::scenes().join(name).is_dir();
    let name = match &content {
        // Written in full, so that the library window can tell which card it is.
        scenes::Content::Animation(scene) => format!("{}/{}", scene.manifest.id, scene.preset),
        _ if is_file => Path::new(name).canonicalize().map_err(|e| format!("{name}: {e}"))?.to_str().ok_or("zła nazwa pliku")?.to_owned(),
        _ => name.to_owned(),
    };
    match send(&format!("set {name}")) {
        Some(answer) => {
            answer?;
            Config { scene: Some(name) }.save()?;
        }
        None => {
            Config { scene: Some(name) }.save()?;
            start()?;
        }
    }
    Ok(content.title())
}

/// Everything the library window shows.
pub fn state() -> serde_json::Value {
    let mut cards = Vec::new();
    for (scene, folder) in scenes::library() {
        let thumbnail = scene.thumbnail.map(|name| folder.join(name)).filter(|file| file.is_file());
        let author = scene.source.and_then(|s| s.author);
        cards.push(json!({ "id": scene.id, "title": scene.title, "group": "Filmy", "video": true, "author": author, "thumbnail": thumbnail }));
    }
    for (manifest, _) in scenes::all() {
        for preset in &manifest.presets {
            cards.push(json!({ "id": format!("{}/{}", manifest.id, preset.id), "title": preset.title, "group": manifest.title, "video": false }));
        }
    }
    json!({
        "running": matches!(send("status"), Some(Ok(_))),
        "scene": Config::load().scene,
        "autostart": autostart_is_on(),
        "cards": cards,
    })
}

/// Starts the wallpaper in the background, detached from this terminal.
pub fn start() -> Result<(), String> {
    let program = std::env::current_exe().map_err(|e| e.to_string())?;
    let mut child = Command::new(program)
        .arg("run")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .map_err(|e| format!("nie da się uruchomić tapety: {e}"))?;
    for _ in 0..100 {
        std::thread::sleep(Duration::from_millis(100));
        if let Some(Ok(_)) = send("status") {
            return Ok(());
        }
        if let Ok(Some(_)) = child.try_wait() {
            return Err("tapeta nie wystartowała. Powód pokaże: scenka run".into());
        }
    }
    Err("tapeta nie odpowiada".into())
}

/// Starts the wallpaper at login (the desktop's standard autostart folder).
pub fn autostart(on: bool) -> Result<(), String> {
    let file = folders::autostart();
    if !on {
        return match fs::remove_file(&file) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(format!("{}: {e}", file.display())),
            _ => Ok(()),
        };
    }
    let program = std::env::current_exe().map_err(|e| e.to_string())?;
    let program = program.to_str().ok_or("zła ścieżka programu")?;
    write(&file, &desktop_entry(program))
}

pub fn autostart_is_on() -> bool {
    folders::autostart().is_file()
}

fn desktop_entry(program: &str) -> String {
    // In Exec a quoted argument escapes these four, and % starts a code.
    let mut quoted = String::new();
    for c in program.chars() {
        match c {
            '"' | '`' | '$' | '\\' => quoted.extend(['\\', '\\', c]),
            '%' => quoted.push_str("%%"),
            _ => quoted.push(c),
        }
    }
    format!(
        "[Desktop Entry]\nType=Application\nName=Scenka\nComment=Animowana tapeta\nExec=\"{quoted}\" run\nTerminal=false\nNoDisplay=true\nX-GNOME-Autostart-enabled=true\n"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests() {
        assert_eq!(Request::parse("set matrix/red\n"), Some(Request::Set("matrix/red".into())));
        assert_eq!(Request::parse("set /home/a b/film.mp4\n"), Some(Request::Set("/home/a b/film.mp4".into())));
        assert_eq!(Request::parse("stop\n"), Some(Request::Stop));
        assert_eq!(Request::parse("set \n"), None);
        assert_eq!(Request::parse("rm -rf\n"), None);
    }

    #[test]
    fn autostart_quotes_the_path() {
        assert!(desktop_entry("/home/a b/50%/scenka").contains("Exec=\"/home/a b/50%%/scenka\" run\n"));
        assert!(desktop_entry("/x$y").contains("Exec=\"/x\\\\$y\" run\n"));
    }
}
