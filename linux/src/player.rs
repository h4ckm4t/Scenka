//! Plays a video file in an endless loop without a gap (GStreamer). The
//! picture is taken frame by frame by the renderer; sound is not decoded.

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app as gst_app;
use gstreamer_video as gst_video;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Without a request for this long (screen off, session locked) decoding stops.
const IDLE: Duration = Duration::from_millis(1500);

pub struct Player {
    pipeline: gst::Element,
    sink: gst_app::AppSink,
    shared: Arc<Shared>,
    first: Option<gst::Sample>,
}

struct Shared {
    started: Instant,
    /// When a frame was last asked for, in ms since `started`.
    asked: AtomicU64,
    quit: AtomicBool,
    error: Mutex<Option<String>>,
}

impl Shared {
    fn now(&self) -> u64 {
        self.started.elapsed().as_millis() as u64
    }
}

impl Player {
    /// Opens the file and waits for its first frame, so that problems (a
    /// missing decoder, a broken file) come back from here.
    pub fn open(path: &Path) -> Result<Player, String> {
        gst::init().map_err(|e| format!("GStreamer: {e}"))?;
        let path = path.canonicalize().map_err(|e| format!("{}: {e}", path.display()))?;
        // GStreamer picks the graphics card's decoder and gives up when that one
        // does not start, e.g. after a driver update without a restart. Scenka's
        // own videos (H.264 in MP4) can then still be decoded by the processor.
        Player::with(&path, automatic).or_else(|reason| Player::with(&path, on_processor).map_err(|_| reason))
    }

    fn with(path: &Path, build: fn(&Path, &gst_app::AppSink) -> Result<gst::Element, String>) -> Result<Player, String> {
        let caps = gst_video::VideoCapsBuilder::new().format(gst_video::VideoFormat::Nv12).build();
        // Frames arrive when they are due. Where the loop closes a few come at
        // once, so there is room for them; when nobody takes them, the oldest go.
        let sink = gst_app::AppSink::builder().caps(&caps).max_buffers(4).drop(true).sync(true).build();
        let pipeline = build(path, &sink)?;

        let shared = Arc::new(Shared {
            started: Instant::now(),
            asked: AtomicU64::new(0),
            quit: AtomicBool::new(false),
            error: Mutex::new(None),
        });
        let mut player = Player { pipeline, sink, shared, first: None };
        player.preroll(path)?;
        player.watch();
        Ok(player)
    }

    fn preroll(&mut self, path: &Path) -> Result<(), String> {
        let bus = self.pipeline.bus().ok_or("GStreamer: brak szyny")?;
        let failed = |player: &Player| {
            let _ = player.pipeline.set_state(gst::State::Null);
        };
        let wait = |player: &Player| -> Result<(), String> {
            let message = bus.timed_pop_filtered(gst::ClockTime::from_seconds(10), &[gst::MessageType::AsyncDone, gst::MessageType::Error]);
            match message.as_ref().map(|m| m.view()) {
                Some(gst::MessageView::AsyncDone(_)) => Ok(()),
                Some(gst::MessageView::Error(error)) => {
                    failed(player);
                    Err(format!("nie da się odtworzyć {}: {}", path.display(), error.error()))
                }
                _ => {
                    failed(player);
                    Err(format!("nie da się odtworzyć {}: brak obrazu", path.display()))
                }
            }
        };
        let _ = self.pipeline.set_state(gst::State::Paused);
        wait(self)?;
        // From now on the end of the file is a segment's end, not the end of
        // the stream, and the next round follows without emptying the queue.
        self.pipeline
            .seek_simple(gst::SeekFlags::FLUSH | gst::SeekFlags::SEGMENT, gst::ClockTime::ZERO)
            .map_err(|_| format!("tego filmu nie da się zapętlić: {}", path.display()))?;
        wait(self)?;
        self.first = self.sink.try_pull_preroll(gst::ClockTime::from_seconds(5));
        if self.first.is_none() {
            failed(self);
            return Err(format!("nie da się odtworzyć {}: brak obrazu", path.display()));
        }
        let _ = self.pipeline.set_state(gst::State::Playing);
        Ok(())
    }

    /// A thread that starts the next round and rests when nobody watches.
    fn watch(&self) {
        let (pipeline, shared) = (self.pipeline.downgrade(), self.shared.clone());
        let bus = self.pipeline.bus();
        std::thread::spawn(move || {
            let Some(bus) = bus else { return };
            let mut resting = false;
            while !shared.quit.load(Ordering::Relaxed) {
                let message = bus.timed_pop(gst::ClockTime::from_mseconds(100));
                let Some(pipeline) = pipeline.upgrade() else { return };
                match message.as_ref().map(|m| m.view()) {
                    Some(gst::MessageView::SegmentDone(_)) => {
                        let _ = pipeline.seek_simple(gst::SeekFlags::SEGMENT, gst::ClockTime::ZERO);
                    }
                    // Some files end the stream anyway: start over from the beginning.
                    Some(gst::MessageView::Eos(_)) => {
                        let _ = pipeline.seek_simple(gst::SeekFlags::FLUSH | gst::SeekFlags::SEGMENT, gst::ClockTime::ZERO);
                    }
                    Some(gst::MessageView::Error(error)) => {
                        *shared.error.lock().unwrap() = Some(error.error().to_string());
                        return;
                    }
                    _ => {}
                }
                let idle = shared.now().saturating_sub(shared.asked.load(Ordering::Relaxed)) > IDLE.as_millis() as u64;
                if idle != resting && !shared.quit.load(Ordering::Relaxed) {
                    resting = idle;
                    let _ = pipeline.set_state(if idle { gst::State::Paused } else { gst::State::Playing });
                }
            }
        });
    }

    /// The next frame, if it is time for one.
    pub fn frame(&mut self) -> Option<gst::Sample> {
        self.shared.asked.store(self.shared.now(), Ordering::Relaxed);
        self.sink.try_pull_sample(gst::ClockTime::ZERO).or_else(|| self.first.take()).inspect(|_| self.first = None)
    }

    pub fn error(&self) -> Option<String> {
        self.shared.error.lock().unwrap().take()
    }
}

fn automatic(path: &Path, sink: &gst_app::AppSink) -> Result<gst::Element, String> {
    let uri = gst::glib::filename_to_uri(path, None).map_err(|e| format!("{}: {e}", path.display()))?;
    let player = gst::ElementFactory::make("playbin")
        .property("uri", uri.as_str())
        .property("video-sink", sink)
        .build()
        .map_err(|_| "brakuje GStreamera (pakiet gstreamer1.0-plugins-base)")?;
    player.set_property_from_str("flags", "video");
    Ok(player)
}

fn on_processor(path: &Path, sink: &gst_app::AppSink) -> Result<gst::Element, String> {
    let chain = "filesrc name=file ! qtdemux ! h264parse ! openh264dec ! videoconvert name=last";
    let pipeline = gst::parse::launch(chain).map_err(|e| e.to_string())?;
    let bin = pipeline.downcast_ref::<gst::Bin>().ok_or("GStreamer: brak potoku")?;
    let part = |name: &str| bin.by_name(name).ok_or("GStreamer: brak elementu");
    part("file")?.set_property("location", path);
    bin.add(sink).and_then(|()| part("last").map_err(|e| gst::glib::bool_error!("{}", e))?.link(sink)).map_err(|e| e.to_string())?;
    Ok(pipeline)
}

impl Drop for Player {
    fn drop(&mut self) {
        self.shared.quit.store(true, Ordering::Relaxed);
        let _ = self.pipeline.set_state(gst::State::Null);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    /// Every frame's brightness is its number, so the order can be checked
    /// across several rounds of the loop.
    #[test]
    fn loop_has_no_gap() {
        check_loop("auto", |path| Player::open(path));
    }

    #[test]
    fn loop_has_no_gap_on_processor() {
        check_loop("cpu", |path| Player::with(path, on_processor));
    }

    fn check_loop(name: &str, open: fn(&Path) -> Result<Player, String>) {
        gst::init().unwrap();
        let file = std::env::temp_dir().join(format!("scenka-loop-{name}-{}.mp4", std::process::id()));
        let made = Command::new("ffmpeg")
            .args(["-v", "error", "-y", "-f", "lavfi", "-i", "nullsrc=s=640x360:r=30:d=2,geq=lum='16+N*3':cb=128:cr=128"])
            .args(["-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "10", "-g", "60"])
            .arg(&file)
            .status();
        if !made.is_ok_and(|s| s.success()) {
            eprintln!("bez ffmpeg nie ma czego sprawdzić");
            return;
        }
        let mut player = open(&file).unwrap();
        let (started, mut frames, mut longest) = (Instant::now(), Vec::new(), Duration::ZERO);
        let mut last = started;
        while started.elapsed() < Duration::from_secs(9) {
            if let Some(sample) = player.frame() {
                let luma = sample.buffer().unwrap().map_readable().unwrap()[640 * 180 + 320];
                frames.push(((f32::from(luma) - 16.0) / 3.0).round() as i32);
                if frames.len() > 5 {
                    longest = longest.max(last.elapsed());
                }
                last = Instant::now();
            }
            std::thread::sleep(Duration::from_millis(3));
        }
        drop(player);
        let _ = std::fs::remove_file(&file);
        let rounds = frames.windows(2).filter(|w| w[1] < w[0]).count();
        let breaks: Vec<_> = frames.windows(2).filter(|w| w[1] != (w[0] + 1) % 60 && w[1] != w[0]).collect();
        eprintln!("{name}: klatek {}, okrążeń {rounds}, najdłuższa przerwa {longest:?}, przeskoki {breaks:?}", frames.len());
        assert!(rounds >= 3, "{frames:?}");
        assert!(breaks.len() <= 2, "{breaks:?}");
        assert!(longest < Duration::from_millis(120), "{longest:?}");
    }
}
