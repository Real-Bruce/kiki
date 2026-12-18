use std::cell::Cell;
use std::ffi::c_void;
use std::mem::size_of;
use std::panic::catch_unwind;
use std::ptr;

use objc2_foundation::{NSString, NSUserDefaults};

use crate::engine::Status;

pub(crate) type Callback = extern "C" fn();
const SIGNATURE: u32 = u32::from_be_bytes(*b"kiki");
const NOT_HANDLED: i32 = -9874;
const KEYBOARD: u32 = u32::from_be_bytes(*b"keyb");
const HOTKEY_PRESSED: u32 = 5;
const HOTKEY_EXCLUSIVE: u32 = 1;

#[repr(C)]
#[derive(Clone, Copy, Eq, PartialEq)]
pub(crate) struct Shortcut {
    pub key_code: u32,
    pub modifiers: u32,
}

impl Shortcut {
    const DEFAULT: Self = Self {
        key_code: 18,
        modifiers: 1 << 12,
    };
    const COMMAND: u32 = 1 << 8;
    const SHIFT: u32 = 1 << 9;
    const OPTION: u32 = 1 << 11;
    const CONTROL: u32 = 1 << 12;

    fn valid(self) -> bool {
        if self.modifiers == 0 {
            // Carbon kVK_F1 through kVK_F12, in function-key order.
            return [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
                .contains(&self.key_code);
        }
        self.key_code <= 127
            && self.modifiers & (Self::COMMAND | Self::OPTION | Self::CONTROL) != 0
            && self.modifiers & !(Self::COMMAND | Self::SHIFT | Self::OPTION | Self::CONTROL) == 0
    }

    pub(crate) fn load() -> Self {
        let defaults = NSUserDefaults::standardUserDefaults();
        let key = NSString::from_str("captureShortcut");
        let value = defaults.integerForKey(&key);
        if let Ok(value) = u32::try_from(value) {
            let shortcut = Self {
                key_code: value & 0xff,
                modifiers: value >> 8,
            };
            if shortcut.valid() {
                return shortcut;
            }
        }
        Self::DEFAULT
    }

    pub(crate) fn store(self) {
        if self != Self::load() {
            let defaults = NSUserDefaults::standardUserDefaults();
            let key = NSString::from_str("captureShortcut");
            defaults.setInteger_forKey(((self.modifiers << 8) | self.key_code) as isize, &key);
        }
    }
}

#[repr(C)]
struct EventType {
    class: u32,
    kind: u32,
}

#[repr(C)]
struct HotkeyId {
    signature: u32,
    id: u32,
}

type EventHandler = extern "C" fn(*mut c_void, *mut c_void, *mut c_void) -> i32;

#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn GetApplicationEventTarget() -> *mut c_void;
    fn InstallEventHandler(
        target: *mut c_void,
        handler: EventHandler,
        count: u32,
        types: *const EventType,
        context: *mut c_void,
        out: *mut *mut c_void,
    ) -> i32;
    fn RemoveEventHandler(handler: *mut c_void) -> i32;
    fn RegisterEventHotKey(
        key_code: u32,
        modifiers: u32,
        id: HotkeyId,
        target: *mut c_void,
        options: u32,
        out: *mut *mut c_void,
    ) -> i32;
    fn UnregisterEventHotKey(hotkey: *mut c_void) -> i32;
    fn GetEventParameter(
        event: *mut c_void,
        name: u32,
        desired_type: u32,
        actual_type: *mut u32,
        size: usize,
        actual_size: *mut usize,
        data: *mut c_void,
    ) -> i32;
}

thread_local! {
    static ACTIVE: Cell<Option<(u32, Callback)>> = const { Cell::new(None) };
}

extern "C" fn handle_event(_: *mut c_void, event: *mut c_void, _: *mut c_void) -> i32 {
    catch_unwind(|| {
        let mut id = HotkeyId {
            signature: 0,
            id: 0,
        };
        // SAFETY: Carbon passes a valid event and we provide storage sized for the requested type.
        let status = unsafe {
            GetEventParameter(
                event,
                u32::from_be_bytes(*b"----"),
                u32::from_be_bytes(*b"hkid"),
                ptr::null_mut(),
                size_of::<HotkeyId>(),
                ptr::null_mut(),
                (&mut id as *mut HotkeyId).cast(),
            )
        };
        if status == 0 && id.signature == SIGNATURE {
            if let Some((_, callback)) = ACTIVE.get().filter(|(active, _)| *active == id.id) {
                callback();
                return 0;
            }
        }
        NOT_HANDLED
    })
    .unwrap_or(NOT_HANDLED)
}

pub(crate) struct Registration {
    handler: *mut c_void,
    hotkey: *mut c_void,
    current: Option<Shortcut>,
    id: u32,
}

impl Registration {
    fn install() -> Result<Self, Status> {
        if ACTIVE.get().is_some() {
            return Err(Status::Busy);
        }
        let mut handler = ptr::null_mut();
        let kind = EventType {
            class: KEYBOARD,
            kind: HOTKEY_PRESSED,
        };
        // SAFETY: Called on the main thread. The callback is a static function and Carbon
        // copies the event type during installation. No Rust or Swift object pointer escapes.
        let status = unsafe {
            InstallEventHandler(
                GetApplicationEventTarget(),
                handle_event,
                1,
                &kind,
                ptr::null_mut(),
                &mut handler,
            )
        };
        if status != 0 || handler.is_null() {
            return Err(Status::HotkeyUnavailable);
        }
        Ok(Self {
            handler,
            hotkey: ptr::null_mut(),
            current: None,
            id: 0,
        })
    }

    pub(crate) fn set(
        slot: &mut Option<Self>,
        shortcut: Shortcut,
        callback: Callback,
    ) -> Result<(), Status> {
        if !shortcut.valid() {
            return Err(Status::Invalid);
        }
        if let Some(registration) = slot {
            return registration.replace(shortcut, callback);
        }
        let mut registration = Self::install()?;
        registration.replace(shortcut, callback)?;
        *slot = Some(registration);
        Ok(())
    }

    fn replace(&mut self, shortcut: Shortcut, callback: Callback) -> Result<(), Status> {
        if self.current == Some(shortcut) {
            ACTIVE.set(Some((self.id, callback)));
            return Ok(());
        }
        let id = if self.id == 1 { 2 } else { 1 };
        let mut candidate = ptr::null_mut();
        // SAFETY: Registration uses the main thread's live application event target and an
        // output pointer valid for this call. The old registration remains live on failure.
        let status = unsafe {
            RegisterEventHotKey(
                shortcut.key_code,
                shortcut.modifiers,
                HotkeyId {
                    signature: SIGNATURE,
                    id,
                },
                GetApplicationEventTarget(),
                HOTKEY_EXCLUSIVE,
                &mut candidate,
            )
        };
        if status != 0 || candidate.is_null() {
            return Err(Status::HotkeyUnavailable);
        }
        if !self.hotkey.is_null() {
            // SAFETY: Both handles came from successful registration and belong to this thread.
            unsafe {
                if UnregisterEventHotKey(self.hotkey) != 0 {
                    UnregisterEventHotKey(candidate);
                    return Err(Status::HotkeyUnavailable);
                }
            }
        }
        self.hotkey = candidate;
        self.current = Some(shortcut);
        self.id = id;
        ACTIVE.set(Some((id, callback)));
        Ok(())
    }
}

impl Drop for Registration {
    fn drop(&mut self) {
        if !self.hotkey.is_null() {
            ACTIVE.set(None);
        }
        // SAFETY: This is the main thread and owns both registrations. A late callback cannot
        // invoke Swift because the active function pointer was cleared first.
        unsafe {
            if !self.hotkey.is_null() {
                UnregisterEventHotKey(self.hotkey);
            }
            RemoveEventHandler(self.handler);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_f1_through_f12_can_be_registered_without_modifiers() {
        for key_code in 0..=127 {
            let shortcut = Shortcut {
                key_code,
                modifiers: 0,
            };
            assert_eq!(
                shortcut.valid(),
                matches!(key_code, 96..=101 | 103 | 109 | 111 | 118 | 120 | 122)
            );
        }
    }

    #[test]
    fn combination_requires_a_supported_modifier_and_valid_key_code() {
        assert!(Shortcut::DEFAULT.valid());
        assert!(
            !Shortcut {
                key_code: 18,
                modifiers: Shortcut::SHIFT
            }
            .valid()
        );
        assert!(
            !Shortcut {
                key_code: 128,
                modifiers: Shortcut::CONTROL
            }
            .valid()
        );
        assert!(
            !Shortcut {
                key_code: 18,
                modifiers: Shortcut::CONTROL | 1
            }
            .valid()
        );
    }
}
