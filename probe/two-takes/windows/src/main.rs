mod pairs;
// Temporary: which way a program without a window may put another program's window in front.
use std::mem::{size_of, zeroed};
use std::process::Command;
use std::ptr::null_mut;
use std::time::{Duration, Instant};
use winapi::shared::windef::{HWND, RECT};
use winapi::um::processthreadsapi::GetCurrentThreadId;
use winapi::um::winuser::*;

fn wait(ms: u64) {
    std::thread::sleep(Duration::from_millis(ms))
}
fn title(window: HWND) -> String {
    let mut buffer = [0u16; 4096];
    let length = unsafe { GetWindowTextW(window, buffer.as_mut_ptr(), 4096) };
    String::from_utf16_lossy(&buffer[..length.max(0) as usize])
}
fn class(window: HWND) -> String {
    let mut buffer = [0u16; 256];
    let length = unsafe { GetClassNameW(window, buffer.as_mut_ptr().cast_const(), 256) };
    String::from_utf16_lossy(&buffer[..length.max(0) as usize])
}
unsafe extern "system" fn each(window: HWND, list: isize) -> i32 {
    if IsWindowVisible(window) != 0 && !title(window).is_empty() {
        (*(list as *mut Vec<usize>)).push(window as usize);
    }
    1
}
fn windows() -> Vec<HWND> {
    let mut list: Vec<usize> = Vec::new();
    unsafe { EnumWindows(Some(each), &mut list as *mut _ as isize) };
    list.into_iter().map(|one| one as HWND).collect()
}
fn find(part: &str) -> Option<HWND> {
    windows().into_iter().find(|one| title(*one).contains(part))
}
/// A click into the text, made by another process, as a hand would.
fn click(window: HWND) -> bool {
    press("click", window)
}
fn press(button: &str, window: HWND) -> bool {
    let mut place: RECT = unsafe { zeroed() };
    unsafe { GetWindowRect(window, &mut place) };
    let (x, y) = (place.left + 150, place.top + 110);
    Command::new(std::env::current_exe().unwrap()).args([button, &x.to_string(), &y.to_string()]).status().unwrap();
    wait(250);
    unsafe { GetForegroundWindow() == window }
}
/// Side by side, so that every title bar can be clicked.
fn lay(all: &[HWND]) {
    for (at, window) in all.iter().enumerate() {
        let (column, row) = ((at % 3) as i32, (at / 3) as i32);
        unsafe { MoveWindow(*window, column * 635, row * 470, 630, 460, 1) };
    }
    wait(500);
}
fn no_key() {
    let mut keys: [INPUT; 2] = unsafe { zeroed() };
    for (at, key) in keys.iter_mut().enumerate() {
        key.type_ = INPUT_KEYBOARD;
        unsafe {
            key.u.ki_mut().wVk = 0xE8;
            key.u.ki_mut().dwFlags = if at == 0 { 0 } else { KEYEVENTF_KEYUP };
        }
    }
    unsafe { SendInput(2, keys.as_mut_ptr(), size_of::<INPUT>() as i32) };
}
fn attached(to: HWND) {
    unsafe {
        let front = GetWindowThreadProcessId(GetForegroundWindow(), null_mut());
        let own = GetCurrentThreadId();
        AttachThreadInput(own, front, 1);
        SetForegroundWindow(to);
        AttachThreadInput(own, front, 0);
    }
}

fn main() {
    let words: Vec<String> = std::env::args().collect();
    if words.get(1).map(String::as_str) == Some("right") {
        unsafe {
            SetCursorPos(words[2].parse().unwrap(), words[3].parse().unwrap());
            mouse_event(MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, 0);
            mouse_event(MOUSEEVENTF_RIGHTUP, 0, 0, 0, 0);
        }
        return;
    }
    if words.get(1).map(String::as_str) == Some("click") {
        unsafe {
            SetCursorPos(words[2].parse().unwrap(), words[3].parse().unwrap());
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0);
        }
        return;
    }
    match words.get(1).map(String::as_str) {
        Some("listen") => return pairs::listen(&words[2]),
        Some("two") => {
            as_at_home();
            return pairs::two(&words[2], &words[3], &words[4], &words[5]);
        }
        _ => {}
    }
    as_at_home();
    ways_to_the_front();
}

fn as_at_home() {
    let mut lock: u32 = 0;
    unsafe { SystemParametersInfoW(SPI_GETFOREGROUNDLOCKTIMEOUT, 0, &mut lock as *mut _ as _, 0) };
    println!("foreground lock timeout here: {lock} ms");
    // As at home. This may only be set by a process that may change the front, so say whether it took.
    let set = unsafe { SystemParametersInfoW(SPI_SETFOREGROUNDLOCKTIMEOUT, 0, 200_000 as _, 0) };
    unsafe { SystemParametersInfoW(SPI_GETFOREGROUNDLOCKTIMEOUT, 0, &mut lock as *mut _ as _, 0) };
    println!("set: {set}, now {lock} ms");
}

fn ways_to_the_front() {
    for one in windows() {
        println!("  open: {:?} {:?}", class(one), title(one));
    }
    let home = find("alpha").expect("Notepad with alpha.txt");
    let ways: [(&str, fn(HWND)); 4] = [
        ("SetForegroundWindow alone", |to| unsafe { SetForegroundWindow(to); }),
        ("AllowSetForegroundWindow, then it", |to| unsafe { AllowSetForegroundWindow(u32::MAX); SetForegroundWindow(to); }),
        ("a key without a meaning, then it", |to| unsafe { no_key(); SetForegroundWindow(to); }),
        ("AttachThreadInput", attached),
    ];
    let fronts = ["beta", "Read me", "cmd.exe", "Temp", "Character Map"];
    let mut all = vec![home];
    all.extend(fronts.iter().filter_map(|front| find(front)));
    lay(&all);
    for front in fronts {
        let Some(other) = find(front) else {
            println!("no window {front:?}");
            continue;
        };
        for minimised in [false, true] {
            for (name, way) in ways {
                let (mut came, mut tried, mut times) = (0, 0, Vec::new());
                for _ in 0..if minimised { 3 } else { 10 } {
                    if minimised {
                        unsafe { ShowWindow(home, SW_MINIMIZE) };
                        wait(400);
                    }
                    if !click(other) {
                        println!("  {front}: the click did not bring it, in front is {:?}", title(unsafe { GetForegroundWindow() }));
                        continue;
                    }
                    tried += 1;
                    let began = Instant::now();
                    if minimised {
                        unsafe { ShowWindowAsync(home, SW_RESTORE) };
                    }
                    way(home);
                    while began.elapsed() < Duration::from_millis(600) {
                        if unsafe { GetForegroundWindow() == home && IsIconic(home) == 0 } {
                            came += 1;
                            times.push(began.elapsed().as_millis());
                            break;
                        }
                        wait(2);
                    }
                }
                times.sort();
                println!("{front}{} | {name} | came {came}/{tried} | ms p50 {:?} max {:?}", if minimised { ", minimised" } else { "" }, times.get(times.len() / 2), times.last());
                unsafe { ShowWindow(home, SW_RESTORE) };
                wait(200);
            }
        }
    }
}
