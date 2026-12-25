//! Glyph texture for the code rain: every glyph in its own cell of a grid,
//! laid out like GlyphAtlas.swift so that the shaders can stay the same.

use ab_glyph::{Font, FontRef, PxScale};

pub struct Atlas {
    pub pixels: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub columns: u32,
    pub rows: u32,
    pub count: u32,
    pub cell_px: u32,
}

/// Subsets of Noto Sans JP Medium and Noto Sans Runic (OFL, see assets/OFL.txt).
const FONT: &[u8] = include_bytes!("../assets/glyphs.otf");
const RUNES: &[u8] = include_bytes!("../assets/runes.ttf");

const KATAKANA: &str = "ｦｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ";

/// Glyphs of a set and whether each is mirrored.
fn glyphs(set: &str) -> Vec<(char, bool)> {
    let plain = |text: &str| text.chars().map(|c| (c, false)).collect::<Vec<_>>();
    match set {
        "binary" => plain("01"),
        "hex" => plain("0123456789ABCDEF"),
        "latin" => plain("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"),
        "runes" => plain("ᚠᚢᚦᚨᚱᚲᚷᚹᚺᚾᛁᛃᛇᛈᛉᛊᛏᛒᛖᛗᛚᛜᛞᛟ"),
        // As in the film: mirrored half-width katakana, digits and a few symbols.
        _ => KATAKANA.chars().map(|c| (c, true)).chain(plain("0123456789Z:.\"=*+-<>¦|")).collect(),
    }
}

impl Atlas {
    pub fn new(set: &str, aspect: f32) -> Atlas {
        let cell_px = 128u32;
        let font = FontRef::try_from_slice(if set == "runes" { RUNES } else { FONT }).expect("bundled font");
        let glyphs = glyphs(set);
        let count = glyphs.len() as u32;
        let columns = count.min(16);
        let rows = count.div_ceil(columns);
        let cell_w = (cell_px as f32 * aspect).round() as u32;
        let (width, height) = (columns * cell_w, rows * cell_px);
        let mut pixels = vec![0u8; (width * height) as usize];

        // ab_glyph sizes a font by its line height, the original by its em.
        let em = cell_px as f32 * 0.78;
        let size = em * font.height_unscaled() / font.units_per_em().unwrap_or(1000.0);
        let (max_w, max_h) = (cell_w as f32 * 0.86, cell_px as f32 * 0.84);

        for (index, (character, mirrored)) in glyphs.into_iter().enumerate() {
            let outline = |size: f32| font.outline_glyph(font.glyph_id(character).with_scale(PxScale::from(size)));
            let Some(natural) = outline(size) else { continue };
            let bounds = natural.px_bounds();
            let shrink = (max_w / bounds.width()).min(max_h / bounds.height()).min(1.0);
            let Some(glyph) = outline(size * shrink) else { continue };
            let bounds = glyph.px_bounds();
            let (w, h) = (bounds.width() as i32, bounds.height() as i32);
            let left = (index as u32 % columns * cell_w) as i32;
            let top = (index as u32 / columns * cell_px) as i32;
            let (dx, dy) = ((cell_w as i32 - w) / 2, (cell_px as i32 - h) / 2);
            glyph.draw(|x, y, coverage| {
                let x = if mirrored { w - 1 - x as i32 } else { x as i32 } + dx;
                let y = y as i32 + dy;
                if (0..cell_w as i32).contains(&x) && (0..cell_px as i32).contains(&y) {
                    let at = ((top + y) * width as i32 + left + x) as usize;
                    pixels[at] = pixels[at].max((coverage.clamp(0.0, 1.0) * 255.0) as u8);
                }
            });
        }
        Atlas { pixels, width, height, columns, rows, count, cell_px }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A glyph missing from the bundled fonts would be an empty, dark cell.
    #[test]
    fn no_cell_is_empty() {
        for set in ["katakana", "binary", "hex", "latin", "runes"] {
            let atlas = Atlas::new(set, 0.62);
            let cell_w = atlas.width / atlas.columns;
            for i in 0..atlas.count {
                let (cx, cy) = (i % atlas.columns * cell_w, i / atlas.columns * atlas.cell_px);
                let lit = (0..atlas.cell_px)
                    .flat_map(|y| (0..cell_w).map(move |x| (x, y)))
                    .any(|(x, y)| atlas.pixels[((cy + y) * atlas.width + cx + x) as usize] > 128);
                assert!(lit, "{set}: glyph {i} is empty");
            }
        }
    }
}
