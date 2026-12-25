//! The wallpaper itself: one surface on the background layer of every screen
//! (wlr-layer-shell), under the windows and the desktop icons.

use crate::gpu::Gpu;
use crate::render::Renderer;
use crate::scenes::Scene;
use khronos_egl as egl;
use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState, FrameCallbackData, Region},
    delegate_dispatch2, delegate_registry,
    dispatch2::Dispatch2,
    output::{OutputHandler, OutputState},
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    shell::{
        wlr_layer::{Anchor, KeyboardInteractivity, Layer, LayerShell, LayerShellHandler, LayerSurface, LayerSurfaceConfigure},
        WaylandSurface,
    },
};
use std::time::{Duration, Instant};
use wayland_client::{
    globals::registry_queue_init,
    protocol::{wl_output, wl_surface},
    Connection, Proxy, QueueHandle,
};
use wayland_egl::WlEglSurface;
use wayland_protocols::wp::viewporter::client::{wp_viewport::WpViewport, wp_viewporter::WpViewporter};

struct Screen {
    output: wl_output::WlOutput,
    name: String,
    layer: LayerSurface,
    viewport: WpViewport,
    /// Created at the first configure, when the size is known.
    window: Option<(WlEglSurface, egl::Surface)>,
    /// Size of the frames in pixels, and pixels per logical point.
    size: (i32, i32),
    px_per_pt: f32,
    last_draw: Option<Instant>,
    stats: Stats,
}

/// Frames and drawing time since the last report (`--stats`).
#[derive(Default)]
struct Stats {
    since: Option<Instant>,
    frames: u32,
    work: Duration,
    longest_gap: Duration,
}

struct App {
    registry: RegistryState,
    outputs: OutputState,
    compositor: CompositorState,
    layer_shell: LayerShell,
    viewporter: WpViewporter,
    screens: Vec<Screen>,
    gpu: Gpu,
    renderer: Renderer,
    render_scale: f32,
    frame_time: Duration,
    started: Instant,
    show_stats: bool,
    failure: Option<String>,
}

/// Runs until the session ends.
pub fn run(scene: &Scene, max_fps: u32, show_stats: bool) -> Result<(), String> {
    let connection = Connection::connect_to_env().map_err(|e| format!("nie ma połączenia z pulpitem Wayland: {e}"))?;
    let (globals, mut queue) = registry_queue_init::<App>(&connection).map_err(|e| format!("Wayland: {e}"))?;
    let handle = queue.handle();
    let compositor = CompositorState::bind(&globals, &handle).map_err(|e| format!("Wayland: {e}"))?;
    let layer_shell = LayerShell::bind(&globals, &handle)
        .map_err(|_| "ten pulpit nie pozwala rysować tapety (brak wlr-layer-shell). Działa w COSMIC, Sway i Hyprland")?;
    let viewporter = globals.bind(&handle, 1..=1, NoEvents).map_err(|e| format!("Wayland: {e}"))?;

    let gpu = Gpu::new(Some(connection.backend().display_ptr().cast()))?;
    let renderer = Renderer::new(&gpu.gl, scene)?;
    eprintln!("Scenka: {} / {}, {}", scene.manifest.title, scene.preset, gpu.name());

    let mut fps = scene.manifest.fps.unwrap_or(60).min(max_fps).max(1);
    if gpu.is_software() {
        eprintln!("Scenka: karta graficzna jest niedostępna, rysuje procesor. Ograniczam do 10 kl./s (zob. scenka doctor)");
        fps = fps.min(10);
    }
    let mut app = App {
        registry: RegistryState::new(&globals),
        outputs: OutputState::new(&globals, &handle),
        compositor,
        layer_shell,
        viewporter,
        screens: Vec::new(),
        gpu,
        renderer,
        render_scale: scene.manifest.render_scale.unwrap_or(1.0),
        frame_time: Duration::from_secs_f64(1.0 / f64::from(fps)),
        started: Instant::now(),
        show_stats,
        failure: None,
    };
    while app.failure.is_none() {
        queue.blocking_dispatch(&mut app).map_err(|e| format!("połączenie z pulpitem zerwane: {e}"))?;
    }
    Err(app.failure.unwrap_or_default())
}

impl App {
    fn add_screen(&mut self, handle: &QueueHandle<Self>, output: wl_output::WlOutput) {
        let name = self.outputs.info(&output).and_then(|i| i.name).unwrap_or_default();
        let surface = self.compositor.create_surface(handle);
        let viewport = self.viewporter.get_viewport(&surface, handle, NoEvents);
        // Clicks belong to the desktop, not to the wallpaper.
        if let Ok(nothing) = Region::new(&self.compositor) {
            surface.set_input_region(Some(nothing.wl_region()));
        }
        let layer = self.layer_shell.create_layer_surface(handle, surface, Layer::Background, Some("scenka"), Some(&output));
        layer.set_anchor(Anchor::TOP | Anchor::BOTTOM | Anchor::LEFT | Anchor::RIGHT);
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        layer.commit();
        self.screens.push(Screen {
            output, name, layer, viewport,
            window: None, size: (0, 0), px_per_pt: 1.0, last_draw: None, stats: Stats::default(),
        });
    }

    /// Real pixels per logical point, also for fractional scales such as 125%.
    fn scale(&self, output: &wl_output::WlOutput) -> f32 {
        let Some(info) = self.outputs.info(output) else { return 1.0 };
        let mode = info.modes.iter().find(|m| m.current).map(|m| m.dimensions);
        match (mode, info.logical_size) {
            // The longer sides, so that a rotated screen gives the same answer.
            (Some(mode), Some(logical)) if logical.0 > 0 && logical.1 > 0 => {
                mode.0.max(mode.1) as f32 / logical.0.max(logical.1) as f32
            }
            _ => info.scale_factor.max(1) as f32,
        }
    }

    fn resize(&mut self, index: usize, logical: (u32, u32)) -> Result<(), String> {
        let scale = self.scale(&self.screens[index].output);
        // On dense screens a fraction of the pixels is enough; never below one per point.
        let px_per_pt = (scale * self.render_scale).max(scale.min(1.0));
        let size = [logical.0, logical.1].map(|side| ((side as f32 * px_per_pt).round() as i32).max(1));
        let screen = &mut self.screens[index];
        let changed = screen.size != (size[0], size[1]);
        screen.size = (size[0], size[1]);
        screen.px_per_pt = px_per_pt;
        screen.viewport.set_destination(logical.0 as i32, logical.1 as i32);
        match &screen.window {
            Some((native, _)) => native.resize(size[0], size[1], 0, 0),
            None => {
                let native = WlEglSurface::new(screen.layer.wl_surface().id(), size[0], size[1])
                    .map_err(|e| format!("okno EGL: {e}"))?;
                let Gpu { egl, display, config, .. } = &self.gpu;
                let surface = unsafe {
                    egl.create_platform_window_surface(*display, *config, native.ptr().cast_mut(), &[egl::ATTRIB_NONE])
                }
                .map_err(|e| format!("okno EGL: {e}"))?;
                screen.window = Some((native, surface));
            }
        }
        if changed {
            eprintln!("Monitor {}: {}×{} px, skala {scale:.2}", screen.name, size[0], size[1]);
        }
        Ok(())
    }

    fn draw(&mut self, index: usize, handle: &QueueHandle<Self>) -> Result<(), String> {
        let screen = &mut self.screens[index];
        let Some((_, window)) = &screen.window else { return Ok(()) };
        let surface = screen.layer.wl_surface();
        // The compositor asks again when it is time for the next frame, and
        // not at all while the screen is off.
        surface.frame(handle, FrameCallbackData(surface.clone()));

        // A little early is fine: a frame that is due "now" must not slip by one refresh.
        let now = Instant::now();
        let gap = screen.last_draw.map(|last| now - last);
        if gap.is_some_and(|gap| gap < self.frame_time.mul_f32(0.9)) {
            surface.commit();
            return Ok(());
        }
        screen.last_draw = Some(now);

        let Gpu { egl, display, context, gl, .. } = &self.gpu;
        egl.make_current(*display, Some(*window), Some(*window), Some(*context)).map_err(|e| format!("EGL: {e}"))?;
        // Frame callbacks set the pace; waiting in swap as well would block other screens.
        let _ = egl.swap_interval(*display, 0);
        // The shaders keep their precision only for so long (as on macOS).
        let time = (now - self.started).as_secs_f64() % 65_536.0;
        self.renderer.draw(gl, None, screen.size, screen.px_per_pt, time as f32);
        egl.swap_buffers(*display, *window).map_err(|e| format!("EGL: {e}"))?;

        if self.show_stats {
            screen.stats.add(&screen.name, gap, now.elapsed());
        }
        Ok(())
    }

    fn index(&self, surface: &wl_surface::WlSurface) -> Option<usize> {
        self.screens.iter().position(|s| s.layer.wl_surface() == surface)
    }

    fn remove(&mut self, index: usize) {
        let screen = self.screens.remove(index);
        if let Some((_, window)) = screen.window {
            let Gpu { egl, display, context, .. } = &self.gpu;
            let _ = egl.make_current(*display, None, None, Some(*context));
            let _ = egl.destroy_surface(*display, window);
        }
        screen.viewport.destroy();
    }
}

impl Stats {
    fn add(&mut self, name: &str, gap: Option<Duration>, work: Duration) {
        let since = *self.since.get_or_insert_with(Instant::now);
        self.frames += 1;
        self.work += work;
        self.longest_gap = self.longest_gap.max(gap.unwrap_or_default());
        let elapsed = since.elapsed();
        if elapsed >= Duration::from_secs(5) {
            eprintln!(
                "{name}: {:.1} kl./s, najdłuższa przerwa {:.1} ms, przygotowanie klatki {:.2} ms",
                f64::from(self.frames) / elapsed.as_secs_f64(),
                self.longest_gap.as_secs_f64() * 1000.0,
                self.work.as_secs_f64() * 1000.0 / f64::from(self.frames),
            );
            *self = Stats { since: Some(Instant::now()), ..Stats::default() };
        }
    }
}

impl CompositorHandler for App {
    fn scale_factor_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: i32) {}
    fn transform_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: wl_output::Transform) {}
    fn surface_enter(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}
    fn surface_leave(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}

    fn frame(&mut self, _: &Connection, handle: &QueueHandle<Self>, surface: &wl_surface::WlSurface, _: u32) {
        if let Some(index) = self.index(surface) {
            self.failure = self.draw(index, handle).err();
        }
    }
}

impl LayerShellHandler for App {
    fn closed(&mut self, _: &Connection, _: &QueueHandle<Self>, layer: &LayerSurface) {
        if let Some(index) = self.index(layer.wl_surface()) {
            self.remove(index);
        }
    }

    fn configure(&mut self, _: &Connection, handle: &QueueHandle<Self>, layer: &LayerSurface, configure: LayerSurfaceConfigure, _: u32) {
        let Some(index) = self.index(layer.wl_surface()) else { return };
        if configure.new_size.0 == 0 || configure.new_size.1 == 0 {
            return;
        }
        let first = self.screens[index].window.is_none();
        let result = self.resize(index, configure.new_size);
        // Later frames follow from the frame callbacks.
        self.failure = result.and_then(|()| if first { self.draw(index, handle) } else { Ok(()) }).err();
    }
}

impl OutputHandler for App {
    fn output_state(&mut self) -> &mut OutputState {
        &mut self.outputs
    }

    fn new_output(&mut self, _: &Connection, handle: &QueueHandle<Self>, output: wl_output::WlOutput) {
        self.add_screen(handle, output);
    }

    /// A new resolution or scale: the size in points may stay the same, so no
    /// configure would come for it.
    fn update_output(&mut self, _: &Connection, _: &QueueHandle<Self>, output: wl_output::WlOutput) {
        let logical = self.outputs.info(&output).and_then(|i| i.logical_size);
        let index = self.screens.iter().position(|s| s.output == output && s.window.is_some());
        if let (Some(index), Some((width, height))) = (index, logical) {
            if width > 0 && height > 0 {
                self.failure = self.resize(index, (width as u32, height as u32)).err();
            }
        }
    }

    fn output_destroyed(&mut self, _: &Connection, _: &QueueHandle<Self>, output: wl_output::WlOutput) {
        if let Some(index) = self.screens.iter().position(|s| s.output == output) {
            self.remove(index);
        }
    }
}

impl ProvidesRegistryState for App {
    fn registry(&mut self) -> &mut RegistryState {
        &mut self.registry
    }
    registry_handlers![OutputState];
}

/// For protocol objects that never send events.
struct NoEvents;

impl Dispatch2<WpViewporter, App> for NoEvents {
    fn event(&self, _: &mut App, _: &WpViewporter, _: <WpViewporter as Proxy>::Event, _: &Connection, _: &QueueHandle<App>) {}
}

impl Dispatch2<WpViewport, App> for NoEvents {
    fn event(&self, _: &mut App, _: &WpViewport, _: <WpViewport as Proxy>::Event, _: &Connection, _: &QueueHandle<App>) {}
}

delegate_registry!(App);
delegate_dispatch2!(App);
