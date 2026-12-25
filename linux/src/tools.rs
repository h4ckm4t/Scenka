//! The programs an import needs: ffmpeg from the system, and yt-dlp with deno
//! (which it needs for YouTube) in Scenka's own folder. The copies in the
//! distributions' packages are too old for YouTube, which changes often.

use crate::folders;
use sha2::{Digest, Sha256};
use std::ffi::OsString;
use std::fs;
use std::io::{BufRead, BufReader, Cursor, Read};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

const YT_DLP: &str = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/";
const DENO: &str = "https://github.com/denoland/deno/releases/latest/download/";
/// How often to look for a newer yt-dlp.
const FRESH: Duration = Duration::from_secs(7 * 24 * 3600);

pub fn find(name: &str) -> Option<PathBuf> {
    let own = folders::tools().join(name);
    let on_path = || std::env::split_paths(&std::env::var_os("PATH")?).map(|folder| folder.join(name)).find(|p| p.is_file());
    if own.is_file() { Some(own) } else { on_path() }
}

pub fn ffmpeg() -> Result<(), String> {
    match ["ffmpeg", "ffprobe"].iter().all(|name| find(name).is_some()) {
        true => Ok(()),
        false => Err("brakuje ffmpeg. Zainstaluj go: sudo apt install ffmpeg".into()),
    }
}

/// Downloads yt-dlp and deno when they are missing, and yt-dlp again when a newer one is out.
pub fn yt_dlp(say: &mut dyn FnMut(&str)) -> Result<(), String> {
    if !cfg!(target_arch = "x86_64") {
        return if find("yt-dlp").is_some() { Ok(()) } else { Err("na tym procesorze zainstaluj yt-dlp i deno samodzielnie".into()) };
    }
    let own = folders::tools().join("yt-dlp");
    let age = fs::metadata(&own).and_then(|m| m.modified()).ok().map(|t| SystemTime::now().duration_since(t).unwrap_or_default());
    if age.is_none_or(|age| age > FRESH) {
        let result = update_yt_dlp(&own, say);
        // An older copy usually still works, e.g. when GitHub does not answer.
        if age.is_none() {
            result?;
        }
    }
    if find("deno").is_none() {
        say("Pobieram deno, którego yt-dlp potrzebuje do YouTube (tylko za pierwszym razem)…");
        let name = "deno-x86_64-unknown-linux-gnu.zip";
        let sum = checksum(&text(&format!("{DENO}{name}.sha256sum"))?, name)?;
        let archive = download(&format!("{DENO}{name}"), &sum)?;
        let mut archive = zip::ZipArchive::new(Cursor::new(archive)).map_err(|e| format!("deno: {e}"))?;
        let mut program = Vec::new();
        archive.by_name("deno").map_err(|e| format!("deno: {e}"))?.read_to_end(&mut program).map_err(|e| format!("deno: {e}"))?;
        install(&folders::tools().join("deno"), &program)?;
    }
    Ok(())
}

fn update_yt_dlp(own: &Path, say: &mut dyn FnMut(&str)) -> Result<(), String> {
    let sum = checksum(&text(&format!("{YT_DLP}SHA2-256SUMS"))?, "yt-dlp_linux")?;
    match fs::read(own) {
        // Still the newest one; its date marks the day of the check.
        Ok(current) if hash(&current) == sum => fs::File::open(own).and_then(|f| f.set_modified(SystemTime::now())).map_err(|e| e.to_string()),
        _ => {
            say("Pobieram najnowszy yt-dlp…");
            install(own, &download(&format!("{YT_DLP}yt-dlp_linux"), &sum)?)
        }
    }
}

/// The line of a `sha256sum` list that belongs to `name`.
fn checksum(list: &str, name: &str) -> Result<String, String> {
    list.lines()
        .filter_map(|line| line.split_once(char::is_whitespace))
        .find(|(sum, file)| file.trim().trim_start_matches('*') == name && sum.len() == 64)
        .map(|(sum, _)| sum.to_lowercase())
        .ok_or(format!("{name}: brak sumy kontrolnej"))
}

fn hash(data: &[u8]) -> String {
    Sha256::digest(data).iter().map(|byte| format!("{byte:02x}")).collect()
}

fn fetch(url: &str) -> Result<impl Read, String> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .https_only(true)
        .timeout_connect(Some(Duration::from_secs(15)))
        .timeout_global(Some(Duration::from_secs(600)))
        .user_agent("scenka")
        .build()
        .into();
    let answer = agent.get(url).call().map_err(|e| format!("{url}: {e}"))?;
    Ok(answer.into_body().into_reader())
}

fn text(url: &str) -> Result<String, String> {
    let mut text = String::new();
    fetch(url)?.take(1 << 20).read_to_string(&mut text).map_err(|e| format!("{url}: {e}"))?;
    Ok(text)
}

fn download(url: &str, sum: &str) -> Result<Vec<u8>, String> {
    let mut data = Vec::new();
    fetch(url)?.take(300 << 20).read_to_end(&mut data).map_err(|e| format!("{url}: {e}"))?;
    if hash(&data) != sum {
        return Err(format!("{url}: suma kontrolna się nie zgadza, plik odrzucony"));
    }
    Ok(data)
}

fn install(target: &Path, data: &[u8]) -> Result<(), String> {
    let fail = |e: std::io::Error| format!("{}: {e}", target.display());
    fs::create_dir_all(target.parent().unwrap_or(Path::new("."))).map_err(fail)?;
    let draft = target.with_extension("new");
    fs::write(&draft, data).map_err(fail)?;
    fs::set_permissions(&draft, fs::Permissions::from_mode(0o755)).map_err(fail)?;
    fs::rename(&draft, target).map_err(fail)
}

pub struct Output {
    pub ok: bool,
    pub stdout: String,
    /// The end of what it said on stderr.
    pub complaints: String,
}

impl Output {
    pub fn check(self, tool: &str) -> Result<Output, String> {
        if self.ok {
            return Ok(self);
        }
        let lines: Vec<&str> = self.complaints.trim().lines().collect();
        Err(format!("{tool} zakończył się błędem.\n{}", lines[lines.len().saturating_sub(4)..].join("\n")))
    }
}

/// Runs a tool to its end; `line` sees its output as it comes.
pub fn run(name: &str, arguments: &[String], mut line: impl FnMut(&str)) -> Result<Output, String> {
    let program = find(name).ok_or(format!("brakuje programu {name}"))?;
    let mut path = OsString::from(folders::tools());
    if let Some(rest) = std::env::var_os("PATH") {
        path.push(":");
        path.push(rest);
    }
    let mut command = Command::new(program);
    command.args(arguments).env("PATH", path).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    // A cancelled import must not leave its encoder running.
    // SAFETY: prctl is a plain system call, allowed between fork and exec.
    unsafe {
        command.pre_exec(|| Ok(rustix::process::set_parent_process_death_signal(Some(rustix::process::Signal::TERM))?));
    }
    let fail = |e: std::io::Error| format!("{name}: {e}");
    let mut child = command.spawn().map_err(fail)?;
    let (stdout, stderr) = (child.stdout.take(), child.stderr.take());
    let complaints = std::thread::spawn(move || {
        let mut tail = String::new();
        for text in lines(stderr) {
            tail += &text;
            tail.push('\n');
            if tail.len() > 64_000 {
                let cut = (tail.len() - 32_000..).find(|&i| tail.is_char_boundary(i)).unwrap_or(0);
                tail.drain(..cut);
            }
        }
        tail
    });
    let mut kept = String::new();
    for text in lines(stdout) {
        line(&text);
        kept += &text;
        kept.push('\n');
    }
    let ok = child.wait().map_err(fail)?.success();
    Ok(Output { ok, stdout: kept, complaints: complaints.join().unwrap_or_default() })
}

/// Lines of a pipe; bytes that are not UTF-8 do not end the reading.
fn lines(pipe: Option<impl Read>) -> impl Iterator<Item = String> {
    pipe.map(BufReader::new).into_iter().flat_map(|reader| {
        reader.split(b'\n').map_while(Result::ok).map(|line| String::from_utf8_lossy(&line).trim_end_matches('\r').to_owned())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn checksums() {
        let list = format!("{}  yt-dlp\n{}  yt-dlp_linux\n", "a".repeat(64), "B".repeat(64));
        assert_eq!(checksum(&list, "yt-dlp_linux"), Ok("b".repeat(64)));
        assert!(checksum(&list, "yt-dlp_macos").is_err());
        assert_eq!(hash(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    }
}
