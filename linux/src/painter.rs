//! One scene ready to be drawn, whatever its kind.

use crate::render::{Drawing, Renderer};
use crate::scenes::Content;
use crate::video::VideoRenderer;

pub struct Painter {
    kind: Kind,
    /// Frames per second the scene was made for (videos set their own pace).
    pub fps: Option<u32>,
    pub render_scale: f32,
}

enum Kind {
    Animation(Box<Renderer>),
    Video(Box<VideoRenderer>),
}

impl Painter {
    pub fn new(gl: &glow::Context, content: &Content) -> Result<Painter, String> {
        Ok(match content {
            Content::Animation(scene) => Painter {
                kind: Kind::Animation(Box::new(Renderer::new(gl, scene)?)),
                fps: Some(scene.manifest.fps.unwrap_or(60)),
                render_scale: scene.manifest.render_scale.unwrap_or(1.0),
            },
            Content::Video(video) => Painter { kind: Kind::Video(Box::new(VideoRenderer::new(gl, video)?)), fps: None, render_scale: 1.0 },
        })
    }

    /// Takes the next video frame. Returns the number of the current one, or
    /// None for an animation, which is different every time it is drawn.
    pub fn refresh(&mut self, gl: &glow::Context) -> Result<Option<u64>, String> {
        match &mut self.kind {
            Kind::Animation(_) => Ok(None),
            Kind::Video(video) => {
                video.refresh(gl)?;
                Ok(Some(video.serial))
            }
        }
    }

    pub fn draw(&mut self, gl: &glow::Context, target: Option<glow::Framebuffer>, size: (i32, i32), px_per_pt: f32, time: f32) {
        match &mut self.kind {
            Kind::Animation(renderer) => renderer.draw(gl, target, size, px_per_pt, time),
            Kind::Video(video) => video.draw(gl, target, size, px_per_pt),
        }
    }

    pub fn destroy(mut self, gl: &glow::Context) {
        match &mut self.kind {
            Kind::Animation(renderer) => renderer.destroy(gl),
            Kind::Video(video) => video.destroy(gl),
        }
    }
}
