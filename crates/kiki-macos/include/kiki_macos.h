#ifndef KIKI_MACOS_H
#define KIKI_MACOS_H

#include <stddef.h>
#include <stdint.h>

typedef struct KikiEngine KikiEngine;
typedef struct KikiFrame KikiFrame;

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
};

// The frame owns premultiplied BGRA8 bytes in sRGB, top row first.
typedef struct KikiFrameView {
    const uint8_t *bytes;
    size_t length;
    uint32_t width;
    uint32_t height;
    uint32_t row_bytes;
    uint32_t display_id;
} KikiFrameView;

typedef struct KikiShortcut {
    uint32_t key_code;
    uint32_t modifiers;
} KikiShortcut;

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
KikiStatus kiki_engine_take_frame(KikiEngine *engine, uint64_t session, KikiFrame **frame);
KikiStatus kiki_frame_view(const KikiFrame *frame, KikiFrameView *view);
void kiki_frame_release(KikiFrame *frame);

// Debug builds only. The byte slice is borrowed for the duration of the call.
#ifdef KIKI_DEBUG
KikiStatus kiki_engine_begin_fixture(KikiEngine *engine, const uint8_t *label,
    size_t label_length, uint64_t *session);
#endif

#endif
