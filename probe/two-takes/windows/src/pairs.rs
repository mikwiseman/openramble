// Temporary: the real app between real windows. It is spoken to hands-free in one window while another comes forward.
use super::{click, find, press, title, wait};
use std::io::Read;
use std::process::{Child, Command, Stdio};
use std::ptr::null_mut;
use std::time::{Duration, Instant};
use winapi::shared::windef::HWND;
use winapi::um::playsoundapi::PlaySoundW;
use winapi::um::winuser::*;

/// A program in a terminal, as any that waits for a line. What stands on its screen goes to a file.
pub fn listen(path: &str) {
    use winapi::um::consoleapi::*;
    use winapi::um::processenv::GetStdHandle;
    use winapi::um::winbase::STD_OUTPUT_HANDLE;
    use winapi::um::wincon::*;
    use winapi::um::wincontypes::COORD;
    let name: Vec<u16> = "Listening\0".encode_utf16().collect();
    unsafe { SetConsoleTitleW(name.as_ptr()) };
    std::fs::write(path, "").unwrap();
    println!("listening");
    let path = path.to_string();
    std::thread::spawn(move || {
        let mut old = String::new();
        loop {
            wait(60);
            let screen = unsafe { GetStdHandle(STD_OUTPUT_HANDLE) };
            let mut info: CONSOLE_SCREEN_BUFFER_INFO = unsafe { std::mem::zeroed() };
            if unsafe { GetConsoleScreenBufferInfo(screen, &mut info) } == 0 {
                continue;
            }
            let mut heard = String::new();
            for row in 1..=info.dwCursorPosition.Y {
                let mut line = vec![0u16; info.dwSize.X as usize];
                let mut read = 0;
                unsafe { ReadConsoleOutputCharacterW(screen, line.as_mut_ptr(), line.len() as u32, COORD { X: 0, Y: row }, &mut read) };
                heard.push_str(String::from_utf16_lossy(&line[..read as usize]).trim_end());
            }
            if heard != old {
                std::fs::write(&path, &heard).unwrap();
                old = heard;
            }
        }
    });
    let _ = GetConsoleMode;
    for _ in std::io::stdin().bytes() {}
}

fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}
fn say(sound: &str) {
    unsafe { PlaySoundW(wide(sound).as_ptr(), null_mut(), 0x20000) };
}
fn key(down: bool) {
    unsafe { keybd_event(0xA3, 0x1D, if down { 1 } else { 3 }, 0) }
}
fn tap() {
    key(true);
    wait(50);
    key(false);
    wait(100);
}

unsafe extern "system" fn field(window: HWND, found: isize) -> i32 {
    if super::class(window).contains("Edit") {
        *(found as *mut usize) = window as usize;
        return 0;
    }
    1
}
fn edit(window: HWND) -> HWND {
    let mut found = 0usize;
    unsafe { EnumChildWindows(window, Some(field), &mut found as *mut _ as isize) };
    found as HWND
}
/// Every field is empty before a case, so what is in it afterwards came in it.
fn empty(places: &[Place]) {
    for one in places {
        match one.name {
            "Edge" => {
                press("right", one.window);
            }
            "Terminal" => {
                click(one.window);
                unsafe {
                    keybd_event(0x1B, 0x01, 0, 0);
                    keybd_event(0x1B, 0x01, 2, 0);
                }
            }
            _ => unsafe {
                SendMessageTimeoutW(edit(one.window), WM_SETTEXT, 0, wide("").as_ptr() as isize, SMTO_ABORTIFHUNG, 2000, null_mut());
            },
        }
    }
    if !until(3000, || places.iter().all(|one| content(one).is_empty())) {
        let left: Vec<_> = places.iter().filter(|one| !content(one).is_empty()).map(|one| one.name).collect();
        println!("   not empty: {left:?}");
    }
}
fn notepad(window: HWND) -> String {
    let found = edit(window);
    let mut buffer = [0u16; 4096];
    let mut length = 0;
    unsafe {
        SendMessageTimeoutW(found, WM_GETTEXT, 4096, buffer.as_mut_ptr() as isize, SMTO_ABORTIFHUNG, 2000, &mut length)
    };
    String::from_utf16_lossy(&buffer[..length.min(4096)])
}

struct Place {
    name: &'static str,
    window: HWND,
}
fn content(place: &Place) -> String {
    match place.name {
        "Edge" => title(place.window).split("Page:").nth(1).unwrap_or("").to_string(),
        "Terminal" => std::fs::read_to_string("C:\\Temp\\term.txt").unwrap_or_default(),
        "Character Map" | "Explorer" => String::new(),
        _ => notepad(place.window),
    }
}

fn open(places: &mut Vec<Place>, name: &'static str, part: &str, program: &mut Command) -> Child {
    let child = program.stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap();
    let end = Instant::now() + Duration::from_secs(40);
    loop {
        if let Some(window) = find(part) {
            wait(800);
            places.retain(|one| one.name != name);
            places.push(Place { name, window });
            return child;
        }
        assert!(Instant::now() < end, "{name} did not open");
        wait(200);
    }
}


fn letters(text: &str) -> String {
    text.to_lowercase().chars().filter(|one| one.is_alphanumeric()).collect()
}
fn rows(support: &str) -> Vec<String> {
    let text = std::fs::read_to_string(format!("{support}\\History\\history.json")).unwrap_or_default();
    let rows: serde_json::Value = serde_json::from_str(&text).unwrap_or_default();
    rows.as_array().map(|all| all.iter().map(|one| letters(one["text"].as_str().unwrap_or(""))).collect()).unwrap_or_default()
}
fn until(ms: u64, mut what: impl FnMut() -> bool) -> bool {
    let end = Instant::now() + Duration::from_millis(ms);
    while Instant::now() < end {
        if what() {
            return true;
        }
        wait(10);
    }
    false
}
fn go(places: &[Place], name: &str) {
    let window = places.iter().find(|one| one.name == name).unwrap().window;
    for _ in 0..3 {
        if unsafe { GetForegroundWindow() } == window || click(window) {
            return;
        }
    }
    println!("   not in front: {name}, there is {:?}", title(unsafe { GetForegroundWindow() }));
}
fn note(what: &str) {
    println!("   {} {what}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis());
}
/// Says one dictation, and does something meanwhile. When the key went down and when it came up.
fn hold(sound: &str, hands_free: bool, during: Option<&mut dyn FnMut()>) -> (Instant, Instant) {
    if hands_free {
        tap();
        tap();
    } else {
        key(true);
    }
    let pressed = Instant::now();
    let tells = std::env::var("TIMES").is_ok();
    if tells {
        note("walk: key down");
    }
    wait(300);
    let own = sound.to_string();
    let talk = std::thread::spawn(move || say(&own));
    if let Some(during) = during {
        wait(1000);
        during();
    }
    talk.join().unwrap();
    wait(250);
    if hands_free {
        key(true);
        wait(50);
    }
    key(false);
    if tells {
        note("walk: key up");
    }
    (pressed, Instant::now())
}
#[derive(Default, Clone, Copy)]
struct Case {
    name: &'static str,
    first: &'static str,
    second: &'static str,
    gap: u64,
    during: Option<&'static str>,
    then: Option<&'static str>,
    closes: bool,
    hands_free: bool,
    /// Which sound: the long one first, unless told otherwise.
    turned: bool,
    both_short: bool,
    /// Pressed again so long after Ramble brought the first window forward to write in it.
    while_written: Option<u64>,
}

pub fn two(app: &str, long: &str, short: &str, support: &str) {
    let me = std::env::current_exe().unwrap();
    let written = "C:\\Windows\\System32\\notepad.exe";
    std::fs::write(
        "C:\\Temp\\page.html",
        "<title>Page:</title><textarea id=a autofocus rows=20 cols=60></textarea><script>a.oninput=()=>document.title='Page:'+a.value;a.oncontextmenu=()=>{a.value='';a.oninput();return false};onfocus=()=>a.focus()</script>",
    ).unwrap();
    let mut places = Vec::new();
    let mut gone = None;
    for (name, file) in [("Quiet", "quiet"), ("Alpha", "alpha"), ("Beta", "beta"), ("Gamma", "gamma")] {
        let path = format!("C:\\Temp\\{file}.txt");
        std::fs::write(&path, "").unwrap();
        gone = Some(open(&mut places, name, file, Command::new(written).arg(&path)));
    }
    open(&mut places, "Edge", "Page:", Command::new("C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe").args([
        "--no-first-run", "--user-data-dir=C:\\Temp\\edge-two", "--window-size=700,500", "--app=file:///C:/Temp/page.html",
    ]));
    Command::new("cmd").args(["/c", "start", me.to_str().unwrap(), "listen", "C:\\Temp\\term.txt"]).stdout(Stdio::null()).stderr(Stdio::null()).status().unwrap();
    open(&mut places, "Terminal", "Listening", Command::new("cmd").args(["/c", "exit"]));
    super::lay(&places.iter().map(|one| one.window).collect::<Vec<_>>());
    let mut ramble = Command::new(app)
        .env("OPENRAMBLE_SUPPORT_ROOT", support)
        .env("WEBVIEW2_USER_DATA_FOLDER", format!("{support}-web"))
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(std::fs::File::create("C:\\Temp\\ramble.txt").unwrap())
        .spawn()
        .unwrap();
    wait(12_000);
    let all = |places: &[Place]| -> Vec<(&'static str, String)> { places.iter().map(|one| (one.name, content(one))).collect() };
    let alone = |sound: &str| {
        go(&places, "Quiet");
        wait(400);
        let had = rows(support).len();
        let before = letters(&content(&places[0]));
        hold(sound, false, None);
        if !until(60_000, || rows(support).len() > had) {
            println!("bad: the app does not dictate here");
            std::process::exit(1);
        }
        wait(2000);
        letters(&content(&places[0])).strip_prefix(before.as_str()).unwrap_or("?").to_string()
    };
    let (long_text, short_text) = (alone(long), alone(short));
    println!("said alone: {long_text}\nsaid alone: {short_text}");
    let (mut total, mut bad, mut early) = (0, 0, 0);
    let mut trial = |places: &mut Vec<Place>, case: Case, close: &mut dyn FnMut()| {
        let of = |is_long: bool| if is_long { (long, long_text.as_str()) } else { (short, short_text.as_str()) };
        let (one, one_text) = of(!case.turned && !case.both_short);
        let (other, other_text) = of(case.turned);
        empty(places);
        clipboard_win::set_clipboard_string("mine").unwrap();
        go(places, case.first);
        wait(350);
        let (before, mut rest) = (all(places), rows(support));
        let had = rest.len();
        let (_, let_go) = match case.during {
            Some(place) => hold(one, false, Some(&mut || go(places, place))),
            None => hold(one, false, None),
        };
        wait(case.gap);
        if case.closes {
            close();
            places.retain(|place| place.name != case.first);
        }
        if case.second != case.during.unwrap_or(case.first) {
            go(places, case.second);
        }
        let mut there = String::new();
        if let Some(after) = case.while_written {
            let first = places.iter().find(|place| place.name == case.first).unwrap();
            until(60_000, || unsafe { GetForegroundWindow() } == first.window || !content(first).is_empty());
            wait(after);
            let front = unsafe { GetForegroundWindow() };
            there = format!(", in front then {:?}", places.iter().find(|place| place.window == front).map(|place| place.name));
        }
        let is_early = rows(support).len() == had;
        let (pressed, _) = hold(other, case.hands_free, None);
        if let Some(then) = case.then {
            go(places, then);
        }
        let looked = unsafe { GetForegroundWindow() };
        let came = until(60_000, || rows(support).len() >= had + 2);
        wait(2000);
        // What is new in History, and not what an earlier case left there.
        let mut kept = rows(support);
        kept.retain(|row| match rest.iter().position(|old| old == row) {
            Some(at) => {
                rest.swap_remove(at);
                false
            }
            None => true,
        });
        let mut want: Vec<(&str, String)> = Vec::new();
        for (place, text) in [(if case.closes { None } else { Some(case.first) }, one_text), (Some(case.second), other_text)] {
            let Some(place) = place else { continue };
            match want.iter_mut().find(|(name, _)| *name == place) {
                Some((_, there)) => there.push_str(text),
                None => want.push((place, text.to_string())),
            }
        }
        let mut changed: Vec<(&str, String)> = all(places).into_iter()
            .filter_map(|(name, now)| {
                let had = letters(&before.iter().find(|(old, _)| *old == name)?.1);
                let now = letters(&now);
                (now != had).then(|| (name, now.strip_prefix(had.as_str()).map(str::to_string).unwrap_or(now)))
            })
            .collect();
        want.sort();
        changed.sort();
        let clipboard = clipboard_win::get_clipboard_string().unwrap_or_else(|error| format!("? {error}"));
        let mut both = [one_text.to_string(), other_text.to_string()];
        both.sort();
        kept.sort();
        let both_kept = kept == both;
        let is_back = unsafe { GetForegroundWindow() } == looked;
        let good = came && changed == want && clipboard == "mine" && both_kept && is_back;
        total += 1;
        bad += usize::from(!good);
        early += usize::from(is_early);
        println!(
            "{:5}{} {} | pressed again {} ms after letting go{there}, {} | {}{}{}{}",
            if good { "ok  " } else { "FAIL" }, case.name, case.while_written.unwrap_or(case.gap), pressed.duration_since(let_go).as_millis(),
            if is_early { "first still being written" } else { "first in History already" },
            if changed == want { format!("as meant in {:?}", want.iter().map(|one| one.0).collect::<Vec<_>>()) } else { format!("landed {changed:?}") },
            if both_kept { String::new() } else { format!(" | in History {kept:?}") },
            if clipboard == "mine" { String::new() } else { format!(" | clipboard {clipboard:?}") },
            if is_back { String::new() } else { format!(" | now in {:?}", title(unsafe { GetForegroundWindow() })) },
        );
    };
    let plain = Case { first: "Alpha", second: "Beta", ..Case::default() };
    for second in ["Beta", "Edge", "Terminal"] {
        for after in std::env::var("DURING").unwrap_or_default().split_whitespace().map(|after| after.parse().unwrap()) {
            trial(&mut places, Case { name: "while the first is written", second, while_written: Some(after), ..plain }, &mut || {});
        }
    }
    let gaps = std::env::var("GAPS").unwrap_or_default();
    for gap in gaps.split_whitespace().map(|gap| gap.parse().unwrap()) {
        trial(&mut places, Case { name: "a gap", gap, ..plain }, &mut || {});
    }
    let rounds: usize = std::env::var("ROUNDS").ok().and_then(|rounds| rounds.parse().ok()).unwrap_or(2);
    for _ in 0..rounds {
        for (name, gap) in [("at once", 0), ("after 0.15 s", 150), ("after 0.4 s", 400), ("after 0.8 s", 800), ("after 1.5 s", 1500), ("after 2.5 s", 2500)] {
            trial(&mut places, Case { name, gap, ..plain }, &mut || {});
        }
        for case in [
            Case { name: "then look at Edge", then: Some("Edge"), ..plain },
            Case { name: "then back to the first", then: Some("Alpha"), ..plain },
            Case { name: "go to the second while saying the first", during: Some("Beta"), ..plain },
            Case { name: "go to a third while saying the first", during: Some("Edge"), ..plain },
            Case { name: "Notepad, then terminal", second: "Terminal", ..plain },
            Case { name: "terminal, then Notepad", first: "Terminal", ..plain },
            Case { name: "Notepad, then browser", second: "Edge", ..plain },
            Case { name: "browser, then Notepad", first: "Edge", ..plain },
            Case { name: "the second one hands-free", hands_free: true, ..plain },
            Case { name: "both into the same", second: "Alpha", ..plain },
            Case { name: "a short one, then a long one", turned: true, ..plain },
            Case { name: "two short ones", both_short: true, ..plain },
        ] {
            trial(&mut places, case, &mut || {});
        }
    }
    trial(&mut places, Case { name: "the first window is closed before its words come", first: "Gamma", closes: true, ..plain }, &mut || {
        gone.as_mut().unwrap().kill().unwrap();
    });
    println!("{} of {total} as meant, in {early} the second one began while the first was still being written", total - bad);
    println!("bad: {bad}");
    let _ = ramble.kill();
}
