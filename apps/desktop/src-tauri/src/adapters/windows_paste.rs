//! Give the Windows paste target time to read the clipboard before restoring it.

use std::ptr::null_mut;
use std::time::Duration;
use winapi::shared::windef::HWND;
use winapi::um::winuser::{
    GetForegroundWindow, SendMessageTimeoutW, SMTO_ABORTIFHUNG, SMTO_BLOCK, WM_NULL,
};

const WINDOW_TIMEOUT_MS: u32 = 2_000;
const INPUT_GRACE: Duration = Duration::from_millis(100);

pub(super) struct PasteTarget(usize);

impl PasteTarget {
    pub(super) fn foreground() -> Option<Self> {
        // SAFETY: This read only returns an opaque handle or NULL.
        let window = unsafe { GetForegroundWindow() };
        (!window.is_null()).then_some(Self(window as usize))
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
