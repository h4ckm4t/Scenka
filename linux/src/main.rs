//! Scenka for Linux: animated wallpapers drawn live on Wayland desktops.

mod atlas;
mod doctor;
mod gpu;
mod render;
mod scenes;
mod wallpaper;

use std::io::Write;
use std::process::ExitCode;

const HELP: &str = "Scenka: animowane tapety dla COSMIC i innych pulpitów Wayland z wlr-layer-shell

  scenka run [SCENA[/WARIANT]] [--fps N] [--stats]   tapeta na wszystkich monitorach
  scenka list                                        sceny i warianty
  scenka render SCENA[/WARIANT] PLIK.png [--size 1920x800] [--time 20] [--scale 1]
                                                     jedna klatka do pliku
  scenka doctor                                      dane do diagnozy

Przykład: scenka run matrix/red";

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
            let scene = scenes::find(names.get(1).copied().unwrap_or("matrix"))?;
            wallpaper::run(&scene, number("--fps", 60.0)?.max(1.0) as u32, option("--stats").is_some())
        }
        Some("list") => {
            let mut text = String::new();
            for (manifest, _) in scenes::all() {
                text += &format!("{} ({})\n", manifest.id, manifest.title);
                for preset in &manifest.presets {
                    text += &format!("  {}/{}  {}\n", manifest.id, preset.id, preset.title);
                }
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
            render(name, path, size, number("--scale", 1.0)?.max(0.1), number("--time", 20.0)?)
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
            "--stats" => options.push((argument.clone(), String::new())),
            "--fps" | "--size" | "--time" | "--scale" => {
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

fn render(name: &str, path: &str, size: (i32, i32), scale: f32, time: f32) -> Result<(), String> {
    let scene = scenes::find(name)?;
    let gpu = gpu::Gpu::new(None)?;
    let mut renderer = render::Renderer::new(&gpu.gl, &scene)?;
    let pixels = render::picture(&gpu.gl, &mut renderer, size, scale, time)?;
    let file = std::fs::File::create(path).map_err(|e| format!("{path}: {e}"))?;
    let mut encoder = png::Encoder::new(std::io::BufWriter::new(file), size.0 as u32, size.1 as u32);
    encoder.set_color(png::ColorType::Rgb);
    encoder.write_header().and_then(|mut w| w.write_image_data(&pixels)).map_err(|e| format!("{path}: {e}"))
}
