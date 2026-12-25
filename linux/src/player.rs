//! Plays a video file in an endless loop without a gap (GStreamer). The
//! picture is taken frame by frame by the renderer; sound is not decoded.

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app as gst_app;
use gstreamer_video as gst_video;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Later than this, playing goes on from the current frame instead of catching up.
const LOST: Duration = Duration::from_millis(500);

pub struct Player {
    pipeline: gst::Element,
    sink: gst_app::AppSink,
    shared: Arc<Shared>,
    /// The frame that comes next and when it is due.
    next: Option<(gst::Sample, Instant)>,
    /// The frame before it: its time in the video, its length, and when it was due.
    last: Option<(Duration, Duration, Instant)>,
}

struct Shared {
    quit: AtomicBool,
    error: Mutex<Option<String>>,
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
        // Scenka itself decides when a frame is due, see `frame`. A few wait
        // here, and while nobody takes them (screen off) decoding stops.
        let sink = gst_app::AppSink::builder().caps(&caps).max_buffers(3).drop(false).sync(false).build();
        let pipeline = build(path, &sink)?;

        let shared = Arc::new(Shared { quit: AtomicBool::new(false), error: Mutex::new(None) });
        let mut player = Player { pipeline, sink, shared, next: None, last: None };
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
        let _ = self.pipeline.set_state(gst::State::Playing);
        match self.sink.try_pull_sample(gst::ClockTime::from_seconds(5)) {
            Some(sample) => self.schedule(sample),
            None => {
                failed(self);
                return Err(format!("nie da się odtworzyć {}: brak obrazu", path.display()));
            }
        }
        Ok(())
    }

    /// A thread that starts the next round.
    fn watch(&self) {
        let (pipeline, shared) = (self.pipeline.downgrade(), self.shared.clone());
        let bus = self.pipeline.bus();
        std::thread::spawn(move || {
            let Some(bus) = bus else { return };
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
            }
        });
    }

    /// The newest frame that is due, if there is one since the last call.
    pub fn frame(&mut self) -> Option<gst::Sample> {
        let now = Instant::now();
        let mut found = None;
        loop {
            if self.next.is_none() {
                let Some(sample) = self.sink.try_pull_sample(gst::ClockTime::ZERO) else { return found };
                self.schedule(sample);
            }
            match self.next.take() {
                Some((sample, due)) if due <= now => found = Some(sample),
                later => {
                    self.next = later;
                    return found;
                }
            }
        }
    }

    /// Works out when a frame is due: as long after the one before it as in the
    /// video. Where the loop closes, the last frame is shown for its full length.
    fn schedule(&mut self, sample: gst::Sample) {
        let buffer = sample.buffer();
        let time = buffer.and_then(|b| b.pts()).map_or(Duration::ZERO, Duration::from);
        let length = buffer.and_then(|b| b.duration()).map(Duration::from).filter(|d| !d.is_zero());
        let now = Instant::now();
        let due = match self.last {
            None => now,
            Some((before, _, due)) if time > before => due + (time - before),
            Some((_, length, due)) => due + length,
        };
        let due = if due + LOST < now { now } else { due };
        let usual = self.last.map_or(Duration::from_millis(33), |(_, length, _)| length);
        self.last = Some((time, length.unwrap_or(usual), due));
        self.next = Some((sample, due));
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
            .args(["-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "10", "-g", "60", "-bf", "3"])
            .arg(&file)
            .status();
        if !made.is_ok_and(|s| s.success()) {
            eprintln!("bez ffmpeg nie ma czego sprawdzić");
            return;
        }
        let mut player = open(&file).unwrap();
        let (started, mut frames, mut joints) = (Instant::now(), Vec::new(), Vec::new());
        let mut last = started;
        while started.elapsed() < Duration::from_secs(9) {
            if let Some(sample) = player.frame() {
                let luma = sample.buffer().unwrap().map_readable().unwrap()[640 * 180 + 320];
                frames.push(((f32::from(luma) - 16.0) / 3.0).round() as i32);
                if frames.len() > 1 && frames[frames.len() - 1] < frames[frames.len() - 2] {
                    joints.push(last.elapsed());
                }
                last = Instant::now();
            }
            std::thread::sleep(Duration::from_millis(3));
        }
        drop(player);
        let _ = std::fs::remove_file(&file);
        let rounds = frames.windows(2).filter(|w| w[1] < w[0]).count();
        let breaks: Vec<_> = frames.windows(2).filter(|w| w[1] != (w[0] + 1) % 60 && w[1] != w[0]).collect();
        // The middle one: a pause made by the loop comes every time, one made
        // by a busy computer does not.
        joints.sort();
        let pause = joints.get(joints.len() / 2).copied().unwrap_or_default();
        eprintln!("{name}: klatek {}, okrążeń {rounds}, przerwy na łączeniu {joints:?}, przeskoki {breaks:?}", frames.len());
        assert!((267..=273).contains(&frames.len()), "{} klatek zamiast 270", frames.len());
        assert!(rounds >= 3, "{frames:?}");
        assert!(breaks.len() <= 2, "{breaks:?}");
        assert!(pause > Duration::from_millis(25) && pause < Duration::from_millis(45), "{joints:?}");
    }
}
