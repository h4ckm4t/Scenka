//! Scenes: the bundled animations and the user's videos. Both are described by
//! the same `scene.json` as in the macOS app; only the shaders are separate.

use crate::folders;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::path::{Path, PathBuf};

#[derive(Deserialize)]
pub struct Manifest {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub fps: Option<u32>,
    #[serde(default, rename = "renderScale")]
    pub render_scale: Option<f32>,
    #[serde(default)]
    pub metal: Option<GpuOptions>,
    #[serde(default)]
    pub params: Vec<Param>,
    #[serde(default, rename = "defaultPreset")]
    pub default_preset: Option<String>,
    #[serde(default)]
    pub presets: Vec<Preset>,
}

#[derive(Deserialize)]
pub struct GpuOptions {
    #[serde(default, rename = "glyphAtlas")]
    pub glyph_atlas: Option<AtlasOptions>,
    #[serde(default)]
    pub bloom: Option<BloomOptions>,
}

#[derive(Deserialize)]
pub struct AtlasOptions {
    #[serde(rename = "setParam")]
    pub set_param: Option<String>,
    #[serde(rename = "cellAspect")]
    pub cell_aspect: Option<f32>,
}

#[derive(Deserialize)]
pub struct BloomOptions {
    #[serde(rename = "strengthParam")]
    pub strength_param: Option<String>,
    pub sigma: Option<f32>,
    pub downsample: Option<u32>,
}

#[derive(Deserialize)]
pub struct Param {
    pub key: String,
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default)]
    pub options: Vec<String>,
    #[serde(default)]
    pub default: Value,
}

#[derive(Deserialize)]
pub struct Preset {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub values: HashMap<String, Value>,
}

/// A scene with one preset chosen: everything the renderer needs.
pub struct Scene {
    pub manifest: Manifest,
    pub shader: &'static str,
    pub preset: String,
    values: HashMap<String, Value>,
}

const BUNDLED: [(&str, &str); 2] = [
    (
        include_str!("../../Resources/Scenes/matrix-metal/scene.json"),
        include_str!("../shaders/matrix.glsl"),
    ),
    (
        include_str!("../../Resources/Scenes/soft-motion/scene.json"),
        include_str!("../shaders/soft-motion.glsl"),
    ),
];

/// What is on the desktop.
pub enum Content {
    Animation(Scene),
    Video(Video),
}

pub struct Video {
    pub title: String,
    pub path: PathBuf,
    pub fit: Fit,
}

/// How a video meets a screen of another shape.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Fit {
    /// The whole frame over a blurred background, instead of a filled screen.
    pub whole: bool,
    /// Which part stays when the screen is filled: 0 left/top, 1 right/bottom.
    pub x: f32,
    pub y: f32,
}

/// The same choices as they are written in `scene.json`.
#[derive(Serialize, Deserialize, Clone)]
pub struct FitJson {
    #[serde(default)]
    pub mode: String,
    #[serde(default = "middle", rename = "anchorX")]
    pub anchor_x: f32,
    #[serde(default = "middle", rename = "anchorY")]
    pub anchor_y: f32,
}

fn middle() -> f32 {
    0.5
}

impl Default for Fit {
    fn default() -> Fit {
        Fit { whole: false, x: 0.5, y: 0.5 }
    }
}

impl From<&FitJson> for Fit {
    fn from(json: &FitJson) -> Fit {
        Fit { whole: json.mode == "fitBlur", x: json.anchor_x.clamp(0.0, 1.0), y: json.anchor_y.clamp(0.0, 1.0) }
    }
}

impl From<Fit> for FitJson {
    fn from(fit: Fit) -> FitJson {
        FitJson { mode: if fit.whole { "fitBlur" } else { "fill" }.into(), anchor_x: fit.x, anchor_y: fit.y }
    }
}

/// A scene folder of the user's library (`scene.json`, the video, a thumbnail).
#[derive(Serialize, Deserialize)]
pub struct LibraryScene {
    pub schema: u32,
    pub id: String,
    pub title: String,
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub entry: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thumbnail: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tags: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fit: Option<FitJson>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<Source>,
}

/// Where a video came from.
#[derive(Serialize, Deserialize, Default)]
pub struct Source {
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end: Option<f64>,
}

/// The videos in the library, newest first.
pub fn library() -> Vec<(LibraryScene, PathBuf)> {
    let mut found: Vec<_> = std::fs::read_dir(folders::scenes())
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| {
            let folder = entry.path();
            let changed = std::fs::metadata(folder.join("scene.json")).and_then(|m| m.modified()).ok()?;
            Some((read(&folder)?, folder, changed))
        })
        .collect();
    found.sort_by_key(|(.., changed)| std::cmp::Reverse(*changed));
    found.into_iter().map(|(scene, folder, _)| (scene, folder)).collect()
}

/// A folder of the library, if this version can play it.
fn read(folder: &Path) -> Option<LibraryScene> {
    let scene: LibraryScene = serde_json::from_slice(&std::fs::read(folder.join("scene.json")).ok()?).ok()?;
    let entry = scene.entry.as_deref()?;
    // The folder decides the name; the file must lie in it.
    let usable = scene.kind == "video" && folder.file_name()?.to_str()? == scene.id && is_plain(entry) && folder.join(entry).is_file();
    usable.then_some(scene)
}

/// A bare file name: no folders, no way out of the scene's own folder.
fn is_plain(name: &str) -> bool {
    Path::new(name).file_name().is_some_and(|f| f == name)
}

/// Finds what `name` means: `animation[/preset]`, a scene of the library, or a video file.
pub fn open(name: &str) -> Result<Content, String> {
    let id = name.split('/').next().unwrap_or(name);
    if id == "matrix" || all().iter().any(|(m, _)| m.id == id) {
        return find(name).map(Content::Animation);
    }
    if is_plain(name) {
        let folder = folders::scenes().join(name);
        if let Some(scene) = read(&folder) {
            let path = folder.join(scene.entry.unwrap_or_default());
            return Ok(Content::Video(Video { title: scene.title, path, fit: scene.fit.as_ref().map(Fit::from).unwrap_or_default() }));
        }
    }
    let path = Path::new(name);
    if path.is_file() {
        let title = path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
        return Ok(Content::Video(Video { title, path: path.to_owned(), fit: Fit::default() }));
    }
    Err(format!("nie ma sceny ani pliku „{name}” (lista: scenka list)"))
}

impl Content {
    pub fn title(&self) -> String {
        match self {
            Content::Animation(scene) => {
                let preset = scene.manifest.presets.iter().find(|p| p.id == scene.preset).map_or("", |p| &p.title);
                format!("{} / {preset}", scene.manifest.title)
            }
            Content::Video(video) => video.title.clone(),
        }
    }
}

pub fn all() -> Vec<(Manifest, &'static str)> {
    BUNDLED
        .iter()
        .map(|(json, shader)| {
            let mut manifest: Manifest = serde_json::from_str(json).expect("bundled scene.json");
            // "Matrix (Metal)": the Mac has another one, drawn by a web page.
            manifest.title = manifest.title.replace(" (Metal)", "");
            (manifest, *shader)
        })
        .collect()
}

/// `name` is `scene` or `scene/preset`; "matrix" is short for "matrix-metal".
pub fn find(name: &str) -> Result<Scene, String> {
    let (id, preset) = match name.split_once('/') {
        Some((id, preset)) => (id, Some(preset)),
        None => (name, None),
    };
    let id = if id == "matrix" { "matrix-metal" } else { id };
    let (manifest, shader) = all()
        .into_iter()
        .find(|(m, _)| m.id == id)
        .ok_or_else(|| format!("nie ma sceny „{id}” (lista: scenka list)"))?;

    let preset = preset
        .map(str::to_owned)
        .or_else(|| manifest.default_preset.clone())
        .or_else(|| manifest.presets.first().map(|p| p.id.clone()))
        .unwrap_or_default();
    let mut values: HashMap<String, Value> =
        manifest.params.iter().map(|p| (p.key.clone(), p.default.clone())).collect();
    match manifest.presets.iter().find(|p| p.id == preset) {
        Some(found) => values.extend(found.values.clone()),
        None => return Err(format!("scena „{id}” nie ma wariantu „{preset}” (lista: scenka list)")),
    }
    Ok(Scene { manifest, shader, preset, values })
}

impl Scene {
    pub fn number(&self, key: &str) -> Option<f32> {
        self.values.get(key)?.as_f64().map(|v| v as f32)
    }

    pub fn text(&self, key: &str) -> Option<&str> {
        self.values.get(key)?.as_str()
    }

    /// Parameters as the shader sees them: a colour as rgb, a choice as its
    /// index, a number in x. At most 16, in the order of `scene.json`.
    pub fn uniforms(&self) -> [f32; 64] {
        let mut out = [0.0; 64];
        for (param, slot) in self.manifest.params.iter().zip(out.chunks_exact_mut(4)) {
            match param.kind.as_str() {
                "color" => {
                    let rgb = color(self.text(&param.key).unwrap_or("#ffffff"));
                    slot.copy_from_slice(&[rgb[0], rgb[1], rgb[2], 1.0]);
                }
                "choice" => {
                    let value = self.text(&param.key).unwrap_or_default();
                    slot[0] = param.options.iter().position(|o| o == value).unwrap_or(0) as f32;
                }
                "string" => {}
                _ => slot[0] = self.number(&param.key).unwrap_or(0.0),
            }
        }
        out
    }
}

fn color(text: &str) -> [f32; 3] {
    match u32::from_str_radix(text.trim_start_matches('#'), 16) {
        Ok(v) if text.trim_start_matches('#').len() == 6 => {
            [16, 8, 0].map(|shift| ((v >> shift) & 0xff) as f32 / 255.0)
        }
        _ => [1.0; 3],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_preset_loads() {
        for (manifest, _) in all() {
            assert!(manifest.params.len() <= 16);
            for preset in &manifest.presets {
                find(&format!("{}/{}", manifest.id, preset.id)).unwrap();
            }
        }
    }

    #[test]
    fn library_files_stay_in_their_folder() {
        assert!(is_plain("video.mp4"));
        for bad in ["../video.mp4", "/etc/passwd", "a/b.mp4", "..", ""] {
            assert!(!is_plain(bad), "{bad}");
        }
    }

    #[test]
    fn reads_a_scene_from_the_mac() {
        let scene: LibraryScene = serde_json::from_str(
            r#"{"entry":"video.mov","fit":{"anchorX":0.5,"anchorY":0,"mode":"fitBlur"},"id":"yt-x","kind":"video","schema":1,"title":"T"}"#,
        )
        .unwrap();
        assert_eq!(Fit::from(scene.fit.as_ref().unwrap()), Fit { whole: true, x: 0.5, y: 0.0 });
    }

    #[test]
    fn preset_overrides_default() {
        let red = find("matrix/red").unwrap();
        assert_eq!(red.text("color"), Some("#ff2a3d"));
        assert_eq!(red.number("glyphSize"), Some(30.0));
        assert!((red.uniforms()[0] - 1.0).abs() < 1e-6);
        assert!(find("matrix/nope").is_err());
    }
}
