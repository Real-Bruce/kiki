use crate::annotations::{Annotation, Annotations, Vertex, rgb};
use crate::desktop::{Desktop, Frame, RenderLayout, logical_rect};
use crate::document::{CapturePreferences, MAX_TEXT_UTF16, PickSample};
use crate::engine::{Engine, Status};
use crate::long_capture::LongSetup;
use crate::platform::{
    capture,
    hotkey::{Callback, Registration, Shortcut},
    output::{self, EncodedImage, Export},
};
use crate::window_targets::PointRect;
use kiki_core::config::OutputFormat;
use kiki_core::geometry::PixelRect;
use objc2_core_foundation::CFRetained;
use objc2_core_graphics::{CGContext, CGImage};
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
    x: f64,
    y: f64,
    point_width: f64,
    point_height: f64,
    rotation: f64,
}

#[repr(C)]
#[derive(Default)]
struct SelectionView {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
}

#[repr(C)]
struct AnnotationsView {
    items: *const Annotation,
    vertices: *const Vertex,
    count: usize,
    vertex_count: usize,
    layout: RenderLayout,
    flags: u32,
    rgb: u32,
    text_size: u16,
    mosaic_size: u16,
    sequence_size: u16,
    next_sequence: u32,
    width: u8,
}

#[repr(C)]
struct TextDraftView {
    bytes: *const u8,
    length: usize,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    font_size: f64,
    rgb: u32,
}

#[repr(C)]
struct TextInput {
    bytes: *const u8,
    length: usize,
}

impl TextInput {
    // The caller keeps the supplied bytes readable for the lifetime of the returned borrow.
    unsafe fn as_str(&self) -> Result<&str, Status> {
        if self.length > MAX_TEXT_UTF16 * 3 {
            return Err(Status::TooLarge);
        }
        if self.length == 0 {
            return Ok("");
        }
        if self.bytes.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller provides a readable byte slice, and the null case was excluded.
        let input = unsafe { std::slice::from_raw_parts(self.bytes, self.length) };
        std::str::from_utf8(input).map_err(|_| Status::Invalid)
    }
}

impl From<PixelRect> for SelectionView {
    fn from(rect: PixelRect) -> Self {
        let rect = logical_rect(rect);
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
    text: Option<&TextInput>,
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
        // SAFETY: The optional text and its bytes remain readable throughout this call.
        let text = text.map(|text| unsafe { text.as_str() }).transpose()?;
        let (plan, annotations) = engine.document(session)?.export(text)?;
        let snapshot = Export { plan, annotations };
        // SAFETY: The output pointer is still valid and the caller takes ownership of the snapshot.
        unsafe { output.write(Box::into_raw(Box::new(snapshot))) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_export_render(
    export: *const Export,
    corner_radius: u16,
    output: *mut *const CGImage,
) -> Status {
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
        let image = export.render(corner_radius)?;
        // SAFETY: The output pointer is valid and the caller takes ownership of the CF reference.
        unsafe { output.write(CFRetained::into_raw(image).as_ptr()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_mosaic_preview(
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
        let plan = document.plan().ok_or(Status::Pending)?;
        let mosaics = document.mosaics(plan.layout)?;
        if mosaics.is_empty() {
            return Err(Status::Pending);
        }
        let annotations = Annotations {
            mosaics,
            ..Annotations::default()
        };
        // SAFETY: The caller takes ownership of this immutable snapshot.
        unsafe { output.write(Box::into_raw(Box::new(Export { plan, annotations }))) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_export_render_mosaics(
    export: *const Export,
    bounds: *mut SelectionView,
    output: *mut *const CGImage,
) -> Status {
    ffi_status(|| {
        if bounds.is_null() || output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The snapshot stays alive on this thread and the caller provides writable outputs.
        let export = unsafe {
            output.write(ptr::null_mut());
            export.as_ref()
        }
        .ok_or(Status::Invalid)?;
        let (rect, image) = export.render_mosaics()?;
        // SAFETY: Both outputs are still valid; the caller adopts the returned image reference.
        unsafe {
            bounds.write(SelectionView {
                left: f64::from(rect.left),
                top: f64::from(rect.top),
                right: f64::from(rect.right),
                bottom: f64::from(rect.bottom),
            });
            output.write(CFRetained::into_raw(image).as_ptr());
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_image_encode(
    image: *const CGImage,
    format: u32,
    output: *mut *mut EncodedImage,
) -> Status {
    ffi_status(|| {
        if output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller holds the immutable CGImage and provides valid space for the result.
        let image = unsafe {
            output.write(ptr::null_mut());
            image.as_ref()
        }
        .ok_or(Status::Invalid)?;
        let format = match format {
            0 => OutputFormat::Png,
            1 => OutputFormat::Jpeg,
            _ => return Err(Status::Invalid),
        };
        let encoded = output::encode(image, format)?;
        // SAFETY: The output pointer is valid and the caller takes ownership of the encoded buffer.
        unsafe { output.write(Box::into_raw(Box::new(encoded))) };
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
unsafe extern "C" fn kiki_encoded_image_release(image: *mut EncodedImage) {
    if !image.is_null() {
        // SAFETY: The caller returns the encoded allocation exactly once, after any use.
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(image) }));
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_encoded_image_save(
    image: *const EncodedImage,
    path: *const u8,
    length: usize,
) -> Status {
    ffi_status(|| {
        if path.is_null() || !(1..=4096).contains(&length) {
            return Err(Status::Invalid);
        }
        // SAFETY: The immutable image is kept alive and the caller provides readable path bytes.
        let (image, bytes) = unsafe { (image.as_ref(), std::slice::from_raw_parts(path, length)) };
        let image = image.ok_or(Status::Invalid)?;
        let path = std::str::from_utf8(bytes).map_err(|_| Status::Invalid)?;
        if path.contains('\0') {
            return Err(Status::Invalid);
        }
        output::save(image, std::path::Path::new(path)).map_err(|_| Status::Failed)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_encoded_image_publish(image: *const EncodedImage) -> Status {
    ffi_status(|| {
        // SAFETY: The caller keeps the image live and calls on the main thread for AppKit.
        output::publish(unsafe { image.as_ref() }.ok_or(Status::Invalid)?)
    })
}

#[unsafe(no_mangle)]
extern "C" fn kiki_abi_version() -> u32 {
    17
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_edit_long(
    engine: *mut Engine,
    session: u64,
    preferences: CapturePreferences,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive access to the engine on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.edit_long(session, preferences)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_apply_capture_preferences(
    engine: *mut Engine,
    session: u64,
    preferences: CapturePreferences,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive access to the engine on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.apply_preferences(preferences)
    })
}

#[unsafe(no_mangle)]
extern "C" fn kiki_engine_create() -> *mut Engine {
    catch_unwind(|| Box::into_raw(Box::new(Engine::default()))).unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_destroy(engine: *mut Engine) {
    if !engine.is_null() {
        // SAFETY: The caller transfers the unique live allocation from kiki_engine_create.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(engine) })));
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

#[repr(C)]
struct LongProgress {
    phase: u32,
    width: u32,
    height: u32,
    top: u32,
    visible: u32,
    thumbnail: *const Frame,
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_start_stream(engine: *mut Engine, session: u64) -> Status {
    ffi_status(|| {
        // SAFETY: The main-thread caller keeps the engine exclusively borrowed.
        unsafe { engine.as_mut() }
            .ok_or(Status::Invalid)?
            .start_stream(session, crate::long_capture::live::Live::start)
    })
}

#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_stream_fixture(engine: *mut Engine, session: u64) -> Status {
    ffi_status(|| {
        // SAFETY: The test supplies a live engine on its main thread.
        unsafe { engine.as_mut() }
            .ok_or(Status::Invalid)?
            .start_stream(session, crate::long_capture::live::Live::fixture)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_finish_stream(engine: *mut Engine, session: u64) -> Status {
    ffi_status(|| {
        // SAFETY: Serialized main-thread call with a live engine.
        let live = unsafe { engine.as_ref() }
            .ok_or(Status::Invalid)?
            .stream(session)?;
        live.finish();
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_stream_progress(
    engine: *mut Engine,
    session: u64,
    progress: *mut LongProgress,
) -> Status {
    ffi_status(|| {
        if progress.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller keeps the engine alive during the call.
        let update = unsafe { engine.as_ref() }
            .ok_or(Status::Invalid)?
            .stream(session)?
            .poll()?;
        let view = LongProgress {
            phase: update.phase as u32,
            width: update.width,
            height: update.height,
            top: update.top,
            visible: update.visible,
            thumbnail: update.thumbnail.map_or(ptr::null(), Arc::into_raw),
        };
        // SAFETY: The caller grants writable storage and accepts one owned thumbnail.
        unsafe { progress.write(view) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_stream_result(
    engine: *mut Engine,
    session: u64,
    result: *mut *const Frame,
) -> Status {
    ffi_status(|| {
        if result.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: Serialized read of an engine kept alive by the caller.
        let image = unsafe { engine.as_ref() }
            .ok_or(Status::Invalid)?
            .stream(session)?
            .result()?;
        // SAFETY: The caller grants writable storage and accepts one owned image handle.
        unsafe { result.write(Arc::into_raw(image)) };
        Ok(())
    })
}

#[repr(C)]
#[derive(Default)]
struct LongSetupView {
    selection: SelectionView,
    phase: u32,
    display_id: u32,
    width: u32,
    height: u32,
    capture_height: u32,
}

impl LongSetupView {
    fn from_setup(setup: &LongSetup) -> Result<Self, Status> {
        let (phase, region) = match setup {
            LongSetup::SelectOutput { .. } => return Ok(Self::default()),
            LongSetup::SelectReference { region, .. } => (1, region),
            LongSetup::Ready(region) => (2, region),
        };
        let (width, height) = region.output.size().ok_or(Status::Invalid)?;
        let (_, capture_height) = region.capture.size().ok_or(Status::Invalid)?;
        Ok(Self {
            selection: region.selection.into(),
            phase,
            display_id: region.display_id,
            width,
            height,
            capture_height,
        })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_enter_long(
    engine: *mut Engine,
    session: u64,
    reference: u8,
    setup: *mut LongSetupView,
) -> Status {
    ffi_status(|| {
        if reference > 1 {
            return Err(Status::Invalid);
        }
        if setup.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive main-thread access to the live engine.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let view = LongSetupView::from_setup(engine.enter_long(session, reference != 0)?)?;
        // SAFETY: The non-null output points to separate storage for one setup result.
        unsafe { setup.write(view) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_select_long(
    engine: *mut Engine,
    session: u64,
    rect: SelectionView,
    setup: *mut LongSetupView,
) -> Status {
    ffi_status(|| {
        if setup.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive main-thread access to the live engine.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let points = PointRect {
            left: rect.left,
            top: rect.top,
            right: rect.right,
            bottom: rect.bottom,
        };
        let view = LongSetupView::from_setup(engine.select_long(session, points)?)?;
        // SAFETY: The non-null output points to separate storage for one setup result.
        unsafe { setup.write(view) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_take_desktop(
    engine: *mut Engine,
    session: u64,
    desktop: *mut *const Desktop,
) -> Status {
    ffi_status(|| {
        if desktop.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller provides writable storage and grants exclusive main-thread access.
        let engine = unsafe {
            desktop.write(ptr::null());
            engine.as_mut()
        }
        .ok_or(Status::Invalid)?;
        let result = Arc::into_raw(engine.take_desktop(session)?);
        // SAFETY: The caller accepts ownership of the resulting desktop handle.
        unsafe { desktop.write(result) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_desktop_count(desktop: *const Desktop) -> usize {
    // SAFETY: A non-null handle must stay live through the call. The desktop is immutable.
    unsafe { desktop.as_ref() }.map_or(0, |scene| scene.frames.len())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_desktop_frame(
    desktop: *const Desktop,
    index: usize,
    frame: *mut *const Frame,
) -> Status {
    ffi_status(|| {
        if frame.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller holds the immutable desktop and provides writable output storage.
        let desktop = unsafe {
            frame.write(ptr::null());
            desktop.as_ref()
        }
        .ok_or(Status::Invalid)?;
        let image = desktop.frames.get(index).ok_or(Status::Invalid)?;
        // SAFETY: The output points to storage for the caller's independently owned handle.
        unsafe { frame.write(Arc::into_raw(image.clone())) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_desktop_release(desktop: *const Desktop) {
    if !desktop.is_null() {
        // SAFETY: The caller relinquishes an owned desktop handle exactly once.
        let _ = catch_unwind(|| drop(unsafe { Arc::from_raw(desktop) }));
    }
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
                x: frame.bounds.left,
                y: frame.bounds.top,
                point_width: frame.bounds.right - frame.bounds.left,
                point_height: frame.bounds.bottom - frame.bounds.top,
                rotation: frame.rotation,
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
unsafe extern "C" fn kiki_engine_edit(
    engine: *mut Engine,
    session: u64,
    action: u32,
    display_id: u32,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.command(action, display_id)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_stroke_width(
    engine: *mut Engine,
    session: u64,
    width: u8,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.stroke_width(width)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_text_size(engine: *mut Engine, session: u64, size: u16) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.set_text_size(size)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_mosaic_size(
    engine: *mut Engine,
    session: u64,
    size: u16,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.set_mosaic_size(size)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_sequence_size(
    engine: *mut Engine,
    session: u64,
    size: u16,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.set_sequence_size(size)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_annotation_color(
    engine: *mut Engine,
    session: u64,
    rgb: u32,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let [reserved, r, g, b] = rgb.to_be_bytes();
        if reserved != 0 {
            return Err(Status::Invalid);
        }
        engine.document(session)?.annotation_color([r, g, b])
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_annotations(
    engine: *mut Engine,
    session: u64,
    output: *mut *const Annotations,
    view: *mut AnnotationsView,
) -> Status {
    ffi_status(|| {
        if output.is_null() || view.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive main-thread access and writable output storage.
        let engine = unsafe {
            output.write(ptr::null());
            engine.as_mut()
        }
        .ok_or(Status::Invalid)?;
        let document = engine.document(session)?;
        let layout = document
            .plan()
            .map_or_else(RenderLayout::default, |plan| plan.layout);
        let snapshot = Box::new(document.annotations(layout)?);
        let style = document.annotation_style();
        // SAFETY: The checked output buffers are writable. The two arrays remain owned by the
        // snapshot until the caller releases it; the engine and document are not borrowed.
        unsafe {
            view.write(AnnotationsView {
                items: snapshot.items.as_ptr(),
                vertices: snapshot.vertices.as_ptr(),
                count: snapshot.items.len(),
                vertex_count: snapshot.vertices.len(),
                layout,
                flags: document.edit_flags(),
                rgb: rgb(style.color),
                text_size: document.current_text_size(),
                mosaic_size: document.current_mosaic_size(),
                sequence_size: document.current_sequence_size(),
                next_sequence: snapshot.sequence_count + 1,
                width: style.width as u8,
            });
            output.write(Box::into_raw(snapshot));
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_annotations_release(snapshot: *const Annotations) {
    if !snapshot.is_null() {
        // SAFETY: The caller returns the snapshot allocation exactly once, after all view access.
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(snapshot.cast_mut()) }));
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_annotations_draw_text(
    snapshot: *const Annotations,
    index: usize,
    context: *const CGContext,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller retains the immutable snapshot and exclusively uses this valid
        // Core Graphics context for the duration of the synchronous draw.
        let (snapshot, context) = unsafe { (snapshot.as_ref(), context.as_ref()) };
        let text = snapshot
            .and_then(|s| s.texts.get(index))
            .ok_or(Status::Invalid)?;
        text.draw(context.ok_or(Status::Invalid)?)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_annotations_draw_sequence(
    snapshot: *const Annotations,
    index: usize,
    context: *const CGContext,
) -> Status {
    ffi_status(|| {
        // SAFETY: The caller keeps the snapshot alive and exclusively uses the context during draw.
        let (snapshot, context) = unsafe { (snapshot.as_ref(), context.as_ref()) };
        snapshot
            .ok_or(Status::Invalid)?
            .draw_sequence(index, context.ok_or(Status::Invalid)?)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_text_draft(
    engine: *mut Engine,
    session: u64,
    output: *mut TextDraftView,
) -> Status {
    ffi_status(|| {
        if output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive main-thread access and writable output storage.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let (draft, content) = engine
            .document(session)?
            .text_draft()
            .ok_or(Status::Pending)?;
        // SAFETY: The checked output buffer is valid. Content only borrows the document until
        // the caller copies it, before any further engine operation.
        unsafe {
            output.write(TextDraftView {
                bytes: content.as_ptr(),
                length: content.len(),
                x: draft.x,
                y: draft.y,
                width: draft.editor_width(),
                height: draft.height,
                font_size: draft.editor_font(),
                rgb: rgb(draft.color()),
            })
        };
        Ok(())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_commit_text(
    engine: *mut Engine,
    session: u64,
    bytes: *const u8,
    length: usize,
) -> Status {
    ffi_status(|| {
        let text = TextInput { bytes, length };
        // SAFETY: The supplied bytes are kept readable until the synchronous commit returns.
        let content = unsafe { text.as_str()? };
        // SAFETY: The caller grants exclusive access to the engine on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        engine.document(session)?.commit_text(content)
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
unsafe extern "C" fn kiki_engine_pick_sample(
    engine: *mut Engine,
    session: u64,
    x: f64,
    y: f64,
    output: *mut PickSample,
) -> Status {
    ffi_status(|| {
        if output.is_null() {
            return Err(Status::Invalid);
        }
        // SAFETY: The caller grants exclusive engine access on the main thread.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let sample = engine.document(session)?.pick_sample(x, y)?;
        // SAFETY: The caller provided writable storage for the sample descriptor.
        unsafe { output.write(sample) };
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
        job.complete(Desktop::new(vec![frame], None));
        // SAFETY: The validated non-null output points to writable storage for one session ID.
        unsafe { session.write(id) };
        Ok(())
    })
}

#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_editor_fixture(
    engine: *mut Engine,
    width: u32,
    height: u32,
    session: *mut u64,
) -> Status {
    ffi_status(|| {
        use crate::window_targets::{PointRect, WindowCandidate, WindowTargets};

        if session.is_null() || !(1..=4097).contains(&width) || !(1..=200).contains(&height) {
            return Err(Status::Invalid);
        }
        let stride = width * 4 + 8;
        let mut bytes = vec![0; (height * stride) as usize];
        for (y, row) in bytes.chunks_exact_mut(stride as usize).enumerate() {
            for (x, pixel) in row[..width as usize * 4].chunks_exact_mut(4).enumerate() {
                pixel.copy_from_slice(&[x as u8, y as u8, 100, 255]);
            }
        }
        let frame = Frame::new(bytes, width, height, stride, 42)?;
        let bounds =
            |x, y, width, height| PointRect::from_size(x, y, width, height).ok_or(Status::Invalid);
        let windows = WindowTargets::new(
            frame.bounds,
            [
                WindowCandidate {
                    bounds: frame.bounds,
                    owner: 3,
                    level: 20,
                    alpha: 1.0,
                },
                WindowCandidate {
                    bounds: bounds(4.0, 4.0, 20.0, 16.0)?,
                    owner: 1,
                    level: 0,
                    alpha: 1.0,
                },
                WindowCandidate {
                    bounds: bounds(18.0, 12.0, 24.0, 24.0)?,
                    owner: 2,
                    level: 0,
                    alpha: 1.0,
                },
            ],
            0,
            0,
        );
        // SAFETY: The caller grants exclusive access to the engine for the test action.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let (id, job) = engine.begin()?;
        job.complete(Desktop::new(vec![frame], Some(windows)));
        // SAFETY: The caller provides writable storage for one session identifier.
        unsafe { session.write(id) };
        Ok(())
    })
}

#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
unsafe extern "C" fn kiki_engine_begin_mixed_fixture(
    engine: *mut Engine,
    with_gap: u8,
    session: *mut u64,
) -> Status {
    ffi_status(|| {
        use crate::window_targets::PointRect;

        if session.is_null() {
            return Err(Status::Invalid);
        }
        let make = |id, x, size: u32, r| {
            let mut bytes = vec![0; (size * size * 4) as usize];
            for pixel in bytes.chunks_exact_mut(4) {
                pixel.copy_from_slice(&[10, 40, r, 255]);
            }
            let mut frame = Frame::new(bytes, size, size, size * 4, id)?;
            frame.bounds = PointRect::from_size(x, 0., 100., 100.).ok_or(Status::Invalid)?;
            Ok::<_, Status>(frame)
        };
        let right_x = if with_gap == 0 { 0.0 } else { 20.0 };
        let desktop = Desktop::new(
            vec![make(41, -100., 100, 45)?, make(42, right_x, 200, 180)?],
            None,
        )?;
        // SAFETY: The caller grants exclusive access to the main-thread engine.
        let engine = unsafe { engine.as_mut() }.ok_or(Status::Invalid)?;
        let (id, job) = engine.begin()?;
        job.complete(Ok(desktop));
        // SAFETY: The caller provides writable storage for one session ID.
        unsafe { session.write(id) };
        Ok(())
    })
}
