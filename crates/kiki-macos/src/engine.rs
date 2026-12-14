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
}

pub(crate) struct Frame {
    pub(crate) bytes: Vec<u8>,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) row_bytes: u32,
    pub(crate) display_id: u32,
}

impl Frame {
    pub(crate) fn new(
        bytes: Vec<u8>,
        width: u32,
        height: u32,
        row_bytes: u32,
        display_id: u32,
    ) -> Result<Self, Status> {
        let packed = width.checked_mul(4).ok_or(Status::Invalid)?;
        let length = (row_bytes as usize)
            .checked_mul(height as usize)
            .ok_or(Status::Invalid)?;
        if width == 0 || height == 0 || row_bytes < packed || bytes.len() != length {
            return Err(Status::Invalid);
        }
        Ok(Self {
            bytes,
            width,
            height,
            row_bytes,
            display_id,
        })
    }
}

enum JobState {
    Pending,
    Cancelled,
    Ready(Result<Frame, Status>),
    Finished,
}

pub(crate) struct Job(Mutex<JobState>);

impl Job {
    fn state(&self) -> MutexGuard<'_, JobState> {
        self.0.lock().unwrap_or_else(|error| error.into_inner())
    }

    pub(crate) fn complete(&self, result: Result<Frame, Status>) {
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
    generation: u64,
    job: Option<Arc<Job>>,
    pub(crate) hotkey: Option<crate::platform::hotkey::Registration>,
}

impl Engine {
    pub(crate) fn begin(&mut self) -> Result<(u64, Arc<Job>), Status> {
        if let Some(job) = &self.job {
            if !matches!(*job.state(), JobState::Finished) {
                return Err(Status::Busy);
            }
        }
        self.generation = self.generation.checked_add(1).ok_or(Status::Failed)?;
        let job = Arc::new(Job(Mutex::new(JobState::Pending)));
        self.job = Some(job.clone());
        Ok((self.generation, job))
    }

    fn job(&self, session: u64) -> Result<&Job, Status> {
        if session != self.generation {
            return Err(Status::Stale);
        }
        self.job.as_deref().ok_or(Status::Stale)
    }

    pub(crate) fn cancel(&self, session: u64) -> Result<(), Status> {
        let mut state = self.job(session)?.state();
        match *state {
            JobState::Pending => *state = JobState::Cancelled,
            JobState::Ready(_) => *state = JobState::Finished,
            JobState::Cancelled | JobState::Finished => return Err(Status::Stale),
        }
        Ok(())
    }

    pub(crate) fn take_frame(&self, session: u64) -> Result<Frame, Status> {
        let mut state = self.job(session)?.state();
        match *state {
            JobState::Pending => Err(Status::Pending),
            JobState::Cancelled | JobState::Finished => Err(Status::Stale),
            JobState::Ready(_) => match std::mem::replace(&mut *state, JobState::Finished) {
                JobState::Ready(result) => result,
                _ => Err(Status::Failed),
            },
        }
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        let _ = self.cancel(self.generation);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> Frame {
        Frame::new(vec![10, 20, 30, 255, 0, 0, 0, 0], 1, 1, 8, 42).unwrap()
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
        assert_eq!(engine.take_frame(first).err(), Some(Status::Pending));
        engine.cancel(first).unwrap();
        assert!(old_job.is_cancelled());
        assert_eq!(engine.begin().err(), Some(Status::Busy));
        old_job.complete(Ok(frame()));
        let (second, job) = engine.begin().unwrap();
        assert_ne!(first, second);
        assert_eq!(Arc::strong_count(&old_job), 1);
        old_job.complete(Ok(frame()));
        job.complete(Ok(frame()));
        assert_eq!(engine.take_frame(first).err(), Some(Status::Stale));
        assert_eq!(engine.take_frame(second).unwrap().display_id, 42);
        assert_eq!(engine.take_frame(second).err(), Some(Status::Stale));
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
