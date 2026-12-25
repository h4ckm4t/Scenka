//! Scenka for Linux: animated wallpapers drawn live on Wayland desktops.

mod atlas;
mod control;
mod doctor;
mod folders;
mod gpu;
mod import;
mod painter;
mod player;
mod render;
mod scenes;
mod tools;
mod video;
mod wallpaper;

use scenes::Content;
use std::io::Write;
use std::process::ExitCode;

const HELP: &str = "Scenka: animowane tapety dla COSMIC i innych pulpitów Wayland z wlr-layer-shell

  scenka set SCENA          pokaż scenę i zapamiętaj ją (tapeta działa w tle)
  scenka stop               wyłącz tapetę
  scenka add LINK|PLIK      dodaj film z YouTube i innych stron albo z dysku
      [--from 1:23] [--to 1:45] [--title TYTUŁ] [--set]
      [--fit fill|whole]    wypełnij ekran albo cały kadr na rozmytym tle
      [--anchor 0.5]        która część kadru zostaje: 0 góra/lewa, 1 dół/prawa
      [--crossfade 1]       przenikanie na łączeniu pętli, w sekundach
  scenka remove FILM        usuń film z biblioteki
  scenka list               animacje i filmy w bibliotece
  scenka autostart on|off   uruchamianie przy logowaniu
  scenka doctor             dane do diagnozy

SCENA to animacja z wariantem (matrix/red, soft-motion/ember), film z biblioteki
albo plik wideo.

Do testów:
  scenka run [SCENA] [--fps N] [--stats]             tapeta w tym terminalu
  scenka render SCENA PLIK.png [--size 1920x800] [--time 20] [--scale 1]";

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    match command(&arguments) {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("Scenka: {message}");
            ExitCode::FAILURE
        }
    }
}

fn command(arguments: &[String]) -> Result<(), String> {
    let (options, names) = split(arguments)?;
    let option = |key: &str| options.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str());
    let number = |key: &str, default: f32| match option(key) {
        Some(text) => text.parse::<f32>().ok().filter(|v| v.is_finite() && *v >= 0.0).ok_or(format!("{key}: zła liczba „{text}”")),
        None => Ok(default),
    };
    match names.first().copied() {
        Some("run") => {
            // The remembered scene may be gone, e.g. a file on a disk that is not plugged in.
            let remembered = control::Config::load().scene.filter(|name| scenes::open(name).is_ok());
            let name = names.get(1).copied().or(remembered.as_deref()).unwrap_or("matrix");
            wallpaper::run(name, number("--fps", 60.0)?.max(1.0) as u32, option("--stats").is_some())
        }
        Some("set") => {
            let name = names.get(1).ok_or("podaj scenę, np. scenka set matrix/red (lista: scenka list)")?;
            println!("Na pulpicie: {}", control::set(name)?);
            Ok(())
        }
        Some("add") => {
            let [_, what] = names[..] else { return Err("podaj jeden link albo plik, np. scenka add https://…".into()) };
            let moment = |key: &str| match option(key) {
                Some(text) => import::time(text).map(Some).ok_or(format!("{key}: zły czas „{text}” (np. 1:23)")),
                None => Ok(None),
            };
            let whole = match option("--fit") {
                None | Some("fill") => false,
                Some("whole") => true,
                Some(other) => return Err(format!("--fit: „{other}” to nie fill ani whole")),
            };
            let anchor = number("--anchor", 0.5)?.min(1.0);
            let choices = import::Options {
                start: moment("--from")?,
                end: moment("--to")?,
                fit: scenes::Fit { whole, x: anchor, y: anchor },
                crossfade: number("--crossfade", 1.0)?.into(),
                title: option("--title").map(str::to_owned),
            };
            let id = import::add(what, &choices, &mut report())?;
            println!("Dodane: {id}");
            if option("--set").is_some() {
                println!("Na pulpicie: {}", control::set(&id)?);
            }
            Ok(())
        }
        // These two are for the library window: all its cards and switches, and
        // what is behind a link or in a file before importing it.
        Some("state") => {
            println!("{}", control::state());
            Ok(())
        }
        Some("info") => {
            let what = names.get(1).ok_or("podaj link albo plik")?;
            let found = import::inspect(what, &mut |_| ())?;
            println!("{}", serde_json::to_string(&found).map_err(|e| e.to_string())?);
            Ok(())
        }
        Some("remove") => {
            let id = names.get(1).ok_or("podaj film, np. scenka remove yt-… (lista: scenka list)")?;
            println!("Usunięte: {}", import::remove(id)?);
            // Not the video that was just deleted, neither now nor after the next login.
            if control::Config::load().scene.as_deref() == Some(*id) {
                match control::send("status") {
                    Some(_) => control::set("matrix").map(drop)?,
                    None => control::Config::default().save()?,
                }
            }
            Ok(())
        }
        Some("stop") => {
            match control::send("stop") {
                Some(answer) => answer.map(|_| println!("Tapeta wyłączona")),
                None => Err("tapeta nie działa".into()),
            }
        }
        Some("status") => {
            match control::send("status") {
                Some(answer) => println!("Na pulpicie: {}", answer?),
                None => println!("Tapeta nie działa"),
            }
            println!("Przy logowaniu: {}", if control::autostart_is_on() { "tak" } else { "nie" });
            Ok(())
        }
        Some("autostart") => match names.get(1).copied() {
            Some(choice @ ("on" | "off")) => control::autostart(choice == "on"),
            _ => Err("scenka autostart on albo off".into()),
        },
        Some("list") => {
            let mut text = String::new();
            for (manifest, _) in scenes::all() {
                text += &format!("{}\n", manifest.title);
                for preset in &manifest.presets {
                    text += &format!("  {}/{}  {}\n", manifest.id, preset.id, preset.title);
                }
            }
            let library = scenes::library();
            if !library.is_empty() {
                text += "Filmy\n";
            }
            for (scene, _) in library {
                text += &format!("  {}  {}\n", scene.id, scene.title);
            }
            // Not println!: it panics when the reader stops early (`scenka list | head`).
            let _ = std::io::stdout().write_all(text.as_bytes());
            Ok(())
        }
        Some("render") => {
            let [_, name, path] = names[..] else { return Err("podaj scenę i plik, np. scenka render matrix obraz.png".into()) };
            let size = option("--size").unwrap_or("1920x800");
            let size = size
                .split_once('x')
                .and_then(|(w, h)| Some((w.parse::<i32>().ok()?, h.parse::<i32>().ok()?)))
                .filter(|(w, h)| (1..=8192).contains(w) && (1..=8192).contains(h))
                .ok_or(format!("--size: zły rozmiar „{size}”"))?;
            let fit = scenes::Fit { whole: option("--fit") == Some("whole"), ..Default::default() };
            render(name, path, size, number("--scale", 1.0)?.max(0.1), number("--time", 20.0)?, fit)
        }
        Some("doctor") => {
            doctor::run();
            Ok(())
        }
        None | Some("help" | "--help" | "-h") => {
            println!("{HELP}");
            Ok(())
        }
        Some(other) => Err(format!("nieznane polecenie „{other}”\n\n{HELP}")),
    }
}

/// Splits `--key value` pairs from the other arguments; `--stats` takes no value.
#[allow(clippy::type_complexity)]
fn split(arguments: &[String]) -> Result<(Vec<(String, String)>, Vec<&str>), String> {
    let (mut options, mut names) = (Vec::new(), Vec::new());
    let mut rest = arguments.iter();
    while let Some(argument) = rest.next() {
        match argument.as_str() {
            "--stats" | "--set" => options.push((argument.clone(), String::new())),
            "--fps" | "--size" | "--time" | "--scale" | "--fit" | "--from" | "--to" | "--title" | "--anchor" | "--crossfade" => {
                let value = rest.next().ok_or(format!("{argument}: brakuje wartości"))?;
                options.push((argument.clone(), value.clone()));
            }
            "--help" => names.push("help"),
            other if other.starts_with("--") => return Err(format!("nieznana opcja {other}")),
            other => names.push(other),
        }
    }
    Ok((options, names))
}

/// Shows how an import is going: every percent once, on its own line, which is
/// also easy to read for the library window.
fn report() -> impl FnMut(import::Stage) {
    let mut last = String::new();
    move |stage| {
        let text = match stage {
            import::Stage::Note(text) => text,
            import::Stage::Downloading(part) => format!("Pobieram {:.0}%", part * 100.0),
            import::Stage::Encoding(part) => format!("Koduję {:.0}%", part * 100.0),
        };
        if text != last {
            // Not println!: a closed window must not turn into a crash here.
            let _ = writeln!(std::io::stdout(), "{text}");
            last = text;
        }
    }
}

fn render(name: &str, path: &str, size: (i32, i32), scale: f32, time: f32, fit: scenes::Fit) -> Result<(), String> {
    let mut content = scenes::open(name)?;
    if let Content::Video(video) = &mut content {
        video.fit.whole |= fit.whole;
    }
    let gpu = gpu::Gpu::new(None)?;
    let mut painter = painter::Painter::new(&gpu.gl, &content)?;
    painter.refresh(&gpu.gl)?;
    let pixels = render::picture(&gpu.gl, size, |target| painter.draw(&gpu.gl, Some(target), size, scale, time))?;
    let file = std::fs::File::create(path).map_err(|e| format!("{path}: {e}"))?;
    let mut encoder = png::Encoder::new(std::io::BufWriter::new(file), size.0 as u32, size.1 as u32);
    encoder.set_color(png::ColorType::Rgb);
    encoder.write_header().and_then(|mut w| w.write_image_data(&pixels)).map_err(|e| format!("{path}: {e}"))
}
