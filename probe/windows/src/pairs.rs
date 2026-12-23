// Temporary: the real app between real windows. It is spoken to hands-free in one window while another comes forward.
use super::{click, find, title, wait};
use std::io::Read;
use std::process::{Child, Command, Stdio};
use std::ptr::null_mut;
use std::time::{Duration, Instant, SystemTime};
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
fn notepad(window: HWND) -> String {
    let mut found = 0usize;
    unsafe { EnumChildWindows(window, Some(field), &mut found as *mut _ as isize) };
    let mut buffer = [0u16; 4096];
    let mut length = 0;
    unsafe {
        SendMessageTimeoutW(found as HWND, WM_GETTEXT, 4096, buffer.as_mut_ptr() as isize, SMTO_ABORTIFHUNG, 2000, &mut length)
    };
    String::from_utf16_lossy(&buffer[..length.min(4096)])
}

struct Place {
    name: &'static str,
    window: HWND,
}
fn content(place: &Place) -> String {
    match place.name {
        "Edge" => title(place.window).split(" - ").next().unwrap_or("").trim_start_matches("Page:").to_string(),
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

pub fn walk(app: &str, sentence: &str, support: &str) {
    let me = std::env::current_exe().unwrap();
    let written = "C:\\Windows\\System32\\notepad.exe";
    std::fs::write(
        "C:\\Temp\\page.html",
        "<title>Page:</title><textarea id=a autofocus rows=20 cols=60></textarea><script>a.oninput=()=>document.title='Page:'+a.value.length+': '+a.value.slice(-60);onfocus=()=>a.focus()</script>",
    ).unwrap();
    let mut places = Vec::new();
    for (name, file) in [("Alpha", "alpha"), ("Beta", "beta")] {
        let path = format!("C:\\Temp\\{file}.txt");
        std::fs::write(&path, "").unwrap();
        open(&mut places, name, file, Command::new(written).arg(&path));
    }
    open(&mut places, "Edge", "Page:", Command::new("C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe").args([
        "--no-first-run", "--user-data-dir=C:\\Temp\\edge-pairs", "--window-size=700,500", "--app=file:///C:/Temp/page.html",
    ]));
    Command::new("cmd").args(["/c", "start", me.to_str().unwrap(), "listen", "C:\\Temp\\term.txt"]).stdout(Stdio::null()).stderr(Stdio::null()).status().unwrap();
    open(&mut places, "Terminal", "Listening", Command::new("cmd").args(["/c", "exit"]));
    open(&mut places, "Character Map", "Character Map", &mut Command::new("charmap"));
    super::lay(&places.iter().map(|one| one.window).collect::<Vec<_>>());
    let mut ramble = Command::new(app)
        .env("OPENRAMBLE_SUPPORT_ROOT", support)
        .env("WEBVIEW2_USER_DATA_FOLDER", format!("{support}-web"))
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait(12_000);
    let history = format!("{support}\\History\\history.json");
    let kept = || std::fs::metadata(&history).and_then(|file| file.modified()).unwrap_or(SystemTime::UNIX_EPOCH);
    let mut bad = 0;
    let mut waits = false;
    let mut trial = |places: &mut Vec<Place>, name: &str, start: &str, look: Option<&str>, then: &mut dyn FnMut(&mut Vec<Place>), must_wait: bool| {
        let at = |places: &Vec<Place>, name: &str| places.iter().find(|one| one.name == name).map(|one| one.window).unwrap();
        if waits {
            // A hold without a word takes the block of the last one away.
            click(at(places, "Character Map"));
            key(true);
            wait(1500);
            key(false);
            wait(2500);
        }
        clipboard_win::set_clipboard_string("mine").unwrap();
        let home = at(places, start);
        for place in places.iter().filter(|_| unsafe { IsIconic(home) } != 0) {
            unsafe { ShowWindow(place.window, SW_RESTORE) };
        }
        if !click(home) && !click(home) {
            println!("skip {name} | {start} did not come to the front, there is {:?}", title(unsafe { GetForegroundWindow() }));
            return;
        }
        wait(300);
        let before: Vec<(&str, String)> = places.iter().map(|one| (one.name, content(one))).collect();
        let was_kept = kept();
        tap();
        tap();
        wait(200);
        let sound = sentence.to_string();
        let talk = std::thread::spawn(move || say(&sound));
        wait(1200);
        if let Some(look) = look {
            click(at(places, look));
        }
        then(places);
        talk.join().unwrap();
        wait(300);
        let looked = unsafe { GetForegroundWindow() };
        tap();
        let let_go = Instant::now();
        let mut seen: Vec<(Instant, HWND)> = Vec::new();
        let mut until: Option<Instant> = None;
        while let_go.elapsed() < Duration::from_secs(40) && until.is_none_or(|until| Instant::now() < until) {
            let front = unsafe { GetForegroundWindow() };
            if seen.last().is_none_or(|(_, last)| *last != front) {
                seen.push((Instant::now(), front));
            }
            if until.is_none() && kept() != was_kept {
                until = Some(Instant::now() + Duration::from_millis(1600));
            }
            wait(4);
        }
        let changed: Vec<(&str, String)> = places.iter().map(|one| (one.name, content(one)))
            .filter(|(name, now)| before.iter().any(|(old, then)| old == name && then != now))
            .map(|(name, now)| {
                let had = &before.iter().find(|(old, _)| *old == name).unwrap().1;
                (name, now.strip_prefix(had.as_str()).unwrap_or(&now).chars().take(60).collect())
            })
            .collect();
        let clipboard = clipboard_win::get_clipboard_string().unwrap_or_else(|error| format!("? {error}"));
        let named = |window: HWND| places.iter().find(|one| one.window == window).map(|one| one.name.to_string()).unwrap_or_else(|| format!("{:?}", title(window)));
        let now = unsafe { GetForegroundWindow() };
        let landed = changed.len() == 1 && changed[0].0 == start && changed[0].1.contains("merican");
        waits = changed.is_empty();
        let good = clipboard == "mine" && if must_wait { waits } else { landed };
        bad += usize::from(!good);
        let visits: Vec<String> = seen.iter().enumerate().map(|(at, (when, window))| match seen.get(at + 1) {
            Some((next, _)) => format!("{} {} ms", named(*window), next.duration_since(*when).as_millis()),
            None => named(*window),
        }).collect();
        println!(
            "{:5}{name} | {} | clipboard {clipboard:?} | {} | in front: {}",
            if good { "ok  " } else { "FAIL" },
            if waits { "words wait".into() } else { format!("landed in {changed:?}") },
            if now == looked { "back where they looked".into() } else { format!("now in {}", named(now)) },
            visits.join(" > "),
        );
    };
    let rounds: usize = std::env::var("ROUNDS").ok().and_then(|rounds| rounds.parse().ok()).unwrap_or(2);
    for _ in 0..rounds {
        for (start, look) in [
            ("Alpha", None), ("Edge", None), ("Terminal", None), ("Alpha", Some("Beta")), ("Alpha", Some("Edge")), ("Alpha", Some("Terminal")), ("Alpha", Some("Character Map")),
            ("Edge", Some("Alpha")), ("Edge", Some("Terminal")), ("Terminal", Some("Edge")), ("Terminal", Some("Beta")),
        ] {
            trial(&mut places, &format!("{start} > {}", look.unwrap_or("nothing moved")), start, look, &mut |_| {}, false);
        }
        trial(&mut places, "Alpha, minimised > Beta", "Alpha", None, &mut |places| {
            let at = |name: &str| places.iter().find(|one| one.name == name).unwrap().window;
            unsafe { ShowWindow(at("Alpha"), SW_MINIMIZE) };
            wait(500);
            click(at("Beta"));
        }, false);
        trial(&mut places, "Alpha > the desk with nothing on it", "Alpha", None, &mut |_| {
            Command::new("powershell").args(["-NoProfile", "-Command", "(New-Object -ComObject Shell.Application).ToggleDesktop()"]).status().unwrap();
            wait(1000);
        }, false);
        for place in &places {
            unsafe { ShowWindow(place.window, SW_RESTORE) };
        }
        wait(1000);
        super::lay(&places.iter().map(|one| one.window).collect::<Vec<_>>());
    }
    std::fs::write("C:\\Temp\\gamma.txt", "").unwrap();
    let mut gone = open(&mut places, "Gamma", "gamma", Command::new(written).arg("C:\\Temp\\gamma.txt"));
    super::lay(&places.iter().map(|one| one.window).collect::<Vec<_>>());
    trial(&mut places, "Gamma, closed > Beta", "Gamma", Some("Beta"), &mut |places| {
        gone.kill().unwrap();
        places.retain(|one| one.name != "Gamma");
        wait(300);
    }, true);
    println!("bad: {bad}");
    let _ = ramble.kill();
}
