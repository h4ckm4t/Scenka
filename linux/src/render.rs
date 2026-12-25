//! Draws a scene with OpenGL ES 3: the scene itself, then a glow made of a
//! small, blurred copy added on top (as MetalSceneRenderer does on macOS).

use crate::atlas::Atlas;
use crate::scenes::Scene;
use glow::HasContext;

/// Pixels per screen point at which the glow's `sigma` in scene.json was chosen.
const BLOOM_REFERENCE: f32 = 1.34;

struct Target {
    texture: glow::Texture,
    framebuffer: glow::Framebuffer,
}

struct Bloom {
    strength: f32,
    sigma: f32,
    downsample: i32,
    blur: glow::Program,
    composite: glow::Program,
    size: (i32, i32),
    targets: Option<[Target; 2]>,
}

pub struct Renderer {
    scene_program: glow::Program,
    atlas_texture: glow::Texture,
    atlas: Atlas,
    params: [f32; 64],
    cell_aspect: f32,
    bloom: Option<Bloom>,
    vertex_array: glow::VertexArray,
}

impl Renderer {
    pub fn new(gl: &glow::Context, scene: &Scene) -> Result<Renderer, String> {
        let options = scene.manifest.metal.as_ref();
        let atlas_options = options.and_then(|o| o.glyph_atlas.as_ref());
        let cell_aspect = atlas_options.and_then(|a| a.cell_aspect).unwrap_or(0.62);
        let set = atlas_options.and_then(|a| a.set_param.as_deref()).and_then(|key| scene.text(key));
        let atlas = Atlas::new(set.unwrap_or(if atlas_options.is_some() { "katakana" } else { "binary" }), cell_aspect);

        let mut source = String::from("#version 300 es\n");
        for (index, param) in scene.manifest.params.iter().take(16).enumerate() {
            source += &format!("#define PARAM_{} (u_params[{index}])\n", param.key);
        }
        source += include_str!("../shaders/prelude.glsl");
        source += "#line 1\n";
        source += scene.shader;

        unsafe {
            let scene_program = program(gl, &source)?;
            let atlas_texture = gl.create_texture()?;
            gl.bind_texture(glow::TEXTURE_2D, Some(atlas_texture));
            gl.pixel_store_i32(glow::UNPACK_ALIGNMENT, 1);
            gl.tex_image_2d(
                glow::TEXTURE_2D, 0, glow::R8 as i32, atlas.width as i32, atlas.height as i32, 0,
                glow::RED, glow::UNSIGNED_BYTE, glow::PixelUnpackData::Slice(Some(&atlas.pixels)),
            );
            gl.generate_mipmap(glow::TEXTURE_2D);
            sampling(gl, glow::LINEAR_MIPMAP_LINEAR);

            let bloom = match options.and_then(|o| o.bloom.as_ref()) {
                Some(bloom) => {
                    let strength = bloom.strength_param.as_deref().and_then(|key| scene.number(key)).unwrap_or(0.0);
                    if strength > 0.001 {
                        Some(Bloom {
                            strength,
                            sigma: bloom.sigma.unwrap_or(6.0),
                            downsample: bloom.downsample.unwrap_or(4).max(2) as i32,
                            blur: program(gl, include_str!("../shaders/blur.glsl"))?,
                            composite: program(gl, include_str!("../shaders/composite.glsl"))?,
                            size: (0, 0),
                            targets: None,
                        })
                    } else {
                        None
                    }
                }
                None => None,
            };
            let vertex_array = gl.create_vertex_array()?;
            Ok(Renderer { scene_program, atlas_texture, atlas, params: scene.uniforms(), cell_aspect, bloom, vertex_array })
        }
    }

    /// One frame into `target` (None: the window). `px_per_pt`: pixels of the
    /// frame per logical point of the screen.
    pub fn draw(&mut self, gl: &glow::Context, target: Option<glow::Framebuffer>, size: (i32, i32), px_per_pt: f32, time: f32) {
        unsafe {
            gl.bind_vertex_array(Some(self.vertex_array));
            gl.disable(glow::BLEND);
            gl.active_texture(glow::TEXTURE0);

            if let Some(bloom) = &mut self.bloom {
                let small = ((size.0 / bloom.downsample).max(1), (size.1 / bloom.downsample).max(1));
                bloom.prepare(gl, small);
            }
            if let Some(Bloom { targets: Some([first, second]), size: small, downsample, sigma, blur, .. }) = &self.bloom {
                self.scene_pass(gl, Some(first.framebuffer), *small, px_per_pt / *downsample as f32, time);
                gl.use_program(Some(*blur));
                gl.uniform_2_f32(gl.get_uniform_location(*blur, "u_size").as_ref(), small.0 as f32, small.1 as f32);
                gl.uniform_1_f32(gl.get_uniform_location(*blur, "u_sigma").as_ref(), (sigma * px_per_pt / BLOOM_REFERENCE).max(0.5));
                for (from, to, step) in [(first, second, (1.0 / small.0 as f32, 0.0)), (second, first, (0.0, 1.0 / small.1 as f32))] {
                    gl.bind_framebuffer(glow::FRAMEBUFFER, Some(to.framebuffer));
                    gl.bind_texture(glow::TEXTURE_2D, Some(from.texture));
                    gl.uniform_2_f32(gl.get_uniform_location(*blur, "u_step").as_ref(), step.0, step.1);
                    gl.draw_arrays(glow::TRIANGLES, 0, 3);
                }
            }

            self.scene_pass(gl, target, size, px_per_pt, time);
            if let Some(Bloom { targets: Some([first, _]), composite, strength, .. }) = &self.bloom {
                gl.use_program(Some(*composite));
                gl.bind_texture(glow::TEXTURE_2D, Some(first.texture));
                gl.uniform_2_f32(gl.get_uniform_location(*composite, "u_size").as_ref(), size.0 as f32, size.1 as f32);
                gl.uniform_1_f32(gl.get_uniform_location(*composite, "u_strength").as_ref(), *strength);
                gl.enable(glow::BLEND);
                gl.blend_func_separate(glow::ONE, glow::ONE, glow::ZERO, glow::ONE);
                gl.draw_arrays(glow::TRIANGLES, 0, 3);
                gl.disable(glow::BLEND);
            }
        }
    }

    unsafe fn scene_pass(&self, gl: &glow::Context, target: Option<glow::Framebuffer>, size: (i32, i32), px_per_pt: f32, time: f32) {
        let program = self.scene_program;
        gl.bind_framebuffer(glow::FRAMEBUFFER, target);
        gl.viewport(0, 0, size.0, size.1);
        gl.use_program(Some(program));
        gl.bind_texture(glow::TEXTURE_2D, Some(self.atlas_texture));
        let one = |name: &str, value: f32| gl.uniform_1_f32(gl.get_uniform_location(program, name).as_ref(), value);
        one("u_time", time);
        one("u_pxPerPt", px_per_pt);
        one("u_glyphCount", self.atlas.count as f32);
        one("u_cellAspect", self.cell_aspect);
        one("u_atlasCellPx", self.atlas.cell_px as f32);
        one("u_presence", 0.0);
        gl.uniform_2_f32(gl.get_uniform_location(program, "u_resolution").as_ref(), size.0 as f32, size.1 as f32);
        gl.uniform_2_f32(gl.get_uniform_location(program, "u_atlasGrid").as_ref(), self.atlas.columns as f32, self.atlas.rows as f32);
        gl.uniform_4_f32_slice(gl.get_uniform_location(program, "u_params").as_ref(), &self.params);
        gl.draw_arrays(glow::TRIANGLES, 0, 3);
    }
}

impl Bloom {
    unsafe fn prepare(&mut self, gl: &glow::Context, size: (i32, i32)) {
        if self.size == size && self.targets.is_some() {
            return;
        }
        for old in self.targets.take().into_iter().flatten() {
            gl.delete_framebuffer(old.framebuffer);
            gl.delete_texture(old.texture);
        }
        self.size = size;
        // The glow is faint and wide: 8 bits per colour would show steps.
        let extensions = gl.supported_extensions();
        let float = extensions.contains("GL_EXT_color_buffer_float") || extensions.contains("GL_EXT_color_buffer_half_float");
        let format = if float { glow::RGBA16F } else { glow::RGBA8 };
        self.targets = match (target(gl, size, format), target(gl, size, format)) {
            (Ok(a), Ok(b)) => Some([a, b]),
            _ => None,
        };
    }
}

/// An off-screen picture to draw into and read from.
unsafe fn target(gl: &glow::Context, size: (i32, i32), format: u32) -> Result<Target, String> {
    let texture = gl.create_texture()?;
    gl.bind_texture(glow::TEXTURE_2D, Some(texture));
    gl.tex_storage_2d(glow::TEXTURE_2D, 1, format, size.0, size.1);
    sampling(gl, glow::LINEAR);
    let framebuffer = gl.create_framebuffer()?;
    gl.bind_framebuffer(glow::FRAMEBUFFER, Some(framebuffer));
    gl.framebuffer_texture_2d(glow::FRAMEBUFFER, glow::COLOR_ATTACHMENT0, glow::TEXTURE_2D, Some(texture), 0);
    Ok(Target { texture, framebuffer })
}

/// Draws one frame off screen and returns it as RGB rows from the top.
pub fn picture(gl: &glow::Context, renderer: &mut Renderer, size: (i32, i32), px_per_pt: f32, time: f32) -> Result<Vec<u8>, String> {
    unsafe {
        let canvas = target(gl, size, glow::RGBA8)?;
        renderer.draw(gl, Some(canvas.framebuffer), size, px_per_pt, time);
        let row = size.0 as usize * 4;
        let mut pixels = vec![0u8; row * size.1 as usize];
        gl.bind_framebuffer(glow::FRAMEBUFFER, Some(canvas.framebuffer));
        gl.read_pixels(0, 0, size.0, size.1, glow::RGBA, glow::UNSIGNED_BYTE, glow::PixelPackData::Slice(Some(&mut pixels)));
        let error = gl.get_error();
        gl.delete_framebuffer(canvas.framebuffer);
        gl.delete_texture(canvas.texture);
        if error != glow::NO_ERROR {
            return Err(format!("błąd OpenGL 0x{error:x}"));
        }
        // OpenGL starts at the bottom row, picture files at the top one.
        Ok(pixels.chunks_exact(row).rev().flat_map(|r| r.chunks_exact(4).flat_map(|p| [p[0], p[1], p[2]])).collect())
    }
}

unsafe fn sampling(gl: &glow::Context, minify: u32) {
    for (key, value) in [
        (glow::TEXTURE_MIN_FILTER, minify),
        (glow::TEXTURE_MAG_FILTER, glow::LINEAR),
        (glow::TEXTURE_WRAP_S, glow::CLAMP_TO_EDGE),
        (glow::TEXTURE_WRAP_T, glow::CLAMP_TO_EDGE),
    ] {
        gl.tex_parameter_i32(glow::TEXTURE_2D, key, value as i32);
    }
}

unsafe fn program(gl: &glow::Context, fragment: &str) -> Result<glow::Program, String> {
    let program = gl.create_program()?;
    for (kind, source) in [
        (glow::VERTEX_SHADER, include_str!("../shaders/fullscreen.vert")),
        (glow::FRAGMENT_SHADER, fragment),
    ] {
        let shader = gl.create_shader(kind)?;
        gl.shader_source(shader, source);
        gl.compile_shader(shader);
        if !gl.get_shader_compile_status(shader) {
            return Err(format!("shader: {}", gl.get_shader_info_log(shader)));
        }
        gl.attach_shader(program, shader);
        gl.delete_shader(shader);
    }
    gl.link_program(program);
    if !gl.get_program_link_status(program) {
        return Err(format!("shader: {}", gl.get_program_info_log(program)));
    }
    Ok(program)
}
