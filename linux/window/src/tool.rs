//! Talks to the `scenka` program.

use cosmic::dialog::file_chooser::{self, FileFilter};
use cosmic::iced::futures::{SinkExt, Stream};
use cosmic::widget::image::Handle;
use serde::Deserialize;
use std::path::PathBuf;
use std::process::Stdio;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::process::Command;

/// The answer of `scenka state`.
#[derive(Clone, Debug, Default, Deserialize)]
pub struct State {
    pub running: bool,
    pub scene: Option<String>,
    pub autostart: bool,
    pub cards: Vec<Card>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Card {
    pub id: String,
    pub title: String,
    pub group: String,
    pub video: bool,
    thumbnail: Option<PathBuf>,
    #[serde(skip)]
    pub picture: Option<Handle>,
}

/// The answer of `scenka info`.
#[derive(Clone, Debug, Deserialize)]
pub struct Found {
    pub title: String,
    author: Option<String>,
    pub duration: Option<f64>,
    pub live: bool,
    width: Option<i64>,
    height: Option<i64>,
    /// The address it is about.
    #[serde(skip)]
    pub asked: String,
}

impl Found {
    pub fn describe(&self) -> String {
        let size = self.width.zip(self.height).map(|(w, h)| format!("{w}×{h}"));
        [self.author.clone(), self.duration.map(clock), size].into_iter().flatten().collect::<Vec<_>>().join(" · ")
    }
}

pub enum Order {
    Show(String),
    Stop,
    Autostart(bool),
    Remove(String),
}

#[derive(Clone, Debug)]
pub enum Step {
    /// Its words, and how far it is (0 to 1) when it knows.
    Working(String, Option<f32>),
    Finished(Result<(), String>),
}

/// Pictures of the bundled animations, drawn once by `scenka render`.
const PICTURES: [(&str, &[u8]); 11] = [
    ("matrix-metal/classic", include_bytes!("../thumbs/matrix-metal-classic.jpg")),
    ("matrix-metal/red", include_bytes!("../thumbs/matrix-metal-red.jpg")),
    ("matrix-metal/blue", include_bytes!("../thumbs/matrix-metal-blue.jpg")),
    ("matrix-metal/gold", include_bytes!("../thumbs/matrix-metal-gold.jpg")),
    ("matrix-metal/violet", include_bytes!("../thumbs/matrix-metal-violet.jpg")),
    ("matrix-metal/binary", include_bytes!("../thumbs/matrix-metal-binary.jpg")),
    ("matrix-metal/storm", include_bytes!("../thumbs/matrix-metal-storm.jpg")),
    ("matrix-metal/calm", include_bytes!("../thumbs/matrix-metal-calm.jpg")),
    ("soft-motion/lagoon", include_bytes!("../thumbs/soft-motion-lagoon.jpg")),
    ("soft-motion/ember", include_bytes!("../thumbs/soft-motion-ember.jpg")),
    ("soft-motion/aurora", include_bytes!("../thumbs/soft-motion-aurora.jpg")),
];

fn scenka() -> Command {
    let beside = std::env::current_exe().ok().map(|path| path.with_file_name("scenka")).filter(|path| path.is_file());
    let mut command = Command::new(beside.unwrap_or("scenka".into()));
    // Dropping the future (the user cancelled) also ends the program.
    command.stdin(Stdio::null()).kill_on_drop(true);
    command
}

/// The program's answer, or what it complained about.
async fn ask(arguments: &[&str]) -> Result<String, String> {
    let output = scenka().args(arguments).output().await.map_err(|e| format!("Nie da się uruchomić programu scenka: {e}"))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).into_owned())
    } else {
        Err(complaint(&output.stderr))
    }
}

/// The last thing said by `scenka` itself; drivers may write to stderr too.
fn complaint(stderr: &[u8]) -> String {
    let text = String::from_utf8_lossy(stderr);
    match text.rfind("Scenka: ") {
        Some(start) => text[start + "Scenka: ".len()..].trim().to_owned(),
        None => "Program scenka zakończył się błędem.".into(),
    }
}

pub async fn state() -> Result<State, String> {
    let mut state: State = serde_json::from_str(&ask(&["state"]).await?).map_err(|e| e.to_string())?;
    for card in &mut state.cards {
        card.picture = match &card.thumbnail {
            Some(file) => tokio::fs::read(file).await.ok().map(Handle::from_bytes),
            None => PICTURES.iter().find(|(id, _)| *id == card.id).map(|(_, data)| Handle::from_bytes(*data)),
        };
    }
    Ok(state)
}

pub async fn run(order: Order) -> Result<(), String> {
    let result = match &order {
        Order::Show(id) => ask(&["set", id]).await,
        Order::Stop => ask(&["stop"]).await,
        Order::Autostart(on) => ask(&["autostart", if *on { "on" } else { "off" }]).await,
        Order::Remove(id) => ask(&["remove", id]).await,
    };
    result.map(|_| ())
}

pub async fn look(address: String) -> Result<Found, String> {
    let mut found: Found = serde_json::from_str(&ask(&["info", &address]).await?).map_err(|e| e.to_string())?;
    found.asked = address;
    Ok(found)
}

/// Runs `scenka add …` and passes on what it says.
pub fn import(arguments: Vec<String>) -> impl Stream<Item = Step> {
    cosmic::iced::stream::channel(16, async move |mut out| {
        let result = async {
            let mut child = scenka().args(arguments).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
            let (stdout, stderr) = (child.stdout.take(), child.stderr.take());
            let complaints = tokio::spawn(async move {
                let mut text = Vec::new();
                if let Some(mut stderr) = stderr {
                    let _ = stderr.read_to_end(&mut text).await;
                }
                text
            });
            if let Some(stdout) = stdout {
                let mut lines = BufReader::new(stdout).lines();
                while let Ok(Some(line)) = lines.next_line().await {
                    let part = percent(&line);
                    let _ = out.send(Step::Working(line, part)).await;
                }
            }
            let status = child.wait().await.map_err(|e| e.to_string())?;
            if status.success() { Ok(()) } else { Err(complaint(&complaints.await.unwrap_or_default())) }
        }
        .await;
        let _ = out.send(Step::Finished(result)).await;
    })
}

/// "Koduję 42%" is 0.42.
fn percent(line: &str) -> Option<f32> {
    line.strip_suffix('%')?.rsplit(' ').next()?.parse::<f32>().ok().map(|value| value / 100.0)
}

pub fn clock(seconds: f64) -> String {
    let s = seconds.round() as u64;
    if s >= 3600 { format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60) } else { format!("{}:{:02}", s / 60, s % 60) }
}

pub async fn pick_file() -> Option<PathBuf> {
    let mut filter = FileFilter::new("Filmy");
    for pattern in ["*.mp4", "*.mov", "*.mkv", "*.webm", "*.m4v", "*.avi", "*.gif"] {
        filter = filter.glob(pattern);
    }
    let dialog = file_chooser::open::Dialog::new().title("Wybierz film").filter(filter);
    dialog.open_file().await.ok()?.url().to_file_path().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_of_the_import() {
        assert_eq!(percent("Koduję 42%"), Some(0.42));
        assert_eq!(percent("Sprawdzam link…"), None);
        assert_eq!(complaint(b"libEGL warning: x\nScenka: brakuje ffmpeg\n"), "brakuje ffmpeg");
        assert_eq!(clock(3723.4), "1:02:03");
    }
}
