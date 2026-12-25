//! Turns a link or a file into a scene of the library: downloads the video
//! (yt-dlp), cuts the fragment, makes a smooth loop and encodes it to H.264
//! (ffmpeg). The macOS app does the same in `VideoImporter.swift`.

use crate::scenes::{Fit, LibraryScene, Source};
use crate::{control, folders, tools};
use serde::Serialize;
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};

/// The best SDR video stream up to 4K; audio is not needed.
const FORMAT: &str = "bv*[height<=2160][dynamic_range=SDR]/bv*[height<=2160]/b[height<=2160]/b";
/// Longer videos have a fragment cut straight from the stream.
const FULL_DOWNLOAD_LIMIT: f64 = 300.0;
const MAX_FPS: f64 = 60.0;

pub struct Options {
    pub start: Option<f64>,
    pub end: Option<f64>,
    pub fit: Fit,
    /// Crossfade where the loop closes, in seconds; 0 is a hard cut.
    pub crossfade: f64,
    pub title: Option<String>,
}

pub enum Stage {
    Note(String),
    Downloading(f64),
    Encoding(f64),
}

type Progress<'a> = &'a mut dyn FnMut(Stage);

/// What yt-dlp says about a link.
#[derive(Serialize)]
pub struct Link {
    pub id: String,
    pub title: String,
    pub author: Option<String>,
    pub duration: Option<f64>,
    pub live: bool,
    pub page: String,
    pub site: String,
    pub thumbnail: Option<String>,
    #[serde(skip)]
    media: Option<String>,
    #[serde(skip)]
    headers: Vec<(String, String)>,
    #[serde(flatten)]
    shape: Shape,
}

#[derive(Serialize, Clone, Copy, Default)]
pub struct Shape {
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub fps: Option<f64>,
}

/// http or https with a host and no spaces. yt-dlp also gets links after `--`,
/// so none of them can be read as an option.
pub fn is_web(text: &str) -> bool {
    let rest = text.strip_prefix("https://").or(text.strip_prefix("http://"));
    let host = rest.and_then(|r| r.split(['/', '?', '#']).next()).unwrap_or("");
    !host.is_empty() && text.len() < 8192 && !text.contains(|c: char| c.is_whitespace() || c.is_control())
}

pub fn probe(link: &str, progress: Progress) -> Result<Link, String> {
    if !is_web(link) {
        return Err("to nie wygląda na link (https://…)".into());
    }
    tools::yt_dlp(&mut |text| progress(Stage::Note(text.into())))?;
    progress(Stage::Note("Sprawdzam link…".into()));
    let arguments = strings(&["--ignore-config", "-J", "--no-playlist", "--no-warnings", "-f", FORMAT, "--", link]);
    let output = tools::run("yt-dlp", &arguments, |_| ())?.check("yt-dlp")?;
    parse(&serde_json::from_str(&output.stdout).map_err(|e| format!("yt-dlp: {e}"))?, link)
}

fn parse(json: &Value, link: &str) -> Result<Link, String> {
    let text = |key: &str| json[key].as_str().map(str::to_owned);
    // Metadata comes from the site: only web addresses, never file:// or other schemes.
    let address = |key: &str| text(key).filter(|t| is_web(t));
    let id = text("id").ok_or("nie udało się odczytać informacji o filmie")?;
    Ok(Link {
        title: text("title").unwrap_or(id.clone()),
        id,
        author: text("uploader").or(text("channel")),
        duration: json["duration"].as_f64(),
        live: json["is_live"] == true || json["live_status"] == "is_live",
        page: address("webpage_url").unwrap_or(link.into()),
        site: text("extractor_key").or(text("extractor")).unwrap_or("web".into()).to_lowercase(),
        thumbnail: address("thumbnail"),
        media: address("url"),
        headers: json["http_headers"]
            .as_object()
            .into_iter()
            .flatten()
            .filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_owned())))
            .filter(|(k, v)| !k.contains(['\r', '\n']) && !v.contains(['\r', '\n']))
            .collect(),
        shape: Shape { width: json["width"].as_i64(), height: json["height"].as_i64(), fps: json["fps"].as_f64() },
    })
}

/// The same about a link or a file, before importing it.
pub fn inspect(what: &str, progress: Progress) -> Result<Link, String> {
    if is_web(what) {
        return probe(what, progress);
    }
    tools::ffmpeg()?;
    if !Path::new(what).is_file() {
        return Err(format!("to nie jest link ani plik: {what}"));
    }
    let (duration, shape) = measure(Path::new(what))?;
    let name = Path::new(what).file_stem().unwrap_or_default().to_string_lossy().into_owned();
    Ok(Link {
        id: name.clone(), title: name, author: None, duration: Some(duration), live: false, page: what.into(), site: "file".into(),
        thumbnail: None, media: None, headers: Vec::new(), shape,
    })
}

/// Adds a link or a file to the library and returns the new scene's id.
pub fn add(what: &str, options: &Options, progress: Progress) -> Result<String, String> {
    tools::ffmpeg()?;
    if is_web(what) {
        let link = probe(what, progress)?;
        add_link(&link, options, progress)
    } else {
        add_file(Path::new(what), options, progress)
    }
}

fn add_link(link: &Link, options: &Options, progress: Progress) -> Result<String, String> {
    if link.live {
        return Err("to transmisja na żywo, a wersja na Linuksa ich jeszcze nie odtwarza".into());
    }
    let work = Work::new()?;
    let start = options.start.unwrap_or(0.0);
    let wanted = match (options.end, link.duration) {
        (Some(end), Some(total)) => Some(end.min(total)),
        (end, total) => end.or(total),
    };
    let partial = start > 0.05 || matches!((wanted, link.duration), (Some(end), Some(total)) if end < total - 0.05);
    let input = match (&link.media, wanted) {
        (Some(media), Some(end)) if partial && link.duration.is_some_and(|d| d > FULL_DOWNLOAD_LIMIT) => {
            Input { path: media.clone(), headers: link.headers.clone(), start, length: length(start, end)?, shape: link.shape }
        }
        _ => {
            let file = download(&link.page, &work.0, progress)?;
            let (duration, shape) = measure(&file)?;
            let end = wanted.unwrap_or(duration).min(duration);
            Input { path: path_text(&file)?, headers: Vec::new(), start, length: length(start, end)?, shape }
        }
    };
    let end = start + input.length;
    let prefix = if link.site == "youtube" { "yt" } else { &link.site };
    let id = scene_id(prefix, &link.id, partial.then_some((start, end)));
    let source = Source {
        kind: link.site.clone(),
        url: Some(link.page.clone()),
        title: Some(link.title.clone()),
        author: link.author.clone(),
        start: partial.then_some(start),
        end: partial.then_some(end),
    };
    finish(&work, id, &link.title, &["film", &link.site], input, options, source, progress)
}

fn add_file(file: &Path, options: &Options, progress: Progress) -> Result<String, String> {
    let file = file.canonicalize().map_err(|e| format!("{}: {e}", file.display()))?;
    let (duration, shape) = measure(&file)?;
    let work = Work::new()?;
    let start = options.start.unwrap_or(0.0);
    let end = options.end.unwrap_or(duration).min(duration);
    let name = file.file_stem().unwrap_or_default().to_string_lossy().into_owned();
    let input = Input { path: path_text(&file)?, headers: Vec::new(), start, length: length(start, end)?, shape };
    let source = Source { kind: "file".into(), url: Some(input.path.clone()), title: Some(name.clone()), ..Default::default() };
    finish(&work, scene_id("file", &name, None), &name, &["film"], input, options, source, progress)
}

#[allow(clippy::too_many_arguments)]
fn finish(
    work: &Work, id: String, title: &str, tags: &[&str], input: Input, options: &Options, source: Source, progress: Progress,
) -> Result<String, String> {
    let folder = work.0.join(&id);
    fs::create_dir_all(&folder).map_err(|e| format!("{}: {e}", folder.display()))?;
    encode(&input, options.crossfade, &folder, progress)?;
    let scene = LibraryScene {
        schema: 1,
        id: id.clone(),
        title: options.title.clone().filter(|t| !t.trim().is_empty()).unwrap_or(title.into()),
        kind: "video".into(),
        entry: Some("video.mp4".into()),
        thumbnail: folder.join("thumb.jpg").is_file().then(|| "thumb.jpg".into()),
        tags: strings(tags),
        fit: Some(options.fit.into()),
        source: Some(source),
    };
    control::write(&folder.join("scene.json"), &serde_json::to_string_pretty(&scene).map_err(|e| e.to_string())?)?;

    // Into the library, in place of an older import of the same video.
    let target = folders::scenes().join(&id);
    let fail = |e: std::io::Error| format!("{}: {e}", target.display());
    fs::create_dir_all(folders::scenes()).map_err(fail)?;
    if target.exists() {
        fs::rename(&target, work.0.join("previous")).map_err(fail)?;
    }
    fs::rename(&folder, &target).map_err(fail)?;
    Ok(id)
}

/// Deletes a scene from the library.
pub fn remove(id: &str) -> Result<String, String> {
    let (scene, folder) = crate::scenes::library().into_iter().find(|(scene, _)| scene.id == id).ok_or(format!("w bibliotece nie ma „{id}”"))?;
    fs::remove_dir_all(&folder).map_err(|e| format!("{}: {e}", folder.display()))?;
    Ok(scene.title)
}

/// A folder for one import, deleted at its end. It lies next to the library,
/// so that the finished scene can simply be moved there.
struct Work(PathBuf);

impl Work {
    fn new() -> Result<Work, String> {
        let base = folders::imports();
        // Left behind by an import that was cancelled: its process is gone.
        for entry in fs::read_dir(&base).into_iter().flatten().flatten() {
            if !Path::new("/proc").join(entry.file_name()).exists() {
                let _ = fs::remove_dir_all(entry.path());
            }
        }
        let folder = base.join(std::process::id().to_string());
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir_all(&folder).map_err(|e| format!("{}: {e}", folder.display()))?;
        Ok(Work(folder))
    }
}

impl Drop for Work {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn download(link: &str, work: &Path, progress: Progress) -> Result<PathBuf, String> {
    progress(Stage::Downloading(0.0));
    let target = path_text(&work.join("source.%(ext)s"))?;
    let template = "download:SCENKA %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s";
    let arguments = strings(&[
        "--ignore-config", "--no-playlist", "--no-warnings", "--newline", "--no-mtime", "-f", FORMAT,
        "--progress-template", template, "-o", &target, "--", link,
    ]);
    tools::run("yt-dlp", &arguments, |line| {
        let Some(rest) = line.strip_prefix("SCENKA ") else { return };
        let numbers: Vec<Option<f64>> = rest.split(' ').map(|n| n.parse().ok()).collect();
        if let [Some(done), total, estimate] = numbers[..] {
            if let Some(total) = total.or(estimate).filter(|t| *t > 0.0) {
                progress(Stage::Downloading((done / total).min(1.0)));
            }
        }
    })?
    .check("yt-dlp")?;
    let mut files = fs::read_dir(work).map_err(|e| e.to_string())?.flatten().map(|e| e.path());
    files
        .find(|p| p.file_stem().is_some_and(|s| s == "source") && p.extension().is_some_and(|e| e != "part"))
        .ok_or("yt-dlp nie zostawił pobranego pliku".into())
}

/// Length in seconds and shape of a video file.
fn measure(file: &Path) -> Result<(f64, Shape), String> {
    let arguments = strings(&[
        "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height,r_frame_rate,avg_frame_rate,duration:format=duration",
        "-of", "json", &path_text(file)?,
    ]);
    let output = tools::run("ffprobe", &arguments, |_| ())?.check("ffprobe")?;
    let json: Value = serde_json::from_str(&output.stdout).map_err(|e| format!("ffprobe: {e}"))?;
    let stream = &json["streams"][0];
    let seconds = |value: &Value| value.as_str().and_then(|t| t.parse::<f64>().ok()).filter(|d| *d > 0.0);
    let duration = match (seconds(&stream["duration"]), seconds(&json["format"]["duration"])) {
        (Some(a), Some(b)) => a.min(b),
        (a, b) => a.or(b).ok_or(format!("{}: to nie jest film", file.display()))?,
    };
    let rate = |key: &str| {
        let (count, time) = stream[key].as_str()?.split_once('/')?;
        let rate = count.parse::<f64>().ok()? / time.parse::<f64>().ok()?;
        (rate > 1.0 && rate <= 1000.0).then_some(rate)
    };
    let shape = Shape {
        width: stream["width"].as_i64(),
        height: stream["height"].as_i64(),
        fps: rate("avg_frame_rate").or_else(|| rate("r_frame_rate")),
    };
    Ok((duration, shape))
}

struct Input {
    path: String,
    headers: Vec<(String, String)>,
    start: f64,
    length: f64,
    shape: Shape,
}

impl Input {
    /// ffmpeg's options up to and including `-i`, for at most `seconds`.
    fn arguments(&self, seconds: f64) -> Vec<String> {
        let mut list = Vec::new();
        if is_web(&self.path) {
            if !self.headers.is_empty() {
                list.push("-headers".into());
                list.push(self.headers.iter().map(|(k, v)| format!("{k}: {v}\r\n")).collect());
            }
            list.extend(strings(&["-reconnect", "1", "-reconnect_streamed", "1", "-reconnect_delay_max", "5"]));
        }
        if self.start > 0.0 {
            list.extend(["-ss".into(), number(self.start)]);
        }
        // `file:` keeps a name such as "a:b.mp4" from being read as a protocol.
        let path = if is_web(&self.path) { self.path.clone() } else { format!("file:{}", self.path) };
        list.extend(["-t".into(), number(seconds), "-i".into(), path]);
        list
    }
}

fn encode(input: &Input, crossfade: f64, folder: &Path, progress: Progress) -> Result<(), String> {
    progress(Stage::Encoding(0.0));
    let fps = output_fps(input.shape.fps);
    let (width, height) = (input.shape.width.unwrap_or(1920), input.shape.height.unwrap_or(1080));
    let crop = bars(input, width, height);
    let (w, h) = crop.map_or((width, height), |c| (c.width, c.height));
    let (w, h) = output_size(w, h);
    let length = input.length;
    let fade = if crossfade > 0.0 && length >= 4.0 { crossfade.min(length / 4.0) } else { 0.0 };
    let total = length - fade;

    let mut graph = format!("[0:v]fps={},", number(fps));
    if let Some(c) = crop {
        graph += &format!("crop={}:{}:{}:{},", c.width, c.height, c.x, c.y);
    }
    graph += &format!("scale={w}:{h}:flags=lanczos,format=yuv420p,setsar=1");
    if fade > 0.0 {
        // The loop starts `fade` seconds in and ends by fading into the first
        // `fade` seconds, so its last frame leads into its first.
        let (fade, end, offset) = (number(fade), number(length), number(length - 2.0 * fade));
        graph += &format!(
            ",split=2[a][b];[a]trim=start={fade}:end={end},setpts=PTS-STARTPTS[main];\
             [b]trim=start=0:end={fade},setpts=PTS-STARTPTS[head];\
             [main][head]xfade=transition=fade:duration={fade}:offset={offset},format=yuv420p[v]"
        );
    } else {
        graph += &format!(",trim=start=0:end={},setpts=PTS-STARTPTS[v]", number(length));
    }

    let video = path_text(&folder.join("video.mp4"))?;
    let mut arguments = strings(&["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"]);
    arguments.extend(input.arguments(length));
    arguments.extend(strings(&["-filter_complex", &graph, "-map", "[v]"]));
    arguments.extend(encoder());
    arguments.extend(strings(&["-g", &format!("{:.0}", fps * 2.0), "-an", "-movflags", "+faststart", &video]));
    tools::run("ffmpeg", &arguments, |line| {
        if let Some(done) = line.strip_prefix("out_time_us=").and_then(|t| t.parse::<f64>().ok()) {
            progress(Stage::Encoding((done / 1e6 / total).clamp(0.0, 1.0)));
        }
    })?
    .check("ffmpeg")?;

    let thumbnail = path_text(&folder.join("thumb.jpg"))?;
    let arguments = strings(&[
        "-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-ss", &number(total * 0.3), "-i", &video,
        "-frames:v", "1", "-vf", "scale=960:-2", "-q:v", "3", &thumbnail,
    ]);
    tools::run("ffmpeg", &arguments, |_| ())?;
    Ok(())
}

/// The graphics card when it can encode, else the processor.
fn encoder() -> Vec<String> {
    let test = strings(&[
        "-hide_banner", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=s=640x360:d=0.2",
        "-pix_fmt", "yuv420p", "-c:v", "h264_nvenc", "-f", "null", "-",
    ]);
    if tools::run("ffmpeg", &test, |_| ()).is_ok_and(|output| output.ok) {
        strings(&["-c:v", "h264_nvenc", "-preset", "p5", "-rc", "vbr", "-cq", "20", "-b:v", "0", "-maxrate", "80M", "-bufsize", "160M"])
    } else {
        strings(&["-c:v", "libx264", "-preset", "fast", "-crf", "18"])
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Crop {
    width: i64,
    height: i64,
    x: i64,
    y: i64,
}

/// Black bars burnt into the picture, looked for in up to a minute of the clip.
fn bars(input: &Input, width: i64, height: i64) -> Option<Crop> {
    let mut arguments = strings(&["-hide_banner", "-nostdin", "-nostats"]);
    arguments.extend(input.arguments(input.length.min(60.0)));
    arguments.extend(strings(&["-vf", "fps=2,cropdetect=limit=16:round=2:reset=0", "-an", "-f", "null", "-"]));
    let output = tools::run("ffmpeg", &arguments, |_| ()).ok().filter(|o| o.ok)?;
    let found = output.complaints.lines().rev().find_map(|line| line.split(' ').rev().find_map(|word| word.strip_prefix("crop=")))?;
    let numbers: Vec<i64> = found.split(':').filter_map(|n| n.parse().ok()).collect();
    let [w, h, x, y] = numbers[..] else { return None };
    accepted_crop(Crop { width: w, height: h, x, y }, width, height)
}

/// Only symmetric bars that take at least 2% of the frame count: a dark sky at
/// the top is not a letterbox.
fn accepted_crop(found: Crop, width: i64, height: i64) -> Option<Crop> {
    if found.width <= width / 4 || found.height <= height / 4 {
        return None;
    }
    let (w, h) = (width as f64, height as f64);
    let wide = (height - found.height) as f64 >= 0.02 * h;
    let tall = (width - found.width) as f64 >= 0.02 * w;
    let skew_y = (2 * found.y + found.height - height).abs() as f64;
    let skew_x = (2 * found.x + found.width - width).abs() as f64;
    if !(wide || tall) || skew_y > 0.015 * h || skew_x > 0.015 * w {
        return None;
    }
    // Keep the picture whole in the direction where the bars are not real.
    let (width, x) = if tall { (found.width, found.x) } else { (width, 0) };
    let (height, y) = if wide { (found.height, found.y) } else { (height, 0) };
    Some(Crop { width, height, x, y })
}

fn output_fps(source: Option<f64>) -> f64 {
    let Some(source) = source.filter(|s| *s > 1.0) else { return 30.0 };
    // 240 → 60, 120 → 60, 100 → 50: every n-th frame.
    let divisor = (1..).map(f64::from).find(|d| source / d <= MAX_FPS + 0.5).unwrap_or(1.0);
    (source / divisor * 1000.0).round() / 1000.0
}

/// At most 3840 px (4K) on the long side, and both sides even.
fn output_size(width: i64, height: i64) -> (i64, i64) {
    let scale = (3840.0 / width.max(height).max(1) as f64).min(1.0);
    let even = |side: i64| ((side as f64 * scale / 2.0).round() as i64 * 2).max(2);
    (even(width), even(height))
}

fn scene_id(prefix: &str, base: &str, range: Option<(f64, f64)>) -> String {
    let clean = |text: &str| {
        let plain: String = text.chars().map(|c| match c {
            'ą' => 'a', 'ć' => 'c', 'ę' => 'e', 'ł' => 'l', 'ń' => 'n', 'ó' => 'o', 'ś' => 's', 'ź' | 'ż' => 'z',
            'Ą' => 'A', 'Ć' => 'C', 'Ę' => 'E', 'Ł' => 'L', 'Ń' => 'N', 'Ó' => 'O', 'Ś' => 'S', 'Ź' | 'Ż' => 'Z',
            c if c.is_ascii_alphanumeric() || c == '_' => c,
            _ => '-',
        }).collect();
        plain.split('-').filter(|part| !part.is_empty()).collect::<Vec<_>>().join("-")
    };
    let mut name = clean(base);
    if name.is_empty() {
        // A title in another script: still a different id for every title.
        name = format!("{:08x}", base.bytes().fold(0x811c_9dc5_u32, |h, b| (h ^ u32::from(b)).wrapping_mul(0x0100_0193)));
    }
    let end = range.map(|(a, b)| format!("-{}-{}", a as i64, b.round() as i64)).unwrap_or_default();
    let mut id = format!("{}-{name}", clean(prefix));
    id.truncate(80 - end.len().min(40));
    id + &end
}

/// `83`, `1:23`, `1:02:03`, `1:23.5`
pub fn time(text: &str) -> Option<f64> {
    let parts: Vec<&str> = text.trim().split(':').collect();
    if parts.len() > 3 {
        return None;
    }
    parts.iter().try_fold(0.0, |total, part| {
        let value: f64 = part.replace(',', ".").parse().ok()?;
        (value.is_finite() && value >= 0.0).then_some(total * 60.0 + value)
    })
}

fn length(start: f64, end: f64) -> Result<f64, String> {
    if end > start { Ok(end - start) } else { Err("koniec fragmentu musi być po jego początku i w granicach filmu".into()) }
}

fn number(value: f64) -> String {
    format!("{value:.3}")
}

fn path_text(path: &Path) -> Result<String, String> {
    path.to_str().map(str::to_owned).ok_or(format!("{}: nazwa pliku nie jest w UTF-8", path.display()))
}

fn strings(list: &[&str]) -> Vec<String> {
    list.iter().map(|text| text.to_string()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links() {
        assert!(is_web("https://www.youtube.com/watch?v=abc"));
        for bad in ["--exec=x", "file:///etc/passwd", "https://", "https:///x", "https://a b", "film.mp4", "https://a\n"] {
            assert!(!is_web(bad), "{bad}");
        }
    }

    #[test]
    fn times() {
        assert_eq!(time("83"), Some(83.0));
        assert_eq!(time("1:23,5"), Some(83.5));
        assert_eq!(time("1:02:03"), Some(3723.0));
        for bad in ["", "a", "-1", "1:2:3:4", "nan", "inf"] {
            assert_eq!(time(bad), None, "{bad}");
        }
    }

    #[test]
    fn ids() {
        assert_eq!(scene_id("yt", "d-Zd_J", Some((1.0, 21.6))), "yt-d-Zd_J-1-22");
        assert_eq!(scene_id("file", "Żółta łódź (4K)", None), "file-Zolta-lodz-4K");
        assert_ne!(scene_id("file", "日本", None), scene_id("file", "東京", None));
        assert!(scene_id("file", &"x".repeat(300), Some((1.0, 2.0))).len() <= 80);
        assert_eq!(scene_id("file", "../../etc", None), "file-etc");
    }

    #[test]
    fn sizes_and_rates() {
        assert_eq!(output_size(7680, 4320), (3840, 2160));
        assert_eq!(output_size(1921, 1079), (1922, 1080));
        assert_eq!(output_fps(Some(240.0)), 60.0);
        assert_eq!(output_fps(Some(100.0)), 50.0);
        assert_eq!(output_fps(Some(23.976)), 23.976);
        assert_eq!(output_fps(None), 30.0);
    }

    #[test]
    fn crops() {
        let letterbox = Crop { width: 1920, height: 800, x: 0, y: 140 };
        assert_eq!(accepted_crop(letterbox, 1920, 1080), Some(letterbox));
        let sky = Crop { width: 1920, height: 800, x: 0, y: 280 };
        assert_eq!(accepted_crop(sky, 1920, 1080), None);
        assert_eq!(accepted_crop(Crop { width: 1916, height: 800, x: 2, y: 140 }, 1920, 1080), Some(letterbox));
    }
}
