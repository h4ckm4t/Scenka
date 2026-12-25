//! OpenGL ES through EGL. The library is loaded at run time, so the program
//! starts (and can explain what is wrong) even without a working driver.

use khronos_egl as egl;
use std::ffi::c_void;

pub type Egl = egl::DynamicInstance<egl::EGL1_5>;

const PLATFORM_WAYLAND: egl::Enum = 0x31D8;
const PLATFORM_SURFACELESS: egl::Enum = 0x31DD;

pub struct Gpu {
    pub egl: Egl,
    pub display: egl::Display,
    pub config: egl::Config,
    pub context: egl::Context,
    pub gl: glow::Context,
}

impl Gpu {
    /// For a Wayland connection (`wl_display` pointer), or for drawing off screen.
    pub fn new(wayland: Option<*mut c_void>) -> Result<Gpu, String> {
        let egl = unsafe { Egl::load_required() }.map_err(|e| format!("nie ma EGL 1.5: {e}"))?;
        let fail = |step: &str, e: egl::Error| format!("EGL, {step}: {e}");
        let (platform, native) = match wayland {
            Some(pointer) => (PLATFORM_WAYLAND, pointer),
            None => (PLATFORM_SURFACELESS, std::ptr::null_mut()),
        };
        let display = unsafe { egl.get_platform_display(platform, native, &[egl::ATTRIB_NONE]) }
            .map_err(|e| fail("ekran", e))?;
        egl.initialize(display).map_err(|e| fail("start", e))?;
        egl.bind_api(egl::OPENGL_ES_API).map_err(|e| fail("OpenGL ES", e))?;
        let config = egl
            .choose_first_config(display, &[
                egl::SURFACE_TYPE, if wayland.is_some() { egl::WINDOW_BIT } else { 0 },
                egl::RENDERABLE_TYPE, egl::OPENGL_ES3_BIT,
                egl::RED_SIZE, 8, egl::GREEN_SIZE, 8, egl::BLUE_SIZE, 8, egl::ALPHA_SIZE, 0,
                egl::NONE,
            ])
            .map_err(|e| fail("format obrazu", e))?
            .ok_or("EGL: brak pasującego formatu obrazu")?;
        let context = egl
            .create_context(display, config, None, &[egl::CONTEXT_MAJOR_VERSION, 3, egl::NONE])
            .map_err(|e| fail("kontekst", e))?;
        egl.make_current(display, None, None, Some(context)).map_err(|e| fail("kontekst", e))?;
        let gl = unsafe {
            glow::Context::from_loader_function(|name| {
                egl.get_proc_address(name).map_or(std::ptr::null(), |f| f as *const c_void)
            })
        };
        Ok(Gpu { egl, display, config, context, gl })
    }

    /// Whether the processor draws instead of a graphics card (Mesa's fallback).
    pub fn is_software(&self) -> bool {
        let name = self.name();
        ["llvmpipe", "softpipe", "SwiftShader"].iter().any(|s| name.contains(s))
    }

    /// The graphics card and driver in use.
    pub fn name(&self) -> String {
        use glow::HasContext;
        unsafe {
            format!("{} ({})", self.gl.get_parameter_string(glow::RENDERER), self.gl.get_parameter_string(glow::VERSION))
        }
    }
}
