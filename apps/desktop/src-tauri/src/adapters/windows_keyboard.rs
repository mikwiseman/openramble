//! Windows low-level keyboard events. Keep audio and UI work off the hook thread.

use super::held_keys::HeldKeys;
use super::hotkey::Key;
use std::cell::RefCell;
use std::io;
use std::mem::MaybeUninit;
use std::ptr::{null, null_mut};
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::time::{Duration, Instant};
use winapi::shared::minwindef::{LPARAM, LRESULT, WPARAM};
use winapi::um::libloaderapi::GetModuleHandleW;
use winapi::um::winuser::{
    CallNextHookEx, DispatchMessageW, GetAsyncKeyState, GetMessageW, SetWindowsHookExW,
    TranslateMessage, UnhookWindowsHookEx, HC_ACTION, KBDLLHOOKSTRUCT, LLKHF_EXTENDED, LLKHF_UP,
    MSG, VK_CONTROL, VK_LCONTROL, VK_LMENU, VK_LSHIFT, VK_LWIN, VK_MENU, VK_RCONTROL, VK_RMENU,
    VK_RSHIFT, VK_RWIN, VK_SHIFT, WH_KEYBOARD_LL,
};

thread_local! {
    static EVENTS: RefCell<Option<Sender<Transition>>> = const { RefCell::new(None) };
}

struct Transition {
    key: Key,
    pressed: bool,
    at: Instant,
}

fn key(code: u32, scan: u32, flags: u32) -> Key {
    match code as i32 {
        VK_LCONTROL => Key::ControlLeft,
        VK_RCONTROL => Key::ControlRight,
        VK_CONTROL if flags & LLKHF_EXTENDED != 0 => Key::ControlRight,
        VK_CONTROL => Key::ControlLeft,
        VK_LMENU => Key::Alt,
        VK_RMENU => Key::AltGr,
        VK_MENU if flags & LLKHF_EXTENDED != 0 => Key::AltGr,
        VK_MENU => Key::Alt,
        VK_LSHIFT => Key::ShiftLeft,
        VK_RSHIFT => Key::ShiftRight,
        VK_SHIFT if scan == 0x36 => Key::ShiftRight,
        VK_SHIFT => Key::ShiftLeft,
        VK_LWIN => Key::MetaLeft,
        VK_RWIN => Key::MetaRight,
        _ => Key::Other(code),
    }
}

unsafe extern "system" fn hook_event(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION {
        // SAFETY: Windows supplies a valid keyboard event until this callback returns.
        let event = unsafe { &*(lparam as *const KBDLLHOOKSTRUCT) };
        EVENTS.with(|events| {
            if let Some(sender) = events.borrow().as_ref() {
                let _ = sender.send(Transition {
                    key: key(event.vkCode, event.scanCode, event.flags),
                    pressed: event.flags & LLKHF_UP == 0,
                    at: Instant::now(),
                });
            }
        });
    }
    // SAFETY: Forward the original arguments. Windows ignores the hook handle here.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
}

fn message_loop(sender: Sender<Transition>) -> io::Result<()> {
    EVENTS.with(|events| *events.borrow_mut() = Some(sender));
    // SAFETY: The callback has static lifetime and the hook stays on this thread.
    let hook = unsafe {
        SetWindowsHookExW(
            WH_KEYBOARD_LL,
            Some(hook_event),
            GetModuleHandleW(null()),
            0,
        )
    };
    if hook.is_null() {
        return Err(io::Error::last_os_error());
    }

    // GetMessage requires a valid MSG buffer. Passing NULL caused the
    // USER32 crash on Server 2016.
    let mut message = MaybeUninit::<MSG>::uninit();
    let result = loop {
        // SAFETY: The buffer is aligned and writable, and NULL selects this thread's queue.
        match unsafe { GetMessageW(message.as_mut_ptr(), null_mut(), 0, 0) } {
            -1 => break Err(io::Error::last_os_error()),
            0 => break Ok(()),
            // SAFETY: A successful GetMessage call initialized the buffer.
            _ => unsafe {
                TranslateMessage(message.as_ptr());
                DispatchMessageW(message.as_ptr());
            },
        }
    };
    // SAFETY: This thread owns the valid hook handle returned at installation.
    unsafe { UnhookWindowsHookEx(hook) };
    result
}

/// How often a held key is asked about. Nothing is asked while none is held.
const ASK: Duration = Duration::from_millis(100);

/// The code of a modifier, the only kind of key that is held to dictate.
fn code(key: Key) -> Option<i32> {
    Some(match key {
        Key::ControlLeft => VK_LCONTROL,
        Key::ControlRight => VK_RCONTROL,
        Key::Alt => VK_LMENU,
        Key::AltGr => VK_RMENU,
        Key::ShiftLeft => VK_LSHIFT,
        Key::ShiftRight => VK_RSHIFT,
        Key::MetaLeft => VK_LWIN,
        Key::MetaRight => VK_RWIN,
        _ => return None,
    })
}

fn is_down(key: Key) -> bool {
    // SAFETY: The call takes a key code and touches no memory of ours. The
    // highest bit says that the key is down, which makes the number negative.
    code(key).is_some_and(|code| unsafe { GetAsyncKeyState(code) } < 0)
}

pub fn listen(mut on_key: impl FnMut(Key, bool, Instant)) -> io::Result<()> {
    let (sender, events) = mpsc::channel();
    let thread = std::thread::spawn(move || message_loop(sender));
    let mut held = HeldKeys::default();
    loop {
        let next = if held.is_empty() {
            events.recv().map_err(RecvTimeoutError::from)
        } else {
            events.recv_timeout(ASK)
        };
        match next {
            Ok(event) => {
                if code(event.key).is_some() {
                    held.heard(event.key, event.pressed);
                }
                on_key(event.key, event.pressed, event.at);
            }
            Err(RecvTimeoutError::Timeout) => {
                for key in held.let_go(is_down) {
                    on_key(key, false, Instant::now());
                }
            }
            Err(RecvTimeoutError::Disconnected) => break,
        }
    }
    thread
        .join()
        .map_err(|_| io::Error::other("Windows keyboard listener stopped"))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generic_modifier_codes_keep_the_physical_side() {
        assert_eq!(key(VK_CONTROL as u32, 0x1d, 0), Key::ControlLeft);
        assert_eq!(
            key(VK_CONTROL as u32, 0x1d, LLKHF_EXTENDED),
            Key::ControlRight
        );
        assert_eq!(key(VK_SHIFT as u32, 0x36, 0), Key::ShiftRight);
    }

    #[test]
    fn a_modifier_is_asked_about_by_the_code_it_came_with() {
        for vk in [
            VK_LCONTROL,
            VK_RCONTROL,
            VK_LMENU,
            VK_RMENU,
            VK_LSHIFT,
            VK_RSHIFT,
            VK_LWIN,
            VK_RWIN,
        ] {
            assert_eq!(code(key(vk as u32, 0, 0)), Some(vk));
        }
        assert_eq!(code(Key::Other(0x41)), None);
    }
}
