//! Windows paste target detection, layout-independent Ctrl+V, and restore pacing.

use super::inject::{is_windows_shell_surface, InjectError};
use std::mem::{size_of, zeroed};
use std::ptr::null_mut;
use std::time::Duration;
use winapi::shared::minwindef::{DWORD, UINT, WORD};
use winapi::shared::windef::HWND;
use winapi::um::winuser::{
    GetClassNameW, GetForegroundWindow, MapVirtualKeyW, SendInput, SendMessageTimeoutW, INPUT,
    INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, MAPVK_VK_TO_VSC, SMTO_ABORTIFHUNG, SMTO_BLOCK,
    VK_CONTROL, WM_NULL,
};

const WINDOW_TIMEOUT_MS: u32 = 2_000;
const INPUT_GRACE: Duration = Duration::from_millis(100);
const VK_V: WORD = 0x56;
const SCAN_CONTROL_FALLBACK: WORD = 0x1D;
const SCAN_V_FALLBACK: WORD = 0x2F;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct PasteTarget(usize);

impl PasteTarget {
    /// Return the active window if it can plausibly receive a paste.
    ///
    /// A missing foreground window, the desktop (`Progman`/`WorkerW`), or the
    /// taskbar (`Shell_TrayWnd`) has no text cursor; returning `None` lets the
    /// caller keep the words in the Waiting Words block instead of silently
    /// dropping them.
    pub(super) fn foreground() -> Option<Self> {
        // SAFETY: This read only returns an opaque handle or NULL.
        let window = unsafe { GetForegroundWindow() };
        if window.is_null() {
            return None;
        }
        let class_name = window_class_name(window);
        if is_windows_shell_surface(&class_name) {
            return None;
        }
        Some(Self(window as usize))
    }

    pub(super) fn wait_for_input(&self) {
        // SAFETY: Windows resolves the opaque window handle. WM_NULL has
        // no parameters, and we do not need the window procedure's result.
        let responded = unsafe {
            SendMessageTimeoutW(
                self.0 as HWND,
                WM_NULL,
                0,
                0,
                SMTO_ABORTIFHUNG | SMTO_BLOCK,
                WINDOW_TIMEOUT_MS,
                null_mut(),
            )
        } != 0;
        if responded {
            // A sent message can run before the pending keyboard event.
            std::thread::sleep(INPUT_GRACE);
        }
    }
}

fn window_class_name(window: HWND) -> String {
    let mut buffer = [0_u16; 256];
    // SAFETY: `buffer` is writable for `buffer.len()` UTF-16 code units.
    // `winapi` 0.3 declares the output buffer parameter as `LPCWSTR`, so cast
    // from our mutable pointer.
    let len = unsafe {
        GetClassNameW(
            window,
            buffer.as_mut_ptr().cast_const(),
            buffer.len() as i32,
        )
    };
    if len <= 0 {
        return String::new();
    }
    let len = (len as usize).min(buffer.len());
    String::from_utf16_lossy(&buffer[..len])
}

fn scan_code(vk: WORD, fallback: WORD) -> WORD {
    // SAFETY: `MapVirtualKeyW` has no preconditions and returns 0 when unmapped.
    let mapped = unsafe { MapVirtualKeyW(u32::from(vk), MAPVK_VK_TO_VSC) };
    if mapped == 0 || mapped > u32::from(WORD::MAX) {
        fallback
    } else {
        mapped as WORD
    }
}

fn keyboard_input(vk: WORD, scan: WORD, flags: DWORD) -> INPUT {
    // SAFETY: `INPUT` is a C POD struct whose union is initialized below for
    // `INPUT_KEYBOARD`.
    let mut input: INPUT = unsafe { zeroed() };
    input.type_ = INPUT_KEYBOARD;
    unsafe {
        *input.u.ki_mut() = KEYBDINPUT {
            wVk: vk,
            wScan: scan,
            dwFlags: flags,
            time: 0,
            dwExtraInfo: 0,
        };
    }
    input
}

/// Send a layout-independent Ctrl+V using physical virtual keys (`VK_CONTROL` + `VK_V`).
///
/// Sending `Key::Unicode('v')` through `enigo` relies on `VkKeyScanExW` against
/// the foreground window's active keyboard layout. On non-Latin layouts (such
/// as Russian `00000419`) or classic `conhost.exe` consoles where the layout
/// query returns 0, `VkKeyScanExW` fails and `enigo` falls back to
/// `KEYEVENTF_UNICODE('v')`, typing a literal `v` instead of pasting.
pub(super) fn send_paste(
    ready: impl FnOnce() -> Result<(), InjectError>,
) -> Result<(), InjectError> {
    let ctrl_vk = VK_CONTROL as WORD;
    let ctrl_scan = scan_code(ctrl_vk, SCAN_CONTROL_FALLBACK);
    let v_scan = scan_code(VK_V, SCAN_V_FALLBACK);

    let mut inputs = [
        keyboard_input(ctrl_vk, ctrl_scan, 0),
        keyboard_input(VK_V, v_scan, 0),
        keyboard_input(VK_V, v_scan, KEYEVENTF_KEYUP),
        keyboard_input(ctrl_vk, ctrl_scan, KEYEVENTF_KEYUP),
    ];

    ready()?;
    // SAFETY: `inputs` is a valid contiguous array of `INPUT` structs.
    let sent = unsafe {
        SendInput(
            inputs.len() as UINT,
            inputs.as_mut_ptr(),
            size_of::<INPUT>() as i32,
        )
    };
    if sent != inputs.len() as UINT {
        return Err(InjectError::Keystroke(
            "Windows blocked the paste shortcut for the active window".into(),
        ));
    }
    Ok(())
}
