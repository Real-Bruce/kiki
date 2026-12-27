//! One worker owns the stream and the document. The main thread only exchanges
//! control messages and immutable previews, never sample buffers or mutable pixels.
use super::Region;
use crate::{desktop::Frame, engine::Status, platform::stream::Stream};
use kiki_core::{
    image::Image,
    long_image::{Step, Stitcher},
};
use std::{
    collections::VecDeque,
    panic::{AssertUnwindSafe, catch_unwind},
    sync::{Arc, Condvar, Mutex, MutexGuard},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Phase {
    Capturing = 1,
    Unmatched = 2,
    SourceLost = 3,
    Limit = 4,
    Finished = 5,
}

pub(crate) struct Update {
    pub phase: Phase,
    pub width: u32,
    pub height: u32,
    pub top: u32,
    pub visible: u32,
    pub thumbnail: Option<Arc<Frame>>,
}

#[derive(Default)]
struct State {
    frames: VecDeque<Image>,
    error: Option<Status>,
    finishing: bool,
    cancelled: bool,
    closed: bool,
    update: Option<Update>,
    result: Option<Arc<Frame>>,
}

#[derive(Default)]
pub(crate) struct Inbox {
    state: Mutex<State>,
    signal: Condvar,
}

impl Inbox {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn inactive(&self) -> bool {
        let state = self.lock();
        state.cancelled || state.finishing || state.closed || state.error.is_some()
    }

    pub fn send(&self, image: Image) {
        let mut state = self.lock();
        if state.cancelled || state.finishing || state.closed || state.error.is_some() {
            return;
        }
        // Keep the most recent pair. After overload the next seam still has
        // to match the confirmed document, never an inferred scroll distance.
        if state.frames.len() == 2 {
            state.frames.pop_front();
        }
        state.frames.push_back(image);
        self.signal.notify_one();
    }

    pub fn fail(&self, error: Status) {
        let mut state = self.lock();
        if !state.closed && !state.cancelled && !state.finishing {
            state.error.get_or_insert(error);
            self.signal.notify_one();
        }
    }

    fn next(&self) -> Result<Option<Image>, Status> {
        let state = self.lock();
        let (mut state, _) = self
            .signal
            .wait_timeout_while(state, Duration::from_millis(100), |s| {
                s.frames.is_empty() && s.error.is_none() && !s.finishing && !s.cancelled
            })
            .unwrap_or_else(|e| e.into_inner());
        if state.cancelled {
            return Err(Status::Stale);
        }
        if let Some(error) = state.error {
            return Err(error);
        }
        Ok(state.frames.pop_front())
    }

    fn cancel(&self) {
        let mut state = self.lock();
        state.cancelled = true;
        state.frames.clear();
        state.update = None;
        state.result = None;
        self.signal.notify_all();
    }
}

pub(crate) struct Live {
    inbox: Arc<Inbox>,
    worker: JoinHandle<()>,
}

impl Live {
    pub fn start(region: Region) -> Result<Self, Status> {
        let (width, height) = region.capture.size().ok_or(Status::Invalid)?;
        if !Stitcher::fits_frame(width, height) {
            return Err(Status::TooLarge);
        }
        Self::spawn(move |inbox| {
            let stream = Stream::start(region, inbox)?;
            let mut capture = Capture::new(region);
            let status = capture.record(inbox, || stream.valid());
            let stopped = stream.stop();
            capture.complete(inbox, status.and_then(|phase| stopped.map(|_| phase)))
        })
    }

    #[cfg(any(test, debug_assertions))]
    pub fn fixture(region: Region) -> Result<Self, Status> {
        Self::spawn(move |inbox| {
            let mut capture = Capture::new(region);
            let (_, height) = region.output.size().ok_or(Status::Invalid)?;
            for offset in [0, height / 2] {
                let mut image = Image::new(region.capture).map_err(|_| Status::Failed)?;
                let stride = image.stride() as usize;
                for (y, row) in image.pixels_mut().chunks_exact_mut(stride).enumerate() {
                    let [lo, hi, _, _] = (y as u32 + offset).to_le_bytes();
                    for (x, px) in row.chunks_exact_mut(4).enumerate() {
                        px.copy_from_slice(&[lo, hi, x as u8, 255]);
                    }
                }
                inbox.send(image);
            }
            let status = capture.record(inbox, || true);
            capture.complete(inbox, status)
        })
    }

    fn spawn(
        run: impl FnOnce(&Arc<Inbox>) -> Result<(), Status> + Send + 'static,
    ) -> Result<Self, Status> {
        let inbox = Arc::new(Inbox::default());
        let worker_inbox = inbox.clone();
        let worker = thread::Builder::new()
            .name("kiki-scroll".into())
            .spawn(move || {
                let inbox = worker_inbox;
                let result =
                    catch_unwind(AssertUnwindSafe(|| run(&inbox))).unwrap_or(Err(Status::Failed));
                let mut state = inbox.lock();
                state.closed = true;
                state.frames.clear();
                if let Err(error) = result {
                    state.error = Some(error);
                }
            })
            .map_err(|_| Status::Failed)?;
        Ok(Self { inbox, worker })
    }

    pub fn running(&self) -> bool {
        !self.worker.is_finished()
    }

    pub fn cancelled(&self) -> bool {
        self.inbox.lock().cancelled
    }

    pub fn cancel(&self) {
        self.inbox.cancel();
    }

    pub fn finish(&self) {
        self.inbox.lock().finishing = true;
        self.inbox.signal.notify_one();
    }

    pub fn poll(&self) -> Result<Update, Status> {
        let mut state = self.inbox.lock();
        if state.closed && state.result.is_none() {
            return Err(state.error.unwrap_or(Status::Failed));
        }
        if !state.closed
            && state
                .update
                .as_ref()
                .is_some_and(|update| update.phase != Phase::Capturing)
        {
            return Err(Status::Pending);
        }
        state.update.take().ok_or(Status::Pending)
    }

    pub fn result(&self) -> Result<Arc<Frame>, Status> {
        let state = self.inbox.lock();
        state.result.clone().ok_or_else(|| {
            if state.closed {
                state.error.unwrap_or(Status::Failed)
            } else {
                Status::Pending
            }
        })
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        self.cancel();
    }
}

struct Capture {
    region: Region,
    stitch: Option<Stitcher>,
    thumbnail: Option<Arc<Frame>>,
}

fn frame(image: Image, id: u32) -> Result<Arc<Frame>, Status> {
    let (width, height) = image.bounds().size().ok_or(Status::Invalid)?;
    let stride = image.stride();
    Frame::new(image.into_pixels(), width, height, stride, id).map(Arc::new)
}

impl Capture {
    fn new(region: Region) -> Self {
        Self {
            region,
            stitch: None,
            thumbnail: None,
        }
    }

    fn record(&mut self, inbox: &Inbox, valid: impl Fn() -> bool) -> Result<Phase, Status> {
        let started = Instant::now();
        let mut gap = None;
        loop {
            let incoming = inbox.next()?;
            if !valid() {
                return Err(Status::Stale);
            }
            if let Some(image) = incoming {
                match self.push(image)? {
                    Step::Added => {
                        gap = None;
                        self.publish(inbox, Phase::Capturing, true)?;
                        if self.stitch.as_ref().is_some_and(Stitcher::at_limit) {
                            return Ok(Phase::Limit);
                        }
                    }
                    Step::Known => {
                        gap = None;
                        self.publish(inbox, Phase::Capturing, false)?;
                    }
                    Step::Limit => return Ok(Phase::Limit),
                    Step::Unmatched => {
                        gap.get_or_insert_with(Instant::now);
                    }
                }
            } else if inbox.lock().finishing {
                return Ok(if gap.is_some() {
                    Phase::Unmatched
                } else {
                    Phase::Finished
                });
            }
            // Give an elastic bounce or an intermediate repaint time to settle.
            if gap.is_some_and(|at| at.elapsed() >= Duration::from_millis(300)) {
                return Ok(Phase::Unmatched);
            }
            if self.stitch.is_none() && started.elapsed() >= Duration::from_secs(5) {
                return Err(Status::Failed);
            }
        }
    }

    fn push(&mut self, image: Image) -> Result<Step, Status> {
        if image.bounds() != self.region.capture {
            return Err(Status::Stale);
        }
        if let Some(stitch) = &mut self.stitch {
            return stitch.accept_auto(&image).map_err(|_| Status::Failed);
        }
        self.stitch =
            Some(Stitcher::with_output(image, self.region.output).map_err(|_| Status::TooLarge)?);
        Ok(Step::Added)
    }

    fn publish(&mut self, inbox: &Inbox, phase: Phase, changed: bool) -> Result<(), Status> {
        let stitch = self.stitch.as_ref().ok_or(Status::Failed)?;
        if changed {
            self.thumbnail = Some(frame(
                stitch.thumbnail().map_err(|_| Status::Failed)?,
                self.region.display_id,
            )?);
        }
        let (width, height) = stitch.output_bounds().size().ok_or(Status::Invalid)?;
        let (top, visible) = stitch.viewport();
        let mut state = inbox.lock();
        if state.cancelled {
            return Err(Status::Stale);
        }
        state.update = Some(Update {
            phase,
            width,
            height,
            top: top as u32,
            visible: visible as u32,
            thumbnail: self.thumbnail.clone(),
        });
        Ok(())
    }

    fn complete(mut self, inbox: &Inbox, result: Result<Phase, Status>) -> Result<(), Status> {
        if self.stitch.is_none() {
            return Err(result.err().unwrap_or(Status::Failed));
        }
        let phase = result.unwrap_or(Phase::SourceLost);
        self.publish(inbox, phase, false)?;
        let image = self.stitch.take().ok_or(Status::Failed)?.into_image();
        let result = frame(image, self.region.display_id)?;
        let mut state = inbox.lock();
        if !state.cancelled {
            state.result = Some(result);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::window_targets::PointRect;
    use kiki_core::geometry::PixelRect;

    fn region() -> Region {
        let bounds = PixelRect {
            left: 0,
            top: 0,
            right: 80,
            bottom: 100,
        };
        Region {
            display_id: 7,
            screen: PointRect::from_size(0., 0., 80., 100.).unwrap(),
            rotation: 0.,
            native_size: (80, 100),
            selection: bounds,
            output: bounds,
            capture: bounds,
        }
    }

    fn rows(top: u16) -> Image {
        let mut image = Image::new(region().capture).unwrap();
        for (number, row) in (top..).zip(image.pixels_mut().chunks_exact_mut(320)) {
            let [lo, hi] = number.to_le_bytes();
            for px in row.chunks_exact_mut(4) {
                px.copy_from_slice(&[lo, hi, 33, 255]);
            }
        }
        image
    }

    #[test]
    fn first_frame_at_height_cap_finishes_without_waiting_for_a_second_frame() {
        let mut region = region();
        region.capture.bottom = 32768;
        region.output = region.capture;
        let inbox = Inbox::default();
        inbox.send(Image::new(region.capture).unwrap());
        inbox.lock().finishing = true;
        let mut capture = Capture::new(region);
        let result = capture.record(&inbox, || true);
        assert_eq!(result, Ok(Phase::Limit));
        capture.complete(&inbox, result).unwrap();
        assert_eq!(inbox.lock().result.as_ref().unwrap().height, 32768);
        region.capture.bottom += 1;
        assert_eq!(Live::start(region).err(), Some(Status::TooLarge));
    }

    #[test]
    fn cancel_and_immediate_reopen_release_workers_callbacks_and_images_100_times() {
        use crate::{desktop::Desktop, engine::Engine};

        fn begin(engine: &mut Engine) -> u64 {
            let (id, job) = engine.begin().unwrap();
            let desktop = Desktop::new(
                vec![Frame::new(vec![0; 32000], 80, 100, 320, 7).unwrap()],
                None,
            )
            .unwrap();
            let frozen = Arc::downgrade(&desktop.frames[0]);
            job.complete(Ok(desktop));
            engine.take_desktop(id).unwrap();
            engine.enter_long(id, false).unwrap();
            engine.select_long(id, region().screen).unwrap();
            assert!(frozen.upgrade().is_none());
            let deadline = Instant::now() + Duration::from_secs(3);
            while let Err(error) = engine.start_stream(id, Live::fixture) {
                assert_eq!(error, Status::Busy);
                assert!(Instant::now() < deadline);
                thread::sleep(Duration::from_millis(1));
            }
            id
        }

        let mut engine = Engine::default();
        let mut previous = std::sync::Weak::<Inbox>::new();
        for _ in 0..100 {
            let first = begin(&mut engine);
            assert!(previous.upgrade().is_none());
            let cancelled = Arc::downgrade(&engine.stream(first).unwrap().inbox);
            engine.cancel(first).unwrap();
            if let Some(inbox) = cancelled.upgrade() {
                inbox.send(rows(90));
                assert!(inbox.lock().frames.is_empty());
            }
            let second = begin(&mut engine);
            assert!(cancelled.upgrade().is_none());
            assert_eq!(engine.stream(first).err(), Some(Status::Stale));
            let live = engine.stream(second).unwrap();
            previous = Arc::downgrade(&live.inbox);
            let deadline = Instant::now() + Duration::from_secs(3);
            loop {
                if live.poll().is_ok_and(|progress| progress.height == 150) {
                    break;
                }
                assert!(Instant::now() < deadline);
                thread::sleep(Duration::from_millis(1));
            }
            live.finish();
            while live.running() {
                assert!(Instant::now() < deadline);
                thread::sleep(Duration::from_millis(1));
            }
            let update = live.poll().unwrap();
            assert_eq!(update.phase, Phase::Finished);
            let preview = Arc::downgrade(update.thumbnail.as_ref().unwrap());
            drop(update);
            let image = Arc::downgrade(&live.result().unwrap());
            engine.cancel(second).unwrap();
            assert!(preview.upgrade().is_none() && image.upgrade().is_none());
        }
        drop(engine);
        assert!(previous.upgrade().is_none());
    }

    #[test]
    fn bounded_backlog_rejects_gaps_and_keeps_the_confirmed_result() {
        let inbox = Inbox::default();
        let mut capture = Capture::new(region());
        capture.push(rows(0)).unwrap();
        for top in [40, 80, 120, 160] {
            inbox.send(rows(top));
        }
        assert_eq!(inbox.lock().frames.len(), 2);
        inbox.lock().finishing = true;
        let status = capture.record(&inbox, || true);
        assert_eq!(status, Ok(Phase::Unmatched));
        capture.complete(&inbox, status).unwrap();
        let state = inbox.lock();
        assert_eq!(state.result.as_ref().unwrap().bytes, rows(0).pixels());
        assert_eq!(state.update.as_ref().unwrap().phase, Phase::Unmatched);
    }

    #[test]
    fn target_loss_preserves_last_preview_and_ignores_the_changed_frame() {
        let inbox = Inbox::default();
        let mut capture = Capture::new(region());
        inbox.send(rows(0));
        inbox.send(rows(40));
        let status = capture.record(&inbox, || !inbox.lock().frames.is_empty());
        assert_eq!(status, Err(Status::Stale));
        capture.complete(&inbox, status).unwrap();
        let state = inbox.lock();
        let update = state.update.as_ref().unwrap();
        assert_eq!(update.phase, Phase::SourceLost);
        assert_eq!(update.thumbnail.as_ref().unwrap().bytes, rows(0).pixels());
        assert_eq!(state.result.as_ref().unwrap().bytes, rows(0).pixels());
    }

    #[test]
    fn finish_drains_pending_rows_and_cancel_discards_late_callbacks() {
        let inbox = Inbox::default();
        let mut capture = Capture::new(region());
        inbox.send(rows(0));
        inbox.send(rows(60));
        inbox.lock().finishing = true;
        let status = capture.record(&inbox, || true);
        assert_eq!(status, Ok(Phase::Finished));
        capture.complete(&inbox, status).unwrap();
        let state = inbox.lock();
        let update = state.update.as_ref().unwrap();
        assert_eq!(
            (update.width, update.height, update.top, update.visible),
            (80, 160, 60, 100)
        );
        let result = state.result.as_ref().unwrap();
        assert_eq!(&result.bytes[..32000], rows(0).pixels());
        assert_eq!(&result.bytes[60 * 320..], rows(60).pixels());
        drop(state);
        inbox.cancel();
        inbox.send(rows(90));
        inbox.fail(Status::Failed);
        let state = inbox.lock();
        assert!(state.frames.is_empty() && state.update.is_none() && state.result.is_none());
        assert!(state.error.is_none());
    }
}
