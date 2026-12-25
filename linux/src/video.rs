//! Draws video frames: the whole screen filled with the frame, or the whole
//! frame over a blurred, enlarged copy of itself.

use crate::player::Player;
use crate::render::{program, sampling, Blur, Drawing};
use crate::scenes::{Fit, Video};
use glow::HasContext;
use gstreamer as gst;
use gstreamer_video::{self as gst_video, prelude::*};

pub struct VideoRenderer {
    player: Player,
    fit: Fit,
    program: glow::Program,
    background: glow::Program,
    vertex_array: glow::VertexArray,
    luma: glow::Texture,
    chroma: glow::Texture,
    /// Size of the frames in the textures; (0, 0) before the first one.
    frame: (i32, i32),
    /// Width to height of the picture as shown (pixels may not be square).
    aspect: f32,
    colors: Colors,
    blur: Blur,
    /// Grows with every new frame, so that a screen can tell whether it has it.
    pub serial: u64,
    blurred: u64,
}

#[derive(Clone, Copy)]
struct Colors {
    matrix: [f32; 9],
    black: [f32; 3],
}

impl VideoRenderer {
    pub fn new(gl: &glow::Context, video: &Video) -> Result<VideoRenderer, String> {
        let player = Player::open(&video.path)?;
        unsafe {
            let texture = || -> Result<glow::Texture, String> {
                let texture = gl.create_texture()?;
                gl.bind_texture(glow::TEXTURE_2D, Some(texture));
                sampling(gl, glow::LINEAR);
                Ok(texture)
            };
            Ok(VideoRenderer {
                player,
                fit: video.fit,
                program: program(gl, include_str!("../shaders/video.glsl"))?,
                background: program(gl, include_str!("../shaders/composite.glsl"))?,
                vertex_array: gl.create_vertex_array()?,
                luma: texture()?,
                chroma: texture()?,
                frame: (0, 0),
                aspect: 16.0 / 9.0,
                colors: Colors::new(true, false),
                blur: Blur::new(gl)?,
                serial: 0,
                blurred: 0,
            })
        }
    }

    /// Sends the newest frame, if any, to the graphics card.
    pub fn refresh(&mut self, gl: &glow::Context) -> Result<(), String> {
        if let Some(error) = self.player.error() {
            return Err(format!("odtwarzanie: {error}"));
        }
        let Some(sample) = self.player.frame() else { return Ok(()) };
        let (Some(caps), Some(buffer)) = (sample.caps(), sample.buffer()) else { return Ok(()) };
        let info = gst_video::VideoInfo::from_caps(caps).map_err(|e| format!("odtwarzanie: {e}"))?;
        let frame = gst_video::VideoFrameRef::from_buffer_ref_readable(buffer, &info).map_err(|e| format!("odtwarzanie: {e}"))?;
        let size = (info.width() as i32, info.height() as i32);
        let new_size = self.frame != size;
        self.frame = size;
        let pixel: gst::Fraction = info.par();
        self.aspect = size.0 as f32 / size.1 as f32 * pixel.numer() as f32 / pixel.denom().max(1) as f32;
        self.colors = Colors::of(&info);

        unsafe {
            gl.pixel_store_i32(glow::UNPACK_ALIGNMENT, 1);
            let half = ((size.0 + 1) / 2, (size.1 + 1) / 2);
            for (plane, texture, (width, height), internal, format, bytes) in [
                (0, self.luma, size, glow::R8, glow::RED, 1),
                (1, self.chroma, half, glow::RG8, glow::RG, 2),
            ] {
                let data = frame.plane_data(plane).map_err(|e| format!("odtwarzanie: {e}"))?;
                let stride = frame.plane_stride()[plane as usize];
                // OpenGL trusts the sizes, so check that the plane really holds the rows.
                if data.len() < stride as usize * (height as usize - 1) + width as usize * bytes as usize {
                    return Err("odtwarzanie: niepełna klatka".into());
                }
                gl.bind_texture(glow::TEXTURE_2D, Some(texture));
                gl.pixel_store_i32(glow::UNPACK_ROW_LENGTH, stride / bytes);
                if new_size {
                    gl.tex_image_2d(glow::TEXTURE_2D, 0, internal as i32, width, height, 0, format, glow::UNSIGNED_BYTE, glow::PixelUnpackData::Slice(None));
                }
                gl.tex_sub_image_2d(glow::TEXTURE_2D, 0, 0, 0, width, height, format, glow::UNSIGNED_BYTE, glow::PixelUnpackData::Slice(Some(data)));
            }
            gl.pixel_store_i32(glow::UNPACK_ROW_LENGTH, 0);
        }
        self.serial += 1;
        Ok(())
    }

    pub fn draw(&mut self, gl: &glow::Context, target: Option<glow::Framebuffer>, size: (i32, i32), px_per_pt: f32) {
        let screen = size.0 as f32 / size.1 as f32;
        unsafe {
            gl.bind_vertex_array(Some(self.vertex_array));
            gl.disable(glow::BLEND);
            // A frame shaped like the screen needs no background.
            let background = self.fit.whole && (self.aspect / screen - 1.0).abs() > 0.01;
            if background {
                // Small enough for a wide blur to be cheap.
                let small = ((size.0 / 16).max(1), (size.1 / 16).max(1));
                if self.blur.size != small || self.blurred != self.serial {
                    self.blur.prepare(gl, small);
                    if let Some(input) = self.blur.input() {
                        self.frame_pass(gl, Some(input), small, cover(self.aspect, screen, 0.5, 0.5));
                        self.blur.run(gl, 36.0 * px_per_pt / 16.0);
                    }
                    self.blurred = self.serial;
                }
            }
            gl.bind_framebuffer(glow::FRAMEBUFFER, target);
            gl.viewport(0, 0, size.0, size.1);
            gl.clear_color(0.0, 0.0, 0.0, 1.0);
            gl.clear(glow::COLOR_BUFFER_BIT);
            if let (true, Some(picture)) = (background, self.blur.texture()) {
                gl.color_mask(true, true, true, false);
                gl.use_program(Some(self.background));
                gl.bind_texture(glow::TEXTURE_2D, Some(picture));
                gl.uniform_2_f32(gl.get_uniform_location(self.background, "u_size").as_ref(), size.0 as f32, size.1 as f32);
                gl.uniform_1_f32(gl.get_uniform_location(self.background, "u_strength").as_ref(), 0.75);
                gl.draw_arrays(glow::TRIANGLES, 0, 3);
                gl.color_mask(true, true, true, true);
            }
            let view = if self.fit.whole { contain(self.aspect, screen) } else { cover(self.aspect, screen, self.fit.x, self.fit.y) };
            self.frame_pass(gl, target, size, view);
        }
    }

    unsafe fn frame_pass(&self, gl: &glow::Context, target: Option<glow::Framebuffer>, size: (i32, i32), view: View) {
        let place = |name: &str| gl.get_uniform_location(self.program, name);
        gl.bind_framebuffer(glow::FRAMEBUFFER, target);
        gl.viewport(0, 0, size.0, size.1);
        gl.use_program(Some(self.program));
        gl.active_texture(glow::TEXTURE1);
        gl.bind_texture(glow::TEXTURE_2D, Some(self.chroma));
        gl.active_texture(glow::TEXTURE0);
        gl.bind_texture(glow::TEXTURE_2D, Some(self.luma));
        gl.uniform_1_i32(place("u_luma").as_ref(), 0);
        gl.uniform_1_i32(place("u_chroma").as_ref(), 1);
        gl.uniform_2_f32(place("u_size").as_ref(), size.0 as f32, size.1 as f32);
        gl.uniform_2_f32(place("u_scale").as_ref(), view.scale.0, view.scale.1);
        gl.uniform_2_f32(place("u_offset").as_ref(), view.offset.0, view.offset.1);
        gl.uniform_matrix_3_f32_slice(place("u_matrix").as_ref(), false, &self.colors.matrix);
        gl.uniform_3_f32_slice(place("u_black").as_ref(), &self.colors.black);
        gl.draw_arrays(glow::TRIANGLES, 0, 3);
    }
}

impl Drawing for VideoRenderer {
    fn destroy(&mut self, gl: &glow::Context) {
        unsafe {
            gl.delete_program(self.program);
            gl.delete_program(self.background);
            gl.delete_texture(self.luma);
            gl.delete_texture(self.chroma);
            gl.delete_vertex_array(self.vertex_array);
        }
        self.blur.destroy(gl);
    }
}

/// Which part of the frame the screen shows, in 0..1 of the frame.
#[derive(Debug, PartialEq)]
struct View {
    scale: (f32, f32),
    offset: (f32, f32),
}

/// The frame fills the screen; the rest is cut off, `x` and `y` say on which
/// side (0: keep the left or top edge, 1: the right or bottom one).
fn cover(frame: f32, screen: f32, x: f32, y: f32) -> View {
    let scale = if frame > screen { (screen / frame, 1.0) } else { (1.0, frame / screen) };
    View { scale, offset: ((1.0 - scale.0) * x, (1.0 - scale.1) * y) }
}

/// The whole frame in the middle of the screen.
fn contain(frame: f32, screen: f32) -> View {
    let scale = if frame > screen { (1.0, frame / screen) } else { (screen / frame, 1.0) };
    View { scale, offset: ((1.0 - scale.0) * 0.5, (1.0 - scale.1) * 0.5) }
}

impl Colors {
    fn of(info: &gst_video::VideoInfo) -> Colors {
        let colorimetry = info.colorimetry();
        Colors::new(
            colorimetry.matrix() != gst_video::VideoColorMatrix::Bt601,
            colorimetry.range() == gst_video::VideoColorRange::Range0_255,
        )
    }

    /// BT.709 (HD video) or BT.601 (older, small video); full or video range.
    fn new(hd: bool, full: bool) -> Colors {
        let (kr, kb) = if hd { (0.2126f32, 0.0722f32) } else { (0.299, 0.114) };
        let kg = 1.0 - kr - kb;
        let (y, c, black) = if full { (1.0, 1.0, 0.0) } else { (255.0 / 219.0, 255.0 / 224.0, 16.0 / 255.0) };
        let (cr, cb) = (2.0 * (1.0 - kr) * c, 2.0 * (1.0 - kb) * c);
        // Column by column: Y, Cb, Cr.
        Colors {
            matrix: [y, y, y, 0.0, -cb * kb / kg, cb, cr, -cr * kr / kg, 0.0],
            black: [black, 128.0 / 255.0, 128.0 / 255.0],
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn views() {
        // 16:9 on 21:9: full width, about a quarter of the height cut off.
        let view = cover(16.0 / 9.0, 2.4, 0.5, 1.0);
        assert_eq!(view.scale.0, 1.0);
        assert!((view.scale.1 - 0.7407).abs() < 1e-3);
        assert!((view.offset.1 + view.scale.1 - 1.0).abs() < 1e-6);
        // The whole frame: the sides of the screen are outside of it.
        let view = contain(16.0 / 9.0, 2.4);
        assert!(view.offset.0 < 0.0 && view.scale.0 > 1.0 && view.scale.1 == 1.0);
    }

    #[test]
    fn white_grey_and_red() {
        let apply = |c: &Colors, yuv: [f32; 3]| {
            let v: Vec<f32> = yuv.iter().zip(c.black).map(|(a, b)| a / 255.0 - b).collect();
            [0, 1, 2].map(|row| (0..3).map(|col| c.matrix[col * 3 + row] * v[col]).sum::<f32>())
        };
        let hd = Colors::new(true, false);
        assert!(apply(&hd, [235.0, 128.0, 128.0]).iter().all(|v| (v - 1.0).abs() < 0.01));
        assert!(apply(&hd, [16.0, 128.0, 128.0]).iter().all(|v| v.abs() < 0.01));
        let red = apply(&hd, [63.0, 102.0, 240.0]);
        assert!((red[0] - 1.0).abs() < 0.02 && red[1].abs() < 0.02 && red[2].abs() < 0.02, "{red:?}");
    }
}
