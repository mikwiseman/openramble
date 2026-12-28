//! Windows paste target detection, layout-independent Ctrl+V, and restore pacing.

use super::inject::{is_windows_shell_surface, windows_app_id_from_path_or_class, InjectError};
use std::mem::{size_of, zeroed};
use std::ptr::null_mut;
use std::time::Duration;
use winapi::shared::minwindef::{DWORD, UINT, WORD};
use winapi::shared::windef::HWND;
use winapi::um::handleapi::CloseHandle;
use winapi::um::processthreadsapi::OpenProcess;
use winapi::um::winbase::QueryFullProcessImageNameW;
use winapi::um::winnt::PROCESS_QUERY_LIMITED_INFORMATION;
use winapi::um::winuser::{
    GetAsyncKeyState, GetClassNameW, GetForegroundWindow, GetWindowThreadProcessId, IsIconic,
    MapVirtualKeyW, SendInput, SendMessageTimeoutW, SetForegroundWindow, ShowWindowAsync, INPUT,
    INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, MAPVK_VK_TO_VSC,
    SMTO_ABORTIFHUNG, SMTO_BLOCK, SW_RESTORE, VK_CONTROL, VK_LCONTROL, VK_LMENU, VK_LSHIFT,
    VK_LWIN, VK_RMENU, VK_RSHIFT, VK_RWIN, WM_NULL,
};

const WINDOW_TIMEOUT_MS: u32 = 2_000;
const INPUT_GRACE: Duration = Duration::from_millis(100);
const VK_V: WORD = 0x56;
const SCAN_CONTROL_FALLBACK: WORD = 0x1D;
const SCAN_V_FALLBACK: WORD = 0x2F;

/// Written on every key that Ramble types itself: the listener knows them by it.
pub(super) const OWN: usize = 0x5261_6D62;

/// A key that no keyboard has and that does nothing. Windows opens the menu of
/// a window, or Start, when Alt or the Windows key comes up and no other key was
/// pressed meanwhile. This is the other key.
const NO_KEY: WORD = 0xE8;

/// What a hand may hold that would make another shortcut of Ctrl+V. The right
/// Ctrl is not among them: it changes nothing.
const HOLDABLE: [i32; 7] = [
    VK_LCONTROL,
    VK_LSHIFT,
    VK_RSHIFT,
    VK_LMENU,
    VK_RMENU,
    VK_LWIN,
    VK_RWIN,
];

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct PasteTarget(usize);

impl PasteTarget {
    #[cfg(test)]
    pub(super) fn synthetic() -> Self {
        Self(1)
    }

    /// Return the active window and its application identifier if it can
    /// plausibly receive a paste.
    ///
    /// A missing foreground window, the desktop (`Progman`/`WorkerW`), or the
    /// taskbar (`Shell_TrayWnd`) has no text cursor, and neither has a window
    /// still on its way out of the taskbar; returning `None` lets the
    /// caller keep the words in the Waiting Words block instead of silently
    /// dropping them.
    pub(super) fn foreground() -> Option<(Self, Option<String>)> {
        // SAFETY: These reads only return an opaque handle or NULL, and take one.
        let window = unsafe { GetForegroundWindow() };
        if window.is_null() || unsafe { IsIconic(window) } != 0 {
            return None;
        }
        let class_name = window_class_name(window);
        if is_windows_shell_surface(&class_name) {
            return None;
        }
        let exe_path = window_process_path(window);
        let app_id = windows_app_id_from_path_or_class(exe_path.as_deref(), &class_name);
        Some((Self(window as usize), app_id))
    }

    /// Ask Windows to put this window in front, out of the taskbar if need be.
    ///
    /// Windows lets a program do that only when the last key or click was the
    /// program's own, and a dictation has neither. The key that does nothing
    /// is one. Tried on Windows Server 2025: without it no window came in 48
    /// tries, with it all 50 did, within 3 ms.
    pub(super) fn ask_for_the_front(&self) {
        let window = self.0 as HWND;
        // SAFETY: Windows resolves the opaque handle, also that of a window
        // that is gone. The restore does not wait for the window to answer.
        if unsafe { IsIconic(window) } != 0 {
            unsafe { ShowWindowAsync(window, SW_RESTORE) };
        }
        type_keys(&[(NO_KEY, true), (NO_KEY, false)]);
        // SAFETY: As above.
        unsafe { SetForegroundWindow(window) };
    }

    /// The program the window belongs to, or 0 for one that is gone.
    pub(super) fn process(&self) -> u32 {
        process_of(self.0 as HWND)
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

fn process_of(window: HWND) -> DWORD {
    let mut pid: DWORD = 0;
    // SAFETY: Windows resolves the opaque handle and `pid` is a valid stack pointer.
    unsafe {
        GetWindowThreadProcessId(window, &mut pid);
    }
    pid
}

fn window_process_path(window: HWND) -> Option<String> {
    let pid = process_of(window);
    if pid == 0 {
        return None;
    }
    // SAFETY: Request read-only limited process metadata and close non-null handles.
    let handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
    if handle.is_null() {
        return None;
    }
    let mut buffer = [0_u16; 1024];
    let mut len = buffer.len() as DWORD;
    // SAFETY: `buffer` is writable for `len` UTF-16 code units.
    let ok = unsafe { QueryFullProcessImageNameW(handle, 0, buffer.as_mut_ptr(), &mut len) };
    // SAFETY: `handle` is non-null and owned by this function.
    unsafe {
        CloseHandle(handle);
    }
    if ok == 0 || len == 0 {
        return None;
    }
    let len = (len as usize).min(buffer.len());
    Some(String::from_utf16_lossy(&buffer[..len]))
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

fn keyboard_input(vk: WORD, is_down: bool) -> INPUT {
    let fallback = match vk {
        VK_V => SCAN_V_FALLBACK,
        _ if i32::from(vk) == VK_CONTROL => SCAN_CONTROL_FALLBACK,
        _ => 0,
    };
    let is_extended = [VK_RMENU, VK_LWIN, VK_RWIN].contains(&i32::from(vk));
    let up = if is_down { 0 } else { KEYEVENTF_KEYUP };
    let extended = if is_extended {
        KEYEVENTF_EXTENDEDKEY
    } else {
        0
    };
    // SAFETY: `INPUT` is a C POD struct whose union is initialized below for
    // `INPUT_KEYBOARD`.
    let mut input: INPUT = unsafe { zeroed() };
    input.type_ = INPUT_KEYBOARD;
    unsafe {
        *input.u.ki_mut() = KEYBDINPUT {
            wVk: vk,
            wScan: scan_code(vk, fallback),
            dwFlags: up | extended,
            time: 0,
            dwExtraInfo: OWN,
        };
    }
    input
}

/// The keys of one paste, in order, and whether each goes down.
///
/// What a hand holds goes up for the chord and is down again after it, all in
/// one piece: the person may hold the key for the next dictation already.
fn chord(held: &[WORD]) -> Vec<(WORD, bool)> {
    let ctrl = VK_CONTROL as WORD;
    let quiet: &[_] = if held.is_empty() {
        &[]
    } else {
        &[(NO_KEY, true), (NO_KEY, false)]
    };
    let let_go = held.iter().map(|key| (*key, false));
    let put_back = held.iter().rev().map(|key| (*key, true));
    let paste = [(ctrl, true), (VK_V, true), (VK_V, false), (ctrl, false)];
    let mut keys = quiet.to_vec();
    keys.extend(let_go);
    keys.extend(paste);
    keys.extend(put_back);
    keys.extend(quiet);
    keys
}

/// Whether Windows took every key.
fn type_keys(keys: &[(WORD, bool)]) -> bool {
    let typed = keys
        .iter()
        .map(|(vk, is_down)| keyboard_input(*vk, *is_down));
    let mut inputs: Vec<INPUT> = typed.collect();
    // SAFETY: `inputs` is a valid contiguous array of `INPUT` structs.
    let sent = unsafe {
        SendInput(
            inputs.len() as UINT,
            inputs.as_mut_ptr(),
            size_of::<INPUT>() as i32,
        )
    };
    sent == inputs.len() as UINT
}

/// The dictation key is an Alt and is down now. Let go alone, it would open the
/// menu of the window, and the words would be pasted into the menu.
pub fn keep_menu_closed() {
    type_keys(&[(NO_KEY, true), (NO_KEY, false)]);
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
    ready()?;
    // SAFETY: The call takes a key code and touches no memory of ours. The
    // highest bit says that the key is down, which makes the number negative.
    let is_held = |vk: &i32| unsafe { GetAsyncKeyState(*vk) } < 0;
    let held = HOLDABLE.into_iter().filter(is_held);
    let held: Vec<WORD> = held.map(|vk| vk as WORD).collect();
    if !type_keys(&chord(&held)) {
        return Err(InjectError::Keystroke(
            "Windows blocked the paste shortcut for the active window".into(),
        ));
    }
    Ok(())
}

/// Only ordinary editable controls have the range and selection contract
/// below. Never read a password control or replace in a custom text view.
pub(crate) struct Field {
    window: PasteTarget,
    process: u32,
    control: usize,
}

impl Field {
    pub(crate) fn focused(target: &super::inject::Target) -> Option<Self> {
        let process = target.window.process();
        if process == 0 || process == std::process::id() {
            return None;
        }
        let mut field = Self {
            window: target.window,
            process,
            control: 0,
        };
        field.control = field.current()?;
        Some(field)
    }

    fn current(&self) -> Option<usize> {
        use winapi::um::winuser::{
            GetGUIThreadInfo, GetWindowLongW, ES_PASSWORD, ES_READONLY, GUITHREADINFO, GWL_STYLE,
        };
        // SAFETY: handles are opaque and the structure is initialized with
        // its required size. No pointer into the other process is used.
        unsafe {
            let hwnd = self.window.0 as HWND;
            if GetForegroundWindow() != hwnd || self.window.process() != self.process {
                return None;
            }
            let thread = GetWindowThreadProcessId(hwnd, null_mut());
            let mut info: GUITHREADINFO = zeroed();
            info.cbSize = size_of::<GUITHREADINFO>() as DWORD;
            if thread == 0 || GetGUIThreadInfo(thread, &mut info) == 0 {
                return None;
            }
            let edit = info.hwndFocus;
            if edit.is_null()
                || process_of(edit) != self.process
                || !window_class_name(edit).eq_ignore_ascii_case("Edit")
            {
                return None;
            }
            let style = GetWindowLongW(edit, GWL_STYLE) as DWORD;
            if style == 0 || style & (ES_PASSWORD | ES_READONLY) != 0 {
                return None;
            }
            Some(edit as usize)
        }
    }

    // SAFETY: caller supplies the corresponding system message parameters.
    unsafe fn send(&self, msg: UINT, w: usize, l: isize) -> Option<usize> {
        if self.current()? != self.control {
            return None;
        }
        let mut result = 0;
        // SAFETY: the target has just been checked and the result lives for the call.
        let sent = unsafe {
            SendMessageTimeoutW(
                self.control as HWND,
                msg,
                w,
                l,
                SMTO_BLOCK | SMTO_ABORTIFHUNG,
                100,
                &mut result,
            )
        };
        (sent != 0).then_some(result)
    }

    pub(crate) fn units(words: &str) -> Option<i32> {
        i32::try_from(words.encode_utf16().count()).ok()
    }

    pub(crate) fn position(&self) -> Option<super::inject::receipt::Position> {
        use winapi::um::winuser::{EM_GETSEL, WM_GETTEXTLENGTH};
        // SAFETY: neither message has a pointer parameter here. The packed
        // return is sufficient for the short controls accepted below.
        let (length, selection) = unsafe {
            (
                self.send(WM_GETTEXTLENGTH, 0, 0)?,
                self.send(EM_GETSEL.into(), 0, 0)?,
            )
        };
        if length >= 65535 || selection >= u32::MAX as usize {
            return None;
        }
        let start = (selection & 65535) as i32;
        let caret = (selection >> 16) as i32;
        Some(super::inject::receipt::Position {
            length: length as i32,
            caret,
            selection: (start != caret).then_some((start, caret)),
        })
    }

    pub(crate) fn matches(&self, start: i32, end: i32, words: &str) -> bool {
        use winapi::um::winuser::WM_GETTEXT;
        if end >= 65535 {
            return false;
        }
        let mut text = vec![0u16; end as usize + 1];
        // SAFETY: WM_GETTEXT is marshalled by the system and writes at
        // most the buffer's length, including the terminating zero.
        let result = unsafe { self.send(WM_GETTEXT, text.len(), text.as_mut_ptr() as isize) };
        result == Some(end as usize)
            && text[start as usize..end as usize]
                .iter()
                .copied()
                .eq(words.encode_utf16())
    }

    pub(crate) fn select(&self, start: i32, end: i32) -> bool {
        use winapi::um::winuser::EM_SETSEL;
        // SAFETY: both parameters are character indices, verified again before paste.
        unsafe {
            self.send(EM_SETSEL.into(), start as usize, end as isize)
                .is_some()
        }
    }

    pub(crate) fn unselect(&self, end: i32) {
        self.select(end, end);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CTRL: WORD = VK_CONTROL as WORD;
    const PASTE: [(WORD, bool); 4] = [(CTRL, true), (VK_V, true), (VK_V, false), (CTRL, false)];

    #[test]
    fn with_no_hand_on_the_keyboard_the_paste_is_four_keys() {
        assert_eq!(chord(&[]), PASTE);
    }

    /// Shift would make "paste without the style" of it, and Alt another
    /// shortcut altogether. The hand still holds them afterwards.
    #[test]
    fn what_a_hand_holds_is_not_part_of_the_chord() {
        let held = [VK_LCONTROL as WORD, VK_RMENU as WORD];
        let keys = chord(&held);
        let at = keys.windows(4).position(|keys| keys == PASTE).unwrap();
        let mut down = std::collections::HashSet::from(held);
        let mut press = |keys: &[(WORD, bool)]| {
            for (key, is_down) in keys {
                if *is_down {
                    down.insert(*key);
                } else {
                    down.remove(key);
                }
            }
            down.clone()
        };
        assert!(press(&keys[..at]).is_empty(), "nothing else is down");
        assert_eq!(press(&keys[at..]), std::collections::HashSet::from(held));
        // Another key between each time Alt goes down and comes up.
        assert_eq!(keys.first(), Some(&(NO_KEY, true)));
        assert_eq!(keys.last(), Some(&(NO_KEY, false)));
    }

    /// The person already holds the key for the next dictation when the words
    /// of the last one arrive: they land, and the hold goes on.
    #[test]
    #[ignore = "types into a window of its own on the desktop that is open"]
    fn a_paste_over_a_held_key_lands_and_is_not_heard() {
        use crate::adapters::hotkey::{Hotkey, HotkeyTracker};
        use ramble_core::hotkey::Action;
        use std::sync::{mpsc, Arc, Mutex};
        use std::time::Instant;
        use winapi::um::winuser::{
            CreateWindowExW, DispatchMessageW, GetMessageW, GetWindowTextW, SetFocus,
            SetForegroundWindow, SetWindowTextW, TranslateMessage, VK_RCONTROL, WS_POPUP,
            WS_VISIBLE,
        };

        let wait = |millis| std::thread::sleep(Duration::from_millis(millis));
        let (send, field) = mpsc::channel();
        std::thread::spawn(move || {
            let class: Vec<u16> = "EDIT\0".encode_utf16().collect();
            let style = WS_POPUP | WS_VISIBLE;
            // SAFETY: Plain calls with a class of the system and with buffers
            // that live as long as the calls.
            unsafe {
                let window = CreateWindowExW(
                    0,
                    class.as_ptr(),
                    null_mut(),
                    style,
                    0,
                    0,
                    300,
                    60,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    null_mut(),
                );
                SetForegroundWindow(window);
                SetFocus(window);
                send.send(window as usize).unwrap();
                let mut message = zeroed();
                while GetMessageW(&mut message, null_mut(), 0, 0) > 0 {
                    TranslateMessage(&message);
                    DispatchMessageW(&message);
                }
            }
        });
        let field = field.recv().unwrap() as HWND;
        let text = || {
            let mut buffer = [0_u16; 64];
            // SAFETY: The buffer is writable for the length given.
            let length = unsafe { GetWindowTextW(field, buffer.as_mut_ptr(), 64) };
            String::from_utf16_lossy(&buffer[..length.max(0) as usize])
        };
        // The keys of a hand carry no mark. The right Alt of a German keyboard
        // comes with the Ctrl that nobody pressed.
        let hand = |vk: i32, is_down: bool| {
            let mut inputs = vec![keyboard_input(vk as WORD, is_down)];
            if vk == VK_RMENU {
                inputs.insert(0, keyboard_input(VK_LCONTROL as WORD, is_down));
                unsafe { inputs[0].u.ki_mut().wScan = 0x21d };
            }
            for input in &mut inputs {
                unsafe { input.u.ki_mut().dwExtraInfo = 0 };
            }
            let size = size_of::<INPUT>() as i32;
            // SAFETY: `inputs` is a valid contiguous array of `INPUT` structs.
            unsafe { SendInput(inputs.len() as UINT, inputs.as_mut_ptr(), size) };
            wait(100);
        };

        let origin = Instant::now();
        let tracker = Arc::new(Mutex::new(HotkeyTracker::new(Hotkey::RightControl)));
        let actions = Arc::new(Mutex::new(Vec::new()));
        let (ears, said) = (Arc::clone(&tracker), Arc::clone(&actions));
        std::thread::spawn(move || {
            crate::adapters::windows_keyboard::listen(|key, pressed, at| {
                let at = at.saturating_duration_since(origin);
                let mut tracker = ears.lock().unwrap();
                let action = if pressed {
                    tracker.key_down(key, at)
                } else {
                    tracker.key_up(key, at)
                };
                if action != Action::None {
                    said.lock().unwrap().push(action);
                }
            })
        });
        wait(500);
        crate::adapters::inject::copy("Friday.").unwrap();

        for (hotkey, vk) in [
            (Hotkey::RightControl, VK_RCONTROL),
            (Hotkey::RightAlt, VK_RMENU),
            (Hotkey::RightShift, VK_RSHIFT),
            (Hotkey::LeftControl, VK_LCONTROL),
        ] {
            tracker.lock().unwrap().rebind(hotkey);
            for held in [false, true] {
                actions.lock().unwrap().clear();
                // SAFETY: A null-terminated string that outlives the call.
                unsafe { SetWindowTextW(field, [0].as_ptr()) };
                if held {
                    hand(vk, true);
                }
                send_paste(|| Ok(())).unwrap();
                // Long enough for two questions about the keys that are held.
                wait(400);
                assert_eq!(text(), "Friday.", "{hotkey:?}, held: {held}");
                let before: &[Action] = if held { &[Action::Press] } else { &[] };
                assert_eq!(*actions.lock().unwrap(), before, "{hotkey:?}, held: {held}");
                if held {
                    hand(vk, false);
                    let last = actions.lock().unwrap().last().copied();
                    assert!(matches!(last, Some(Action::Release { .. })), "{hotkey:?}");
                }
            }
            wait(400);
        }
    }
}
