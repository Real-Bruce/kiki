#ifndef KIKI_MACOS_H
#define KIKI_MACOS_H

#include <stddef.h>
#include <stdint.h>
#include <CoreGraphics/CGImage.h>

typedef struct KikiEngine KikiEngine;
typedef struct KikiDesktop KikiDesktop;
typedef struct KikiFrame KikiFrame;
typedef struct KikiExport KikiExport;
typedef struct KikiEncodedImage KikiEncodedImage;
typedef struct KikiAnnotations KikiAnnotations;

typedef int32_t KikiStatus;
enum {
    KIKI_OK = 0,
    KIKI_INVALID = 1,
    KIKI_BUSY = 2,
    KIKI_PENDING = 3,
    KIKI_STALE = 4,
    KIKI_FAILED = 5,
    KIKI_NO_PERMISSION = 6,
    KIKI_HOTKEY_UNAVAILABLE = 7,
    KIKI_TOO_LARGE = 8,
    KIKI_UNSUPPORTED_CAPTURE_COLOR = 9,
};

// The frame owns premultiplied BGRA8 bytes in sRGB, top row first.
typedef struct KikiFrameView {
    const uint8_t *bytes;
    size_t length;
    uint32_t width;
    uint32_t height;
    uint32_t row_bytes;
    uint32_t display_id;
    double x, y, point_width, point_height, rotation;
} KikiFrameView;

typedef struct KikiShortcut {
    uint32_t key_code;
    uint32_t modifiers;
} KikiShortcut;

typedef struct KikiSelection {
    double left, top, right, bottom;
} KikiSelection;

enum { KIKI_LONG_SELECT_OUTPUT = 0, KIKI_LONG_SELECT_REFERENCE = 1, KIKI_LONG_READY = 2 };
typedef struct KikiLongSetup {
    KikiSelection selection; // Original output in Quartz points.
    uint32_t phase, display_id, width, height, capture_height; // Native pixels.
} KikiLongSetup;

// Position in Quartz points, pixel scale on each axis, and exported pixel dimensions.
typedef struct KikiRenderLayout {
    double x, y, sx, sy;
    uint32_t width, height;
} KikiRenderLayout;

enum { KIKI_DRAG_BEGIN = 1, KIKI_DRAG_UPDATE = 2, KIKI_DRAG_END = 3 };
enum {
    KIKI_ARROW = 1, KIKI_UNDO = 2, KIKI_REDO = 3, KIKI_DELETE = 4, KIKI_FULL_SCREEN = 5,
    KIKI_RECTANGLE = 6, KIKI_PEN = 7, KIKI_TEXT = 8, KIKI_MOSAIC = 9,
    KIKI_SEQUENCE = 10, KIKI_PICKER = 11,
};
enum {
    KIKI_ARROW_ACTIVE = 1, KIKI_CAN_UNDO = 2, KIKI_DRAG_ACTIVE = 4,
    KIKI_RECTANGLE_ACTIVE = 8, KIKI_PEN_ACTIVE = 16, KIKI_PEN_LIMIT = 32,
    KIKI_ANNOTATION_DRAG = 64, KIKI_TEXT_ACTIVE = 128, KIKI_TEXT_DRAFT = 256, KIKI_MOSAIC_ACTIVE = 512,
    KIKI_SEQUENCE_ACTIVE = 1024, KIKI_PICKER_ACTIVE = 2048,
};

typedef struct KikiVertex { double x, y; } KikiVertex;
enum { KIKI_SHAPE_ARROW = 1, KIKI_SHAPE_RECTANGLE = 2, KIKI_SHAPE_PEN = 3, KIKI_SHAPE_TEXT = 4,
    KIKI_SHAPE_MOSAIC = 5, KIKI_SHAPE_SEQUENCE = 6 };
// Arrow vertices are start, tip, stem, left and right. Rectangles and mosaics use eight clockwise handles
// from the top-left corner. A one-point pen path renders as a dot. Selected text has four frame
// corners, the rotation stem origin and the rotation handle, in that order. Mosaic width is the tile size.
// A sequence annotation has one center vertex and uses width as its diameter.
typedef struct KikiAnnotation {
    size_t first, count;
    double width;
    uint32_t rgb, kind, selected, number;
    size_t text_index;
} KikiAnnotation;

typedef struct KikiAnnotationsView {
    const KikiAnnotation *items;
    const KikiVertex *vertices;
    size_t count, vertex_count;
    KikiRenderLayout layout;
    uint32_t flags, rgb;
    uint16_t text_size, mosaic_size, sequence_size;
    uint32_t next_sequence;
    uint8_t width;
} KikiAnnotationsView;

typedef struct KikiTextDraft {
    const uint8_t *bytes;
    size_t length;
    double x, y, width, height, font_size;
    uint32_t rgb;
} KikiTextDraft;

typedef struct KikiTextInput {
    const uint8_t *bytes;
    size_t length;
} KikiTextInput;

typedef struct KikiCapturePreferences {
    uint32_t rgb;
    uint16_t text_size, mosaic_size, sequence_size;
    uint8_t rectangle_width, arrow_width, pen_width;
    uint8_t tools; // Rectangle, arrow, pen, text, mosaic, sequence and picker use bits 0 through 6.
} KikiCapturePreferences;

typedef struct KikiPickSample {
    uint32_t rgb;
    uint8_t present, selection_handle;
} KikiPickSample;

typedef void (*KikiHotkeyCallback)(void);

uint32_t kiki_abi_version(void);

// An engine is created, used serially and destroyed on the main thread.
// Frames do not borrow the engine. Each owned handle must be released once.
KikiEngine *kiki_engine_create(void);
void kiki_engine_destroy(KikiEngine *engine);
KikiStatus kiki_screen_permission(void);
KikiStatus kiki_request_screen_permission(void);
KikiStatus kiki_load_shortcut(KikiShortcut *shortcut);
KikiStatus kiki_engine_set_shortcut(KikiEngine *engine, KikiShortcut shortcut,
    KikiHotkeyCallback on_hotkey);
KikiStatus kiki_engine_begin_capture(KikiEngine *engine, uint64_t *session);
KikiStatus kiki_engine_cancel(KikiEngine *engine, uint64_t session);
// Entry consumes the ordinary editor even when the output needs reselection.
// Subsequent rectangles select the output or its reference according to phase.
KikiStatus kiki_engine_enter_long(KikiEngine *engine, uint64_t session, uint8_t reference,
    KikiLongSetup *setup);
KikiStatus kiki_engine_select_long(KikiEngine *engine, uint64_t session, KikiSelection rect,
    KikiLongSetup *setup);
enum { KIKI_STREAM_CAPTURING = 1, KIKI_STREAM_UNMATCHED = 2, KIKI_STREAM_LOST = 3,
       KIKI_STREAM_LIMIT = 4, KIKI_STREAM_FINISHED = 5, KIKI_STREAM_RECOVERING = 6 };
typedef struct KikiLongProgress {
    uint32_t phase, width, height, top, visible;
    const KikiFrame *thumbnail;
} KikiLongProgress;
// Start and finish are asynchronous. Progress returns KIKI_PENDING between updates.
// Capturing and recovering are live states. Finish either to obtain a result.
// Release each non-null thumbnail and result exactly once with kiki_frame_release.
KikiStatus kiki_engine_start_stream(KikiEngine *engine, uint64_t session);
KikiStatus kiki_engine_finish_stream(KikiEngine *engine, uint64_t session);
KikiStatus kiki_engine_stream_progress(KikiEngine *engine, uint64_t session, KikiLongProgress *progress);
KikiStatus kiki_engine_stream_result(KikiEngine *engine, uint64_t session, const KikiFrame **result);
// Switch a stopped stream to a fixed full-image document. Coordinates are original pixels.
KikiStatus kiki_engine_edit_long(KikiEngine *engine, uint64_t session, KikiCapturePreferences preferences);
KikiStatus kiki_engine_take_desktop(KikiEngine *engine, uint64_t session, const KikiDesktop **desktop);
size_t kiki_desktop_count(const KikiDesktop *desktop);
KikiStatus kiki_desktop_frame(const KikiDesktop *desktop, size_t index, const KikiFrame **frame);
void kiki_desktop_release(const KikiDesktop *desktop);
KikiStatus kiki_frame_view(const KikiFrame *frame, KikiFrameView *view);
void kiki_frame_release(const KikiFrame *frame);

// Logical points use Quartz's top-left main-display origin; other displays may be negative.
KikiStatus kiki_engine_apply_capture_preferences(KikiEngine *engine, uint64_t session,
    KikiCapturePreferences preferences);
KikiStatus kiki_engine_attach_display(KikiEngine *engine, uint64_t session, uint32_t display_id,
    double width, double height);
KikiStatus kiki_engine_drag(KikiEngine *engine, uint64_t session, uint32_t phase, double x, double y,
    uint8_t move_selection);
KikiStatus kiki_engine_selection(KikiEngine *engine, uint64_t session, KikiSelection *selection);
KikiStatus kiki_engine_hover(KikiEngine *engine, uint64_t session, double x, double y,
    KikiSelection *target);
// KIKI_PENDING means there is no active picker or the point is outside the selection.
// A transparent pixel or display gap inside the selection has present == 0.
KikiStatus kiki_engine_pick_sample(KikiEngine *engine, uint64_t session, double x, double y,
    KikiPickSample *sample);
KikiStatus kiki_engine_cancel_gesture(KikiEngine *engine, uint64_t session, uint8_t *changed);
KikiStatus kiki_engine_edit(KikiEngine *engine, uint64_t session, uint32_t action, uint32_t display_id);
// Sizes are in output pixels. Zero width ends the current size adjustment for undo purposes.
KikiStatus kiki_engine_stroke_width(KikiEngine *engine, uint64_t session, uint8_t width);
KikiStatus kiki_engine_text_size(KikiEngine *engine, uint64_t session, uint16_t size);
KikiStatus kiki_engine_mosaic_size(KikiEngine *engine, uint64_t session, uint16_t size);
KikiStatus kiki_engine_sequence_size(KikiEngine *engine, uint64_t session, uint16_t size);
KikiStatus kiki_engine_annotation_color(KikiEngine *engine, uint64_t session, uint32_t rgb);
// View pointers are valid until the returned immutable snapshot is released.
KikiStatus kiki_engine_annotations(KikiEngine *engine, uint64_t session,
    const KikiAnnotations **snapshot, KikiAnnotationsView *view);
void kiki_annotations_release(const KikiAnnotations *snapshot);
// The context is an exclusive synchronous CGContextRef with an output-pixel y-down transform.
KikiStatus kiki_annotations_draw_text(const KikiAnnotations *snapshot, size_t index, void *context);
KikiStatus kiki_annotations_draw_sequence(const KikiAnnotations *snapshot, size_t index, void *context);
// Returns KIKI_PENDING without a draft. Copy the borrowed UTF-8 bytes before the next engine call.
KikiStatus kiki_engine_text_draft(KikiEngine *engine, uint64_t session, KikiTextDraft *view);
KikiStatus kiki_engine_commit_text(KikiEngine *engine, uint64_t session, const uint8_t *bytes, size_t length);

// Export takes an immutable snapshot. With an active editor, supply the current UTF-8 text
// (including an empty slice for empty text). Otherwise pass NULL. Encoding can run off-thread.
KikiStatus kiki_engine_export(KikiEngine *engine, uint64_t session, const KikiTextInput *text,
    KikiExport **export_job);
// The caller owns the returned immutable CGImage (premultiplied BGRA8 in sRGB).
KikiStatus kiki_export_render(const KikiExport *export_job, uint16_t corner_radius, CGImageRef *image);
// The preview snapshot is available during drags. The rendered image bounds use output pixels.
KikiStatus kiki_engine_mosaic_preview(KikiEngine *engine, uint64_t session, KikiExport **export_job);
KikiStatus kiki_export_render_mosaics(const KikiExport *export_job, KikiSelection *bounds, CGImageRef *image);
enum { KIKI_FORMAT_PNG = 0, KIKI_FORMAT_JPEG = 1 };
KikiStatus kiki_image_encode(CGImageRef image, uint32_t format, KikiEncodedImage **encoded);
void kiki_export_release(KikiExport *export_job);
void kiki_encoded_image_release(KikiEncodedImage *image);
KikiStatus kiki_encoded_image_save(const KikiEncodedImage *image, const uint8_t *path, size_t length);
// Pasteboard publication accepts PNG and runs on the main thread.
KikiStatus kiki_encoded_image_publish(const KikiEncodedImage *image);

// Debug builds only. The byte slice is borrowed for the duration of the call.
#ifdef KIKI_DEBUG
KikiStatus kiki_engine_begin_stream_fixture(KikiEngine *engine, uint64_t session);
KikiStatus kiki_engine_begin_fixture(KikiEngine *engine, const uint8_t *label,
    size_t label_length, uint64_t *session);
KikiStatus kiki_engine_begin_editor_fixture(KikiEngine *engine, uint32_t width, uint32_t height,
    uint64_t *session);
KikiStatus kiki_engine_begin_mixed_fixture(KikiEngine *engine, uint8_t with_gap, uint64_t *session);
#endif

#endif
