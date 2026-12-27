use crate::desktop::Desktop;
use crate::document::{CapturePreferences, Document};
use crate::long_capture::{LongSetup, Region, live::Live};
use crate::window_targets::PointRect;
use kiki_core::session::{SessionGate, SessionId};
use std::sync::{Arc, Mutex, MutexGuard};

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Status {
    Ok = 0,
    Invalid = 1,
    Busy = 2,
    Pending = 3,
    Stale = 4,
    Failed = 5,
    NoPermission = 6,
    HotkeyUnavailable = 7,
    TooLarge = 8,
    UnsupportedCaptureColor = 9,
}

enum JobState {
    Pending,
    Cancelled,
    Ready(Result<Desktop, Status>),
    Finished,
}

pub(crate) struct Job(Mutex<JobState>);

impl Job {
    fn state(&self) -> MutexGuard<'_, JobState> {
        self.0.lock().unwrap_or_else(|error| error.into_inner())
    }

    pub(crate) fn complete(&self, result: Result<Desktop, Status>) {
        let mut state = self.state();
        match *state {
            JobState::Pending => *state = JobState::Ready(result),
            JobState::Cancelled => *state = JobState::Finished,
            JobState::Ready(_) | JobState::Finished => {}
        }
    }

    pub(crate) fn is_cancelled(&self) -> bool {
        matches!(*self.state(), JobState::Cancelled | JobState::Finished)
    }
}

#[derive(Default)]
pub(crate) struct Engine {
    gate: SessionGate,
    active: Option<SessionId>,
    job: Option<Arc<Job>>,
    edit: Option<Document>,
    long: Option<LongSetup>,
    live: Option<Live>,
    pub(crate) hotkey: Option<crate::platform::hotkey::Registration>,
}

impl Engine {
    pub(crate) fn begin(&mut self) -> Result<(u64, Arc<Job>), Status> {
        if let Some(job) = &self.job {
            if !matches!(*job.state(), JobState::Finished) {
                return Err(Status::Busy);
            }
        }
        let id = self
            .gate
            .start()
            .map_err(|_| Status::Failed)?
            .ok_or(Status::Busy)?;
        let job = Arc::new(Job(Mutex::new(JobState::Pending)));
        self.job = Some(job.clone());
        self.active = Some(id);
        Ok((id.value(), job))
    }

    fn session(&self, session: u64) -> Result<SessionId, Status> {
        self.active
            .filter(|id| id.value() == session)
            .ok_or(Status::Stale)
    }

    pub(crate) fn cancel(&mut self, session: u64) -> Result<(), Status> {
        self.session(session)?;
        if let Some(job) = &self.job {
            let mut state = job.state();
            match *state {
                JobState::Pending => *state = JobState::Cancelled,
                JobState::Ready(_) => *state = JobState::Finished,
                JobState::Cancelled | JobState::Finished => {}
            }
        }
        self.gate.cancel();
        self.active = None;
        self.edit = None;
        self.long = None;
        if let Some(live) = &self.live {
            live.cancel();
        }
        Ok(())
    }

    pub(crate) fn take_desktop(&mut self, session: u64) -> Result<Arc<Desktop>, Status> {
        let id = self.session(session)?;
        let job = self.job.as_deref().ok_or(Status::Stale)?;
        let result = {
            let mut state = job.state();
            match *state {
                JobState::Pending => return Err(Status::Pending),
                JobState::Cancelled | JobState::Finished => return Err(Status::Stale),
                JobState::Ready(_) => match std::mem::replace(&mut *state, JobState::Finished) {
                    JobState::Ready(result) => result,
                    _ => Err(Status::Failed),
                },
            }
        };
        let desktop = Arc::new(result?);
        let document = Document::new(desktop.clone())?;
        if !self.gate.accept_frame(id) {
            return Err(Status::Stale);
        }
        self.edit = Some(document);
        Ok(desktop)
    }

    pub(crate) fn enter_long(
        &mut self,
        session: u64,
        reference: bool,
    ) -> Result<&LongSetup, Status> {
        self.session(session)?;
        if self.edit.as_ref().is_some_and(|document| document.fixed) {
            return Err(Status::Invalid);
        }
        let document = self.edit.take().ok_or(Status::Stale)?;
        let (desktop, selection) = document.into_long_selection();
        Ok(self
            .long
            .insert(LongSetup::new(desktop, selection, reference)))
    }

    pub(crate) fn select_long(
        &mut self,
        session: u64,
        rect: PointRect,
    ) -> Result<&LongSetup, Status> {
        self.session(session)?;
        let setup = self.long.as_mut().ok_or(Status::Stale)?;
        setup.select(rect)?;
        Ok(setup)
    }

    pub(crate) fn start_stream(
        &mut self,
        session: u64,
        start: fn(Region) -> Result<Live, Status>,
    ) -> Result<(), Status> {
        self.session(session)?;
        if self.live.as_ref().is_some_and(Live::running) {
            return Err(Status::Busy);
        }
        let Some(LongSetup::Ready(region)) = self.long.as_ref() else {
            return Err(Status::Invalid);
        };
        let live = start(*region)?;
        self.long = None;
        self.live = Some(live);
        Ok(())
    }

    pub(crate) fn stream(&self, session: u64) -> Result<&Live, Status> {
        self.session(session)?;
        self.live
            .as_ref()
            .filter(|live| !live.cancelled())
            .ok_or(Status::Stale)
    }

    pub(crate) fn edit_long(
        &mut self,
        session: u64,
        preferences: CapturePreferences,
    ) -> Result<(), Status> {
        let frame = self.stream(session)?.result()?;
        // The finished frame uses one logical unit per original pixel.
        let mut document = Document::new(Arc::new(Desktop {
            bounds: frame.bounds,
            frames: vec![frame],
            windows: None,
        }))?;
        document.apply_preferences(preferences)?;
        document.fix_output()?;
        self.edit = Some(document);
        self.live = None;
        Ok(())
    }

    pub(crate) fn document(&mut self, session: u64) -> Result<&mut Document, Status> {
        self.session(session)?;
        self.edit.as_mut().ok_or(Status::Stale)
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        if let Some(id) = self.active {
            let _ = self.cancel(id.value());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::Frame;

    fn frame() -> Frame {
        Frame::new(vec![10, 20, 30, 255, 0, 0, 0, 0], 1, 1, 8, 42).unwrap()
    }

    fn desktop() -> Desktop {
        Desktop::new(vec![frame()], None).unwrap()
    }

    #[test]
    fn rejects_invalid_dimensions_and_accepts_padding() {
        assert!(Frame::new(vec![], 0, 1, 0, 42).is_err());
        assert!(Frame::new(vec![], u32::MAX, 1, 4, 42).is_err());
        assert!(Frame::new(vec![0; 3], 1, 1, 4, 42).is_err());
        assert_eq!(frame().row_bytes, 8);
    }

    #[test]
    fn late_result_is_released_before_reopen() {
        let mut engine = Engine::default();
        let (first, old_job) = engine.begin().unwrap();
        assert_eq!(engine.take_desktop(first).err(), Some(Status::Pending));
        engine.cancel(first).unwrap();
        assert!(old_job.is_cancelled());
        assert_eq!(engine.begin().err(), Some(Status::Busy));
        old_job.complete(Ok(desktop()));
        let (second, job) = engine.begin().unwrap();
        assert_ne!(first, second);
        assert_eq!(Arc::strong_count(&old_job), 1);
        old_job.complete(Ok(desktop()));
        job.complete(Ok(desktop()));
        assert_eq!(engine.take_desktop(first).err(), Some(Status::Stale));
        assert_eq!(
            engine.take_desktop(second).unwrap().frames[0].display_id,
            42
        );
        assert_eq!(engine.take_desktop(second).err(), Some(Status::Stale));
    }

    #[test]
    fn failed_first_frame_cannot_restore_editor_or_retain_the_frozen_desktop() {
        use kiki_core::{image::Image, long_image::Stitcher};

        let mut engine = Engine::default();
        let (id, job) = engine.begin().unwrap();
        let height = 32_769;
        let frame = Frame::new(vec![0; height as usize * 4], 1, height, 4, 42).unwrap();
        job.complete(Desktop::new(vec![frame], None));
        let desktop = engine.take_desktop(id).unwrap();
        let weak = Arc::downgrade(&desktop);
        drop(desktop);
        engine.document(id).unwrap().command(5, 42).unwrap();
        let LongSetup::Ready(region) = engine.enter_long(id, false).unwrap() else {
            panic!("expected a single-display selection");
        };
        let first = Image::new(region.capture).unwrap();
        assert!(Stitcher::with_output(first, region.output).is_err());
        assert!(weak.upgrade().is_none());
        assert_eq!(engine.document(id).err(), Some(Status::Stale));
        assert_eq!(engine.enter_long(id, false).err(), Some(Status::Stale));
        engine.cancel(id).unwrap();
        assert!(engine.begin().is_ok());
    }

    #[test]
    fn engine_drop_cancels_outstanding_work() {
        let mut engine = Engine::default();
        let (_, job) = engine.begin().unwrap();
        drop(engine);
        assert!(job.is_cancelled());
        assert_eq!(Arc::strong_count(&job), 1);
    }
}
