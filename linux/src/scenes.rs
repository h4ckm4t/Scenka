//! The bundled scenes. Their parameters and presets come from the same
//! `scene.json` files as in the macOS app; only the shaders are separate.

use serde::Deserialize;
use serde_json::Value;
use std::collections::HashMap;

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

pub fn all() -> Vec<(Manifest, &'static str)> {
    BUNDLED
        .iter()
        .map(|(json, shader)| {
            let manifest = serde_json::from_str(json).expect("bundled scene.json");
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
    fn preset_overrides_default() {
        let red = find("matrix/red").unwrap();
        assert_eq!(red.text("color"), Some("#ff2a3d"));
        assert_eq!(red.number("glyphSize"), Some(30.0));
        assert!((red.uniforms()[0] - 1.0).abs() < 1e-6);
        assert!(find("matrix/nope").is_err());
    }
}
