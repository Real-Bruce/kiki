use crate::document::Arrow;
use crate::engine::{Engine, Frame, Status};
use crate::platform::{
    capture,
    hotkey::{Callback, Registration, Shortcut},
    output::{self, Export, Png},
};
use kiki_core::geometry::PixelRect;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::sync::Arc;

#[repr(C)]
pub(crate) struct FrameView {
    bytes: *const u8,
    length: usize,
    width: u32,
    height: u32,
    row_bytes: u32,
    display_id: u32,
}

#[repr(C)]
#[derive(Default)]
struct SelectionView {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

impl From<PixelRect> for SelectionView {
    fn from(rect: PixelRect) -> Self {
        Self {
            left: rect.left,
            top: rect.top,
            right: rect.right,
            bottom: rect.bottom,
        }
    }
}

fn ffi_status(call: impl FnOnce() -> Result<(), Status>) -> Status {
    match catch_unwind(AssertUnwindSafe(call)) {
        Ok(Ok(())) => Status::Ok,
        Ok(Err(status)) => status,
        Err(_) => Status::Failed,
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_export(
    engine: *mut Engine,
    session: u64,
    output: *mut *mut Export,
) -> Status {
    ffi_status(|| {
        if output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The main-thread caller grants exclusive engine access and provides valid output.
        let engine = unsafe {
            output.write(ptr::null_mut());
            engine.as_mut()
        }
        .ok_or(Status::Invalid)?;
        let document = engine.document(session)?;
        if document.edit_flags() & 4 != 0 {
            return Err(Status::Busy);
        }
        let selection = document.selection().ok_or(Status::Invalid)?;
        let snapshot = Export {
            frame: document.frame.clone(),
            selection,
            arrows: document.arrows().collect(),
        };
        // SAFETY: The output pointer is still valid and the caller takes ownership of the snapshot.
        unsafe { output.write(Box::into_raw(Box::new(snapshot))) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_export_encode(export: *const Export, output: *mut *mut Png) -> Status {
    ffi_status(|| {
        if output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller keeps the immutable snapshot alive on this thread and provides output storage.
        let export = unsafe {
            output.write(ptr::null_mut());
            export.as_ref()
        }
        .ok_or(Status::Invalid)?;
        let png = export.encode()?;
        // SAFETY: The output pointer is valid and the caller takes ownership of the PNG buffer.
        unsafe { output.write(Box::into_raw(Box::new(png))) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_export_release(export: *mut Export) {
    if !export.is_null() {
        // SAFETY: The caller returns the snapshot allocation exactly once, after any use.
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(export) }));
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_png_release(png: *mut Png) {
    if !png.is_null() {
        // SAFETY: The caller returns the PNG allocation exactly once, after any use.
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(png) }));
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_png_save(png: *const Png, path: *const u8, length: usize) -> Status {
    ffi_status(|| {
        if path.is_null() || !(1..=4096).contains(&length) {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller holds the immutable PNG alive and provides length readable path bytes.
        let (png, bytes) = unsafe { (png.as_ref(), std::slice::from_raw_parts(path, length)) };
        let png = png.ok_or(Status::Invalid)?;
        let path = std::str::from_utf8(bytes).map_err(|_| Status::Invalid)?;
        if path.contains('\0') {
            return Err(Status::Invalid);
        }
        output::save(png, std::path::Path::new(path)).map_err(|_| Status::Failed)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_png_publish(png: *const Png) -> Status {
    ffi_status(|| {
        // SAFETY: The caller keeps the PNG live and calls on the main thread for AppKit.
        output::publish(unsafe { png.as_ref() }.ok_or(Status::Invalid)?)
    })
}

#[unsafe(no_mangle)]
extern "C" fn kiki_abi_version() -> u32 {
    3
}

#[unsafe(no_mangle)]
extern "C" fn kiki_engine_create() -> *mut Engine {
    catch_unwind(|| Box::into_raw(Box::new(Engine::default()))).unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_destroy(engine: *mut Engine) {
    if !engine.is_null() {
        // SAFETY: The caller transfers the unique live allocation from kiki_engine_create.
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(engine) }));
    }
}

#[unsafe(no_mangle)]
extern "C" fn kiki_screen_permission() -> Status {
    ffi_status(|| {
        capture::can_capture()
            .then_some(())
            .ok_or(Status::NoPermission)
    })
}

#[unsafe(no_mangle)]
extern "C" fn kiki_request_screen_permission() -> Status {
    ffi_status(|| {
        capture::request_permission()
            .then_some(())
            .ok_or(Status::NoPermission)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_load_shortcut(shortcut: *mut Shortcut) -> Status {
    ffi_status(|| {
        if shortcut.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller provides writable storage for a shortcut.
        unsafe { shortcut.write(Shortcut::load()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_set_shortcut(
    engine: *mut Engine,
    shortcut: Shortcut,
    on_hotkey: Option<Callback>,
) -> Status {
    ffi_status(|| {
        let callback = on_hotkey.ok_or(Status::Invalid)?;
        // SAFETY: The caller grants exclusive engine access on the main thread for registration.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        Registration::set(&mut engine.hotkey, shortcut, callback)?;
        shortcut.store();
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_capture(engine: *mut Engine, session: *mut u64) -> Status {
    ffi_status(|| {
        if session.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive access to the engine for starting a session.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        if !capture::can_capture() {
            return Err(Status::NoPermission);
        }
        let (id, job) = engine.begin()?;
        let result =
            catch_unwind(AssertUnwindSafe(|| capture::start(&job))).unwrap_or(Err(Status::Failed));
        if let Err(status) = result {
            let _ = engine.cancel(id);
            job.complete(Err(status));
            return Err(status);
        }
        // SAFETY: The caller provides writable storage for a session ID.
        unsafe { session.write(id) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_cancel(engine: *mut Engine, session: u64) -> Status {
    ffi_status(|| {
        // SAFETY: The caller keeps the engine live and serializes calls on the main thread.
        unsafe { engine.as_mut() }
            .ok_or(Status::Invalid)?
            .cancel(session)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_take_frame(
    engine: *mut Engine,
    session: u64,
    frame: *mut *const Frame,
) -> Status {
    ffi_status(|| {
        if frame.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller provides writable output storage and a live, serialized engine.
        let engine = unsafe {
            frame.write(ptr::null());
            engine.as_mut()
        }
        .ok_or(Status::Invalid)?;
        let result = Arc::into_raw(engine.take_frame(session)?);
        // SAFETY: Output storage is still valid and the caller takes ownership of the new frame.
        unsafe { frame.write(result) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_frame_view(frame: *const Frame, view: *mut FrameView) -> Status {
    ffi_status(|| {
        if view.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller keeps the read-only frame live until it finishes reading the view.
        let frame = unsafe { frame.as_ref() }.ok_or(Status::Invalid)?;
        // SAFETY: The caller provides writable storage for the descriptor.
        unsafe {
            view.write(FrameView {
                bytes: frame.bytes.as_ptr(),
                length: frame.bytes.len(),
                width: frame.width,
                height: frame.height,
                row_bytes: frame.row_bytes,
                display_id: frame.display_id,
            });
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_frame_release(frame: *const Frame) {
    if !frame.is_null() {
        // SAFETY: The caller returns the owned frame handle once, after any reads end.
        let _ = catch_unwind(|| drop(unsafe { Arc::from_raw(frame) }));
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_attach_display(
    engine: *mut Engine,
    session: u64,
    display_id: u32,
    width: f64,
    height: f64,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller has exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine
            .document(session)?
            .configure(display_id, width, height)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_drag(
    engine: *mut Engine,
    session: u64,
    phase: u32,
    x: f64,
    y: f64,
    move_selection: u8,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller has exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine
            .document(session)?
            .drag(phase, x, y, move_selection != 0)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_edit(engine: *mut Engine, session: u64, action: u32) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.command(action)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_arrows(
    engine: *mut Engine,
    session: u64,
    arrows: *mut Arrow,
    capacity: usize,
    count: *mut usize,
    flags: *mut u32,
) -> Status {
    ffi_status(|| {
        if count.is_null() || flags.is_null() || (arrows.is_null() && capacity != 0) {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive access to the main-thread engine and writable
        // storage for the two output fields and any provided arrow buffer.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let document = engine.document(session)?;
        let length = document.arrows().count();
        // SAFETY: Both metadata pointers have been checked and accept their respective types.
        unsafe {
            count.write(length);
            flags.write(document.edit_flags());
        }
        if !arrows.is_null() {
            if capacity < length {
                return Err(Status::Invalid);
            }
            for (index, arrow) in document.arrows().enumerate() {
                // SAFETY: The provided capacity covers every written element; the layout is C-compatible.
                unsafe { arrows.add(index).write(arrow) };
            }
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_selection(
    engine: *mut Engine,
    session: u64,
    selection: *mut SelectionView,
) -> Status {
    ffi_status(|| {
        if selection.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller serializes access and keeps the engine alive.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let view = engine
            .document(session)?
            .selection()
            .map(SelectionView::from)
            .unwrap_or_default();
        // SAFETY: The caller provided writable storage for one descriptor.
        unsafe { selection.write(view) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_hover(
    engine: *mut Engine,
    session: u64,
    x: f64,
    y: f64,
    target: *mut SelectionView,
) -> Status {
    ffi_status(|| {
        if target.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller serializes access to a live main-thread engine.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let view = engine
            .document(session)?
            .hover(x, y)
            .map(SelectionView::from)
            .unwrap_or_default();
        // SAFETY: The caller provided writable storage for one descriptor.
        unsafe { target.write(view) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_cancel_gesture(
    engine: *mut Engine,
    session: u64,
    changed: *mut u8,
) -> Status {
    ffi_status(|| {
        if changed.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller has exclusive engine access and writable flag storage.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let cancelled = engine.document(session)?.cancel_gesture();
        // SAFETY: The checked out pointer is writable for one byte.
        unsafe { changed.write(u8::from(cancelled)) };
        Ok(())
    })
}

#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_fixture(
    engine: *mut Engine,
    label: *const u8,
    label_length: usize,
    session: *mut u64,
) -> Status {
    ffi_status(|| {
        if session.is_null() || label.is_null() || label_length > 64 {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller provides label_length readable bytes for this call.
        let bytes = unsafe { std::slice::from_raw_parts(label, label_length) };
        let label = std::str::from_utf8(bytes).map_err(|_| Status::Invalid)?;
        let pixel = u8::try_from(label.chars().count()).map_err(|_| Status::Invalid)?;
        let frame = Frame::new(vec![pixel, 64, 128, 255, 0, 0, 0, 0], 1, 1, 8, 42)?;
        // SAFETY: The caller grants exclusive access to the engine for this call.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let (id, job) = engine.begin()?;
        job.complete(Ok(frame));
        // SAFETY: The validated non-null output points to writable storage for one session ID.
        unsafe { session.write(id) };
        Ok(())
    })
}

#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_editor_fixture(
    engine: *mut Engine,
    session: *mut u64,
) -> Status {
    ffi_status(|| {
        use crate::window_targets::{PointRect, WindowCandidate, WindowTargets};

        if session.is_null() {
            return Err(Status::Invalid);
        }
        let (width, height, stride) = (64_u32, 48_u32, 264_u32);
        let mut bytes = vec![0; (height * stride) as usize];
        for (y, row) in bytes.chunks_exact_mut(stride as usize).enumerate() {
            for (x, pixel) in row[..width as usize * 4].chunks_exact_mut(4).enumerate() {
                pixel.copy_from_slice(&[x as u8, y as u8, 100, 255]);
            }
        }
        let mut frame = Frame::new(bytes, width, height, stride, 42)?;
        let bounds =
            |x, y, width, height| PointRect::from_size(x, y, width, height).ok_or(Status::Invalid);
        frame.windows = Some(WindowTargets::new(
            bounds(-64.0, -48.0, 64.0, 48.0)?,
            [
                WindowCandidate {
                    bounds: bounds(-60.0, -44.0, 20.0, 16.0)?,
                    owner: 1,
                    level: 0,
                    alpha: 1.0,
                },
                WindowCandidate {
                    bounds: bounds(-46.0, -36.0, 24.0, 24.0)?,
                    owner: 2,
                    level: 0,
                    alpha: 1.0,
                },
            ],
            0,
            0,
        ));
        // SAFETY: The caller grants exclusive access to the engine for the test action.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let (id, job) = engine.begin()?;
        job.complete(Ok(frame));
        // SAFETY: The caller provides writable storage for one session identifier.
        unsafe { session.write(id) };
        Ok(())
    })
}
