//! Getting the finished text into whatever the person was typing in.
//!
//! There is no portable way to type text into another application's field, so
//! this does what every dictation tool does: put the text on the clipboard, send
//! the paste shortcut, and put the person's clipboard back afterwards.
//!
//! That borrowing is the delicate part, and it is where the privacy promise
//! lives. Dictated text on the clipboard is dictated text handed to whatever
//! else is watching the clipboard — Windows Cloud Clipboard syncs it to a
//! Microsoft account, clipboard managers write it to disk forever. The macOS app
//! solves this with `prepareForNewContents(with: .currentHostOnly)` plus the
//! transient and concealed markers, and a plain `clearContents()` is banned
//! outright and checked by CI. The same rule has to hold here, by the means each
//! platform offers.

pub(crate) mod receipt;
pub(crate) use receipt::Receipt;

use arboard::Clipboard;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

// X11 loses the selection when the last clipboard handle is dropped. Keep a
// handle for the lifetime of the app, including after a paste or a restore.
static CLIPBOARD: Mutex<Option<ClipboardState>> = Mutex::new(None);

struct ClipboardState {
    clipboard: Clipboard,
    paste_number: u64,
    pending: Option<PendingPaste>,
    #[cfg(target_os = "linux")]
    selection: Option<X11Clipboard>,
}

struct PendingPaste {
    text: String,
    borrowed: Borrowed,
    owner: Option<u32>,
}

impl PendingPaste {
    fn owns(&self, current: Option<&str>, owner: Option<u32>) -> bool {
        self.owner.is_none_or(|previous| owner == Some(previous))
            && should_restore(current, &self.text)
    }
}

/// The keyboard destination at the start of this gesture. Never persisted.
#[derive(Clone)]
pub struct Target {
    #[cfg(windows)]
    pub(super) window: super::windows_paste::PasteTarget,
    #[cfg(target_os = "linux")]
    focus: u32,
    #[cfg(target_os = "linux")]
    active: u32,
    /// Foreground application identifier captured when the gesture started
    /// (X11 `WM_CLASS` on Linux, executable stem / window class on Windows).
    /// Used for deterministic per-app tone profiles and never persisted.
    app_id: Option<String>,
}

impl PartialEq for Target {
    fn eq(&self, other: &Self) -> bool {
        #[cfg(windows)]
        {
            self.window == other.window
        }
        #[cfg(target_os = "linux")]
        {
            self.focus == other.focus && self.active == other.active
        }
        #[cfg(not(any(windows, target_os = "linux")))]
        {
            let _ = other;
            true
        }
    }
}

impl Eq for Target {}

impl Target {
    /// Foreground application identifier resolved when the gesture started.
    pub fn app_id(&self) -> Option<&str> {
        self.app_id.as_deref()
    }

    /// What X11 has `seen`, or whatever has the keyboard on a Wayland desktop.
    ///
    /// Such a desktop does not say what that is, only that it is none of the
    /// windows of X11, and Ramble's are among those. GNOME puts a window of its
    /// own in its place, which has no name of an app. So words go to where the
    /// person is when they are written.
    #[cfg(target_os = "linux")]
    fn or_out_of_sight(seen: Option<Self>) -> Option<Self> {
        if !types_through_the_portal() {
            return seen;
        }
        let of_an_app = seen.filter(|window| window.app_id.is_some());
        of_an_app.or(Some(Self {
            focus: x11rb::NONE,
            active: x11rb::NONE,
            app_id: None,
        }))
    }

    /// The same window, whatever in it has the keyboard.
    fn is_same_window(&self, other: &Self) -> bool {
        #[cfg(target_os = "linux")]
        {
            self.active == other.active
        }
        #[cfg(not(target_os = "linux"))]
        {
            self == other
        }
    }

    /// Whether it is a window of this very program.
    fn is_ours(&self) -> bool {
        #[cfg(target_os = "linux")]
        {
            let process = |screen: &X11Clipboard| {
                let whose = screen.atom(b"_NET_WM_PID")?;
                screen.number(self.active, whose)
            };
            on_screen(process) == Some(std::process::id())
        }
        #[cfg(windows)]
        {
            self.window.process() == std::process::id()
        }
        #[cfg(not(any(windows, target_os = "linux")))]
        {
            false
        }
    }

    /// Construct a target with an explicit foreground app identifier for tests.
    #[cfg(test)]
    pub(crate) fn for_app_id(app_id: impl Into<String>) -> Self {
        Self {
            #[cfg(windows)]
            window: super::windows_paste::PasteTarget::synthetic(),
            #[cfg(target_os = "linux")]
            focus: 1,
            #[cfg(target_os = "linux")]
            active: 1,
            app_id: Some(app_id.into()),
        }
    }
}

/// The window the person is in, which is where words they begin to say belong.
///
/// It is the one in front, except in the moment in which Ramble has another one
/// come forward to write in it. A press in that moment is meant for the window
/// the person was looking at, and gets it back.
pub fn target() -> Option<Target> {
    match visit().as_ref() {
        Some(visit) => visit.place_of_the_person(front()),
        None => front(),
    }
}

/// The same, and none where it is one of Ramble's own windows: the person did
/// not go there when it opened.
pub fn target_of_another_app() -> Option<Target> {
    target().filter(|target| !target.is_ours())
}

/// Ramble has another window come forward, writes in it and goes back.
struct Visit {
    window: Target,
    /// Where the person was looking.
    from: Option<Target>,
}

impl Visit {
    /// Whoever has gone to a third window meanwhile is there. No window at all
    /// means that one is still on its way.
    fn place_of_the_person(&self, front: Option<Target>) -> Option<Target> {
        front
            .filter(|front| !front.is_same_window(&self.window))
            .or_else(|| self.from.clone())
    }
}

/// The visit of this moment.
fn visit() -> MutexGuard<'static, Option<Visit>> {
    static VISIT: Mutex<Option<Visit>> = Mutex::new(None);
    VISIT.lock().unwrap_or_else(|error| error.into_inner())
}

/// Ends the visit when the words are written, however that went.
struct Visiting;

impl Visiting {
    fn begin(window: &Target, from: &Option<Target>) -> Self {
        *visit() = Some(Visit {
            window: window.clone(),
            from: from.clone(),
        });
        Self
    }
}

impl Drop for Visiting {
    fn drop(&mut self) {
        *visit() = None;
    }
}

#[cfg(target_os = "linux")]
fn types_through_the_portal() -> bool {
    use super::linux_session::{detect, InjectionTier};
    detect().injection == InjectionTier::Portal
}

/// Ask the screen something.
///
/// Not through the clipboard: the words of the last dictation may be on their
/// way into a window that is slow to answer, and the microphone of the next one
/// waits for this.
#[cfg(target_os = "linux")]
fn on_screen<T>(ask: impl FnOnce(&X11Clipboard) -> Option<T>) -> Option<T> {
    static SCREEN: Mutex<Option<X11Clipboard>> = Mutex::new(None);
    let mut screen = SCREEN.lock().unwrap_or_else(|error| error.into_inner());
    if screen.is_none() {
        *screen = X11Clipboard::connect();
    }
    ask(screen.as_ref()?)
}

/// The window in front, whoever put it there.
fn front() -> Option<Target> {
    #[cfg(target_os = "linux")]
    {
        Target::or_out_of_sight(on_screen(X11Clipboard::focused_window))
    }
    #[cfg(windows)]
    {
        super::windows_paste::PasteTarget::foreground()
            .map(|(window, app_id)| Target { window, app_id })
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        Some(Target { app_id: None })
    }
}

impl ClipboardState {
    fn target(&self) -> Option<Target> {
        #[cfg(target_os = "linux")]
        {
            Target::or_out_of_sight(self.selection.as_ref()?.focused_window())
        }
        #[cfg(not(target_os = "linux"))]
        {
            front()
        }
    }

    fn require_target(&self, expected: &Target) -> Result<(), InjectError> {
        if self.target().as_ref() == Some(expected) {
            Ok(())
        } else {
            Err(InjectError::NoTarget)
        }
    }

    /// Ask for a window to be put in front, with the keyboard. The answer
    /// comes in the system's own time, or never.
    fn ask_for(&self, window: &Target) {
        #[cfg(target_os = "linux")]
        if let Some(selection) = &self.selection {
            selection.ask_for(window);
        }
        #[cfg(windows)]
        window.window.ask_for_the_front();
        #[cfg(not(any(windows, target_os = "linux")))]
        let _ = window;
    }

    fn owner(&self) -> Option<u32> {
        #[cfg(target_os = "linux")]
        {
            self.selection.as_ref().and_then(X11Clipboard::owner)
        }
        #[cfg(windows)]
        {
            clipboard_win::seq_num().map(std::num::NonZeroU32::get)
        }
        #[cfg(not(any(windows, target_os = "linux")))]
        {
            None
        }
    }
}

#[cfg(target_os = "linux")]
struct X11Clipboard {
    connection: x11rb::rust_connection::RustConnection,
    root: x11rb::protocol::xproto::Window,
    selection: x11rb::protocol::xproto::Atom,
    active_window: x11rb::protocol::xproto::Atom,
}

#[cfg(target_os = "linux")]
impl X11Clipboard {
    fn connect() -> Option<Self> {
        use x11rb::connection::Connection;
        use x11rb::protocol::xproto::ConnectionExt;

        let (connection, screen) = x11rb::connect(None).ok()?;
        let root = connection.setup().roots.get(screen)?.root;
        let selection = connection
            .intern_atom(false, b"CLIPBOARD")
            .ok()?
            .reply()
            .ok()?
            .atom;
        let active_window = connection
            .intern_atom(false, b"_NET_ACTIVE_WINDOW")
            .ok()?
            .reply()
            .ok()?
            .atom;
        Some(Self {
            connection,
            root,
            selection,
            active_window,
        })
    }

    fn focused_window(&self) -> Option<Target> {
        use x11rb::protocol::xproto::{AtomEnum, ConnectionExt, InputFocus};

        let focus = self.connection.get_input_focus().ok()?.reply().ok()?.focus;
        // A window manager can leave its active-window hint behind when
        // keyboard focus moves to the desktop root.
        if focus == x11rb::NONE
            || focus == u32::from(InputFocus::POINTER_ROOT)
            || focus == self.root
        {
            return None;
        }

        // A missing WM hint is fine when X11 itself identifies the recipient.
        // Keep both IDs: the input focus can move before the WM hint updates.
        let active = self
            .connection
            .get_property(false, self.root, self.active_window, AtomEnum::WINDOW, 0, 1)
            .ok()?
            .reply()
            .ok()?
            .value32()
            .and_then(|mut values| values.next())
            .unwrap_or(focus);
        if active == x11rb::NONE || active == self.root {
            return None;
        }
        let app_id = self
            .window_app_id(active)
            .or_else(|| self.window_app_id(focus));
        Some(Target {
            focus,
            active,
            app_id,
        })
    }

    /// As a taskbar asks the window manager (source 2): a window comes out of
    /// the taskbar too. From another desktop it comes only after the desktop,
    /// which some window managers leave to whoever asks (openbox, tried).
    fn ask_for(&self, window: &Target) {
        use x11rb::connection::Connection;
        use x11rb::protocol::xproto::{ClientMessageEvent, ConnectionExt, EventMask};

        let ask = |window, what, data: [u32; 5]| {
            let event = ClientMessageEvent::new(32, window, what, data);
            let to = EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY;
            let _ = self.connection.send_event(false, self.root, to, event);
        };
        let here = self.atom(b"_NET_CURRENT_DESKTOP");
        let its = self.atom(b"_NET_WM_DESKTOP");
        if let (Some(here), Some(its)) = (here, its) {
            let desktop = self.number(window.active, its);
            // A window may be on every desktop.
            if let Some(desktop) = desktop.filter(|desktop| *desktop != u32::MAX) {
                if self.number(self.root, here) != Some(desktop) {
                    ask(self.root, here, [desktop, x11rb::CURRENT_TIME, 0, 0, 0]);
                }
            }
        }
        let from_a_taskbar = [2, x11rb::CURRENT_TIME, 0, 0, 0];
        ask(window.active, self.active_window, from_a_taskbar);
        let _ = self.connection.flush();
    }

    fn atom(&self, name: &[u8]) -> Option<x11rb::protocol::xproto::Atom> {
        use x11rb::protocol::xproto::ConnectionExt;

        let atom = self.connection.intern_atom(true, name).ok()?.reply().ok()?;
        Some(atom.atom).filter(|atom| *atom != x11rb::NONE)
    }

    /// A property that is one number.
    fn number(
        &self,
        window: x11rb::protocol::xproto::Window,
        property: x11rb::protocol::xproto::Atom,
    ) -> Option<u32> {
        use x11rb::protocol::xproto::{AtomEnum, ConnectionExt};

        let property = self
            .connection
            .get_property(false, window, property, AtomEnum::ANY, 0, 1);
        let value = property.ok()?.reply().ok()?;
        let number = value.value32()?.next();
        number
    }

    /// The key that writes a "v", which another one does on a Dvorak keyboard. By
    /// the first layout that has a "v": a Russian one has none, and there the
    /// shortcut is found by the place of the key.
    fn key_of_v(&self) -> Option<u8> {
        use x11rb::connection::Connection;
        use x11rb::protocol::xproto::ConnectionExt;

        let (first, last) = (
            self.connection.setup().min_keycode,
            self.connection.setup().max_keycode,
        );
        let map = self
            .connection
            .get_keyboard_mapping(first, last - first + 1)
            .ok()?
            .reply()
            .ok()?;
        let each = usize::from(map.keysyms_per_keycode).max(1);
        let signs = map.keysyms.iter().enumerate();
        let v = signs.filter(|(_, sign)| **sign == u32::from(b'v'));
        let (_, place) = v.map(|(at, _)| (at % each, at / each)).min()?;
        Some(first + u8::try_from(place).ok()?)
    }

    fn window_wm_class(&self, window: x11rb::protocol::xproto::Window) -> Option<Vec<u8>> {
        use x11rb::protocol::xproto::{AtomEnum, ConnectionExt};

        if window == x11rb::NONE {
            return None;
        }
        let cookie = self
            .connection
            .get_property(false, window, AtomEnum::WM_CLASS, AtomEnum::STRING, 0, 256)
            .ok()?;
        let reply = cookie.reply().ok()?;
        Some(reply.value)
    }

    fn window_app_id(&self, window: x11rb::protocol::xproto::Window) -> Option<String> {
        let raw = self.window_wm_class(window)?;
        linux_wm_class_app_id(&raw)
    }

    fn focused_window_is_terminal(&self, window: x11rb::protocol::xproto::Window) -> bool {
        self.window_wm_class(window)
            .is_some_and(|raw| is_linux_terminal_wm_class(&raw))
    }

    fn owner(&self) -> Option<u32> {
        use x11rb::protocol::xproto::ConnectionExt;

        self.connection
            .get_selection_owner(self.selection)
            .ok()?
            .reply()
            .ok()
            .map(|reply| reply.owner)
    }
}

fn with_clipboard<T>(
    operation: impl FnOnce(&mut ClipboardState) -> Result<T, InjectError>,
) -> Result<T, InjectError> {
    let mut slot = CLIPBOARD.lock().unwrap_or_else(|error| error.into_inner());
    let state = match slot.as_mut() {
        Some(state) => state,
        None => slot.insert(ClipboardState {
            clipboard: Clipboard::new()
                .map_err(|error| InjectError::Clipboard(error.to_string()))?,
            paste_number: 0,
            pending: None,
            #[cfg(target_os = "linux")]
            selection: X11Clipboard::connect(),
        }),
    };
    operation(state)
}

/// How long to wait after sending the paste before putting the clipboard back.
///
/// The receiving application reads the clipboard asynchronously, some of them
/// slowly. Restoring too early hands them the person's old clipboard instead of
/// the dictation, which looks like the dictation silently failed.
pub const RESTORE_DELAY: Duration = Duration::from_millis(900);

/// How long a window may take to come to the front.
const FRONT_LIMIT: Duration = Duration::from_millis(600);

/// How long the window with the words keeps the keyboard before the person is
/// taken back to the one they were looking at. Until it has read the paste, as
/// on the Mac, where the slowest real one took 149 ms.
const READ_TIME: Duration = Duration::from_millis(250);

/// What the person had on the clipboard before a dictation borrowed it.
pub enum Borrowed {
    /// Text we can put back.
    Text(String),
    /// An image we can put back.
    Image(arboard::ImageData<'static>),
    /// Something we could not read, like a file promise or custom format.
    ///
    /// Kept as a distinct case rather than collapsed into "nothing": restoring
    /// empty over an image the person had copied destroys it, and doing nothing
    /// at least leaves the dictation there for them to see and clear.
    Unreadable,
    /// The clipboard was empty.
    Nothing,
}

/// Should the clipboard be put back?
///
/// Two dictations inside one restore window is ordinary life, not an edge case —
/// a short answer, then another. The rule is ownership: only restore if what is
/// on the clipboard is still what this dictation put there. If the person copied
/// something of their own in the meantime, theirs wins and we leave it alone.
/// If a second dictation replaced ours, that dictation owns the restore.
pub fn should_restore(current: Option<&str>, what_we_wrote: &str) -> bool {
    current.is_some_and(|current| current == what_we_wrote)
}

/// Extract the primary application identifier from a Linux X11 `WM_CLASS`
/// property (`instance\0class\0`), preferring the application class over
/// sub-window instance names (such as Firefox's `Navigator\0firefox\0`).
pub fn linux_wm_class_app_id(raw: &[u8]) -> Option<String> {
    raw.split(|&byte| byte == 0)
        .filter(|segment| !segment.is_empty())
        .filter_map(|segment| std::str::from_utf8(segment).ok())
        .map(str::trim)
        .rfind(|segment| !segment.is_empty())
        .map(str::to_string)
}

/// Extract a normalized application identifier from a Windows executable path
/// (`C:\...\Slack.exe` -> `Slack`), falling back to the window class name when
/// the process path cannot be queried.
pub fn windows_app_id_from_path_or_class(
    exe_path: Option<&str>,
    class_name: &str,
) -> Option<String> {
    if let Some(path) = exe_path.map(str::trim).filter(|s| !s.is_empty()) {
        let file_name = path.rsplit(['\\', '/']).next().unwrap_or(path);
        let stem = if file_name.len() > 4
            && file_name[file_name.len() - 4..].eq_ignore_ascii_case(".exe")
        {
            &file_name[..file_name.len() - 4]
        } else {
            file_name
        }
        .trim();
        if !stem.is_empty() {
            return Some(stem.to_string());
        }
    }
    let class = class_name.trim();
    (!class.is_empty()).then(|| class.to_string())
}

/// Whether a Linux X11 `WM_CLASS` property (`instance\0class\0`) belongs to a
/// terminal emulator whose clipboard paste shortcut is `Ctrl+Shift+V`.
pub fn is_linux_terminal_wm_class(raw: &[u8]) -> bool {
    const TERMINALS: &[&str] = &[
        "alacritty",
        "blackbox",
        "com.mitchellh.ghostty",
        "contour",
        "cool-retro-term",
        "deepin-terminal",
        "evilvte",
        "foot",
        "footclient",
        "ghostty",
        "gnome-terminal",
        "gnome-terminal-server",
        "guake",
        "hyper",
        "kgx",
        "kitty",
        "konsole",
        "lxterminal",
        "mate-terminal",
        "mlterm",
        "org.wezfurlong.wezterm",
        "ptyxis",
        "qterminal",
        "rio",
        "roxterm",
        "rxvt",
        "sakura",
        "st",
        "st-256color",
        "tabby",
        "terminator",
        "terminology",
        "tilda",
        "tilix",
        "urxvt",
        "uxterm",
        "warp",
        "dev.warp.warp",
        "wezterm",
        "wezterm-gui",
        "xfce4-terminal",
        "xterm",
        "yakuake",
    ];
    raw.split(|&byte| byte == 0)
        .filter(|segment| !segment.is_empty())
        .filter_map(|segment| std::str::from_utf8(segment).ok())
        .any(|name| {
            TERMINALS
                .iter()
                .any(|terminal| name.eq_ignore_ascii_case(terminal))
        })
}

/// Whether a Windows foreground window class is a shell desktop or taskbar
/// surface that cannot receive dictated text.
pub fn is_windows_shell_surface(class_name: &str) -> bool {
    const SHELL_SURFACES: &[&str] = &[
        "Progman",
        "WorkerW",
        "Shell_TrayWnd",
        "Shell_SecondaryTrayWnd",
        "NotifyIconOverflowWindow",
        "TaskListThumbnailWnd",
    ];
    SHELL_SURFACES
        .iter()
        .any(|surface| class_name.eq_ignore_ascii_case(surface))
}

/// What to put back, given what was borrowed.
///
/// `None` means leave the clipboard alone.
pub fn restoration(borrowed: &Borrowed) -> Option<&str> {
    match borrowed {
        Borrowed::Text(text) => Some(text),
        // Writing an empty string over an unreadable item destroys it. Leaving
        // the dictation there is visible and recoverable; deleting a person's
        // copied image is not.
        Borrowed::Image(_) | Borrowed::Unreadable => None,
        Borrowed::Nothing => Some(""),
    }
}

/// Mark the clipboard so nothing syncs or archives it.
///
/// On Windows this registers the three formats that the shell and Cloud
/// Clipboard honour. They are advisory — a badly behaved clipboard manager can
/// ignore them — but they are the whole of what the platform offers, and they
/// are what keeps a dictated password out of a Microsoft account.
#[cfg(windows)]
pub fn write_excluded_from_history(text: &str) -> Result<(), InjectError> {
    use clipboard_win::{formats, Clipboard, Setter};

    let _clipboard =
        Clipboard::new_attempts(10).map_err(|error| InjectError::Clipboard(error.to_string()))?;

    // This one empties the clipboard first, which is what we want: the text
    // replaces whatever was there.
    formats::Unicode
        .write_clipboard(&text)
        .map_err(|error| InjectError::Clipboard(error.to_string()))?;

    for (name, payload) in [
        // Presence alone is the signal for this one.
        ("ExcludeClipboardContentFromMonitorProcessing", &[0_u8][..]),
        // These two are read as a DWORD: zero means "no".
        ("CanIncludeInClipboardHistory", &[0_u8, 0, 0, 0][..]),
        ("CanUploadToCloudClipboard", &[0_u8, 0, 0, 0][..]),
    ] {
        // `register_format` answers with an Option — a name that cannot be
        // registered simply has no format, and there is nothing to do about it.
        let Some(format) = clipboard_win::register_format(name) else {
            continue;
        };
        // `set_without_clear`, emphatically. The plain `set` empties the
        // clipboard first, so using it here would wipe the text written a moment
        // ago and leave nothing but a marker — dictation would paste an empty
        // string, and the privacy measure would have destroyed the feature it
        // was protecting.
        let _ = clipboard_win::raw::set_without_clear(format.get(), payload);
    }
    Ok(())
}

#[derive(Debug, PartialEq, Eq)]
pub enum InjectError {
    NoTarget,
    Clipboard(String),
    Keystroke(String),
}

impl std::fmt::Display for InjectError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            InjectError::NoTarget => f.write_str("Select a text field to paste the dictation."),
            InjectError::Clipboard(detail) => {
                write!(f, "The clipboard could not be used: {detail}")
            }
            InjectError::Keystroke(detail) => write!(
                f,
                "The text could not be pasted: {detail}. \
                 It is on the clipboard — press paste to insert it."
            ),
        }
    }
}

impl std::error::Error for InjectError {}

/// Write into the window where the dictation began.
///
/// A person who has looked away since gets their window back as soon as the
/// words are in place. Where the first one does not come forward, nothing is
/// pasted and the words wait.
pub fn insert(text: &str, target: Option<Target>) -> Result<(), InjectError> {
    if text.is_empty() {
        return Ok(());
    }

    let target = target.ok_or(InjectError::NoTarget)?;
    let looked_at = front();
    if looked_at.as_ref() == Some(&target) {
        return paste(text, &target);
    }
    let _visiting = Visiting::begin(&target, &looked_at);
    bring_forward(&target);
    let pasted = paste(text, &target);
    if pasted.is_ok() {
        std::thread::sleep(READ_TIME);
        #[cfg(windows)]
        target.window.wait_for_input();
    }
    // Whoever has gone to a third window meanwhile stays there. A window that
    // came forward without taking the keyboard does not keep the person.
    let elsewhere = front().is_some_and(|front| !front.is_same_window(&target));
    if let (Some(place), false) = (looked_at, elsewhere) {
        bring_forward(&place);
    }
    pasted
}

/// Put a window in front and wait until it has the keyboard, or for as long as
/// that may take. The check before the paste says which it was.
fn bring_forward(window: &Target) {
    let asked = with_clipboard(|state| {
        state.ask_for(window);
        Ok(())
    });
    let end = Instant::now() + FRONT_LIMIT;
    while asked.is_ok() && front().as_ref() != Some(window) && Instant::now() < end {
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// Paste only while the original destination still has focus.
///
/// Borrow the clipboard, send the paste shortcut, give the receiving application
/// time to read it, then put the person's clipboard back if it is still ours.
///
/// Capture can start immediately. Only an overlapping paste waits for the
/// previous recipient's read window, without holding the clipboard lock.
fn paste(text: &str, target: &Target) -> Result<(), InjectError> {
    paste_checked(text, target, || true)
}

fn paste_checked(
    text: &str,
    target: &Target,
    permitted: impl Fn() -> bool,
) -> Result<(), InjectError> {
    static LAST_PASTE: Mutex<Option<std::thread::JoinHandle<()>>> = Mutex::new(None);
    let mut previous = LAST_PASTE.lock().unwrap_or_else(|e| e.into_inner());
    // Take over the restore first. Otherwise a slow reader of the previous
    // shortcut can receive this take, even in a different window.
    let paste_number = with_clipboard(|state| {
        state.require_target(target)?;
        state.paste_number = state.paste_number.wrapping_add(1);
        Ok(state.paste_number)
    })?;
    if let Some(worker) = previous.take() {
        let _ = worker.join();
    }
    let prepared = with_clipboard(|state| {
        state.require_target(target)?;
        #[cfg(target_os = "linux")]
        let paste_with_shift = if target.active == x11rb::NONE {
            receipt::active_app().is_some_and(|app| is_linux_terminal_wm_class(app.as_bytes()))
        } else {
            let selection = state.selection.as_ref();
            selection.is_some_and(|selection| selection.focused_window_is_terminal(target.active))
        };
        #[cfg(not(target_os = "linux"))]
        let paste_with_shift = false;

        let current = state.clipboard.get_text();
        let already_borrowed = state
            .pending
            .as_ref()
            .is_some_and(|paste| paste.owns(current.as_deref().ok(), state.owner()));
        let borrowed = (!already_borrowed).then(|| match current {
            Ok(previous) if previous.is_empty() => Borrowed::Nothing,
            Ok(previous) => Borrowed::Text(previous),
            Err(text_error) => match state.clipboard.get_image() {
                Ok(image) => Borrowed::Image(image),
                Err(arboard::Error::ContentNotAvailable)
                    if matches!(text_error, arboard::Error::ContentNotAvailable) =>
                {
                    Borrowed::Nothing
                }
                Err(_) => Borrowed::Unreadable,
            },
        });
        // Reading another application's clipboard can block.
        state.require_target(target)?;
        write_dictated_text(&mut state.clipboard, text)?;
        #[cfg(target_os = "linux")]
        {
            // Arboard flushes the X11 ownership request without waiting for
            // the server. Read on its connection before inspecting the owner
            // from ours, so we cannot remember the previous owner's window.
            let _ = state.clipboard.get_text();
        }

        // Consecutive pastes share the original item while we still own the
        // clipboard. A dictation must never come back as an ordinary copy.
        let borrowed =
            borrowed.unwrap_or_else(|| state.pending.take().expect("previous paste").borrowed);
        state.pending = Some(PendingPaste {
            text: text.to_owned(),
            borrowed,
            owner: state.owner(),
        });
        Ok(paste_with_shift)
    });

    let ready = || {
        if !permitted() {
            return Err(InjectError::NoTarget);
        }
        with_clipboard(|state| {
            let paste = state.pending.as_ref().ok_or(InjectError::NoTarget)?;
            let current = state.clipboard.get_text().ok();
            if !paste.owns(current.as_deref(), state.owner()) {
                return Err(InjectError::NoTarget);
            }
            state.require_target(target)
        })
    };
    let sent = prepared.and_then(|shift| send_paste(shift, ready));
    if matches!(sent, Err(InjectError::NoTarget | InjectError::Clipboard(_))) {
        // No paste went out. Give back only a clipboard we still own.
        restore(paste_number);
    }
    sent?;

    #[cfg(target_os = "linux")]
    if types_through_the_portal() {
        let (text, target) = (text.to_owned(), target.clone());
        std::thread::spawn(move || {
            if super::linux_portal::hands_were_in_the_way() {
                let _ = paste(&text, &target);
            }
        });
    }
    #[cfg(windows)]
    let target_window = target.window;
    *previous = Some(std::thread::spawn(move || {
        std::thread::sleep(RESTORE_DELAY);
        #[cfg(windows)]
        target_window.wait_for_input();
        restore(paste_number);
    }));
    Ok(())
}

fn restore(paste_number: u64) {
    let _ = with_clipboard(|state| {
        if state.paste_number != paste_number {
            return Ok(());
        }
        let Some(paste) = state.pending.take() else {
            return Ok(());
        };
        let current = state.clipboard.get_text().ok();
        if !paste.owns(current.as_deref(), state.owner()) {
            return Ok(());
        }
        match paste.borrowed {
            Borrowed::Image(image) => {
                let _ = state.clipboard.set_image(image);
            }
            Borrowed::Text(previous) => {
                // Mark the restored text excluded from clipboard history so
                // restoring what was already there does not duplicate it in
                // Win+V, Cloud Clipboard, or Linux clipboard managers.
                let _ = write_dictated_text(&mut state.clipboard, &previous);
            }
            Borrowed::Nothing => {
                let _ = state.clipboard.clear();
            }
            Borrowed::Unreadable => {}
        }
        Ok(())
    });
}

/// Put the text on the clipboard and leave it there.
///
/// For the two times the paste is the person's own: a desktop session that
/// lets nothing type into other windows, and words leaving a take block that
/// is the only place they are. No shortcut is sent and nothing is put back
/// afterwards, because the person's paste is what reads it.
pub fn copy(text: &str) -> Result<(), InjectError> {
    with_clipboard(|state| {
        write_dictated_text(&mut state.clipboard, text)?;
        state.pending = None;
        Ok(())
    })
}

fn write_dictated_text(_clipboard: &mut Clipboard, text: &str) -> Result<(), InjectError> {
    // The same exclusion as a dictation: these are dictated words.
    #[cfg(windows)]
    {
        write_excluded_from_history(text)
    }
    #[cfg(not(windows))]
    {
        let contents = _clipboard.set();
        #[cfg(target_os = "linux")]
        let contents = {
            use arboard::SetExtLinux;
            contents.exclude_from_history()
        };
        contents
            .text(text.to_owned())
            .map_err(|error| InjectError::Clipboard(error.to_string()))
    }
}

/// The paste shortcut for this platform.
fn send_paste(
    with_shift: bool,
    ready: impl Fn() -> Result<(), InjectError>,
) -> Result<(), InjectError> {
    #[cfg(windows)]
    {
        let _ = with_shift;
        super::windows_paste::send_paste(ready)
    }
    #[cfg(target_os = "linux")]
    if types_through_the_portal() {
        return paste_through_the_portal(with_shift, ready);
    }
    #[cfg(not(windows))]
    {
        use enigo::{Enigo, Keyboard, Settings};
        use std::cell::RefCell;

        // Every key of the chord is let go below, and one that a hand holds is
        // put back. Enigo would let that one go as well when it leaves.
        let settings = Settings {
            release_keys_when_dropped: false,
            ..Settings::default()
        };
        let enigo =
            Enigo::new(&settings).map_err(|error| InjectError::Keystroke(error.to_string()))?;
        let enigo = RefCell::new(enigo);
        let press = |key, direction| {
            let pressed = enigo.borrow_mut().key(key, direction);
            pressed.map_err(|error| InjectError::Keystroke(error.to_string()))
        };
        #[cfg(target_os = "linux")]
        {
            use enigo::{Direction, Key};

            let _own_keys = super::linux_keyboard::OwnKeys::begin();
            let hands = super::linux_keyboard::Hands::find();
            let held = hands.as_ref().map(|hands| hands.held()).unwrap_or_default();
            let raw = |code: u8, direction| {
                let _ = enigo.borrow_mut().raw(code.into(), direction);
            };
            // A key that was put back after an earlier paste still counts as
            // pressed here, and pressing it once more would do nothing: the
            // person would get a "v" and not their words.
            for key in [Key::Control, Key::Shift] {
                let _ = press(key, Direction::Release);
            }
            let let_go = || {
                for (code, _) in held.iter().filter(|(_, is_control)| !is_control) {
                    raw(*code, Direction::Release);
                }
            };
            let typed = paste_chord(with_shift, ready, let_go, press);
            // What the hand still holds is down again, so that its release is
            // the end of the next dictation.
            if let Some(hands) = &hands {
                for (code, _) in held.iter().filter(|(code, _)| hands.misses(*code)) {
                    raw(*code, Direction::Press);
                }
            }
            typed
        }
        #[cfg(not(target_os = "linux"))]
        paste_chord(with_shift, ready, || {}, press)
    }
}

/// The same shortcut, typed on a keyboard that the desktop lends for it.
#[cfg(target_os = "linux")]
fn paste_through_the_portal(
    with_shift: bool,
    ready: impl Fn() -> Result<(), InjectError>,
) -> Result<(), InjectError> {
    use enigo::{Direction, Key};

    /// The numbers of X11 are those of the kernel and eight more.
    const X11: i32 = 8;
    const V: i32 = 47;
    let v = on_screen(X11Clipboard::key_of_v).map_or(V, |code| i32::from(code) - X11);
    super::linux_portal::with_keyboard(|press| {
        paste_chord(
            with_shift,
            ready,
            || {},
            |key, direction| {
                let code = match key {
                    Key::Control => 29,
                    Key::Shift => 42,
                    _ => v,
                };
                if direction != Direction::Release {
                    press(code, true)?;
                }
                if direction != Direction::Press {
                    press(code, false)?;
                }
                Ok(())
            },
        )
    })
}

#[cfg(not(windows))]
fn paste_chord(
    with_shift: bool,
    ready: impl Fn() -> Result<(), InjectError>,
    let_go: impl FnOnce(),
    mut press: impl FnMut(enigo::Key, enigo::Direction) -> Result<(), InjectError>,
) -> Result<(), InjectError> {
    use enigo::{Direction, Key};
    // Command on macOS, Control everywhere else.
    let modifier = if cfg!(target_os = "macos") {
        Key::Meta
    } else {
        Key::Control
    };

    ready()?;
    press(modifier, Direction::Press)?;
    // Whatever a hand holds would make another shortcut of this one. It goes up
    // after Control is down: an Alt that comes up alone opens a menu.
    let_go();
    // A client can change focus or the selection in response to Control.
    // Allow one X11 key interval for that response before the final check.
    let before_v = || {
        #[cfg(target_os = "linux")]
        std::thread::sleep(Duration::from_millis(
            enigo::Settings::default().linux_delay.into(),
        ));
        ready()
    };
    let typed = if with_shift {
        match press(Key::Shift, Direction::Press) {
            Ok(()) => {
                // Use uppercase 'V' while Shift is held so libxdo emits
                // Keysym::V rather than unshifted 'v' on non-Latin XKB maps
                // (such as Russian), matching Ctrl+Shift+V in terminals.
                let clicked = before_v().and_then(|()| press(Key::Unicode('V'), Direction::Click));
                let shift_released = press(Key::Shift, Direction::Release);
                clicked.and(shift_released)
            }
            Err(error) => Err(error),
        }
    } else {
        before_v().and_then(|()| press(Key::Unicode('v'), Direction::Click))
    };
    // The modifier is released even if the keystroke failed. A stuck modifier
    // would leave the person's keyboard behaving as though a key were welded
    // down, which is far worse than a dictation that did not paste.
    let released = press(modifier, Direction::Release);
    typed.and(released)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "linux")]
    #[test]
    fn a_window_that_has_not_taken_the_keyboard_is_still_that_window() {
        let window = Target::for_app_id("chat");
        let mut busy = window.clone();
        busy.focus = 7;
        assert!(busy != window && busy.is_same_window(&window));
        busy.active = 7;
        assert!(!busy.is_same_window(&window));
    }

    /// The first words are being written in the chat while the person, who is in
    /// the letter already, presses the key again.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_press_during_a_visit_is_meant_for_the_window_the_person_is_in() {
        let place = |active| Target {
            focus: active,
            active,
            app_id: None,
        };
        let [chat, letter, notes] = [1, 2, 3].map(place);
        let visit = Visit {
            window: chat.clone(),
            from: Some(letter.clone()),
        };
        let mut busy = chat.clone();
        busy.focus = 9;
        for (front, person, why) in [
            (Some(&chat), &letter, "Ramble brought the chat forward"),
            (Some(&busy), &letter, "and it takes the keyboard late"),
            (None, &letter, "one goes and the next is not there yet"),
            (Some(&letter), &letter, "it has the letter back"),
            (Some(&notes), &notes, "the person has gone on to a third"),
        ] {
            let found = visit.place_of_the_person(front.cloned());
            assert!(found.as_ref() == Some(person), "{why}");
        }
    }

    #[cfg(not(windows))]
    #[test]
    fn losing_the_target_after_modifiers_releases_them_without_pasting() {
        use ::enigo::{Direction, Key};
        use std::cell::Cell;

        for shift in [false, true] {
            let ready = Cell::new(true);
            let mut keys = Vec::new();
            let result = paste_chord(
                shift,
                || ready.get().then_some(()).ok_or(InjectError::NoTarget),
                || {},
                |key, direction| {
                    keys.push((key, direction));
                    ready.set(false);
                    Ok(())
                },
            );
            assert!(matches!(result, Err(InjectError::NoTarget)));
            let modifier = if cfg!(target_os = "macos") {
                Key::Meta
            } else {
                Key::Control
            };
            let mut expected = vec![(modifier, Direction::Press)];
            if shift {
                expected.extend([
                    (Key::Shift, Direction::Press),
                    (Key::Shift, Direction::Release),
                ]);
            }
            expected.push((modifier, Direction::Release));
            assert_eq!(keys, expected);
        }
    }

    /// The person already holds the key for the next dictation when the words
    /// of the last one arrive. Whatever key that is, the window is sent the
    /// chord and nothing else, and the hold goes on until the hand lets go.
    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "needs an empty X display"]
    fn a_paste_over_a_held_key_is_clean_and_is_not_heard() {
        use crate::adapters::hotkey::{Hotkey, HotkeyTracker};
        use ramble_core::hotkey::Action;
        use std::sync::Arc;
        use std::time::Instant;
        use x11rb::connection::Connection;
        use x11rb::protocol::xinput::DeviceUse;
        use x11rb::protocol::xproto::{self, ConnectionExt, CreateWindowAux, EventMask};
        use x11rb::protocol::{xinput, xtest, Event};

        let (screen, number) = x11rb::connect(None).unwrap();
        let root = screen.setup().roots[number].root;

        // A window that has the keyboard and tells what it is sent.
        let window = screen.generate_id().unwrap();
        let wants = CreateWindowAux::new().event_mask(EventMask::KEY_PRESS);
        let kind = xproto::WindowClass::INPUT_OUTPUT;
        screen
            .create_window(0, window, root, 0, 0, 9, 9, 0, kind, 0, &wants)
            .unwrap();
        screen.map_window(window).unwrap();
        screen
            .set_input_focus(xproto::InputFocus::PARENT, window, x11rb::CURRENT_TIME)
            .unwrap()
            .check()
            .unwrap();

        // The hand is on a keyboard of its own, as in life, and not on the one
        // that programs type with.
        let first = xinput::X11_EXTENSION_NAME;
        let first = screen.query_extension(first.as_bytes()).unwrap();
        let first = first.reply().unwrap().first_event;
        let listed = xinput::list_input_devices(&screen).unwrap();
        let listed = listed.reply().unwrap();
        let keyboard = listed
            .devices
            .iter()
            .zip(&listed.names)
            .find(|(one, name)| {
                one.device_use == DeviceUse::IS_X_EXTENSION_KEYBOARD
                    && !String::from_utf8_lossy(&name.name).contains("XTEST")
            });
        let keyboard = keyboard.expect("a keyboard").0.device_id;
        let hand = |code: u8, down: bool| {
            let kind = first + if down { 1 } else { 2 };
            xtest::fake_input(&screen, kind, code, 0, root, 0, 0, keyboard)
                .unwrap()
                .check()
                .unwrap();
            std::thread::sleep(Duration::from_millis(60));
        };

        let origin = Instant::now();
        let tracker = Arc::new(Mutex::new(HotkeyTracker::new(Hotkey::RightControl)));
        let actions = Arc::new(Mutex::new(Vec::new()));
        let (ears, said) = (Arc::clone(&tracker), Arc::clone(&actions));
        std::thread::spawn(move || {
            let _ = crate::adapters::linux_keyboard::listen(move |key, pressed, at| {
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
            });
        });
        std::thread::sleep(Duration::from_millis(300));

        let keys = [
            (Hotkey::RightControl, 105),
            (Hotkey::RightAlt, 108),
            (Hotkey::RightShift, 62),
            (Hotkey::LeftControl, 37),
        ];
        // Twice: what one paste leaves behind may spoil the next.
        for (hotkey, code) in keys.into_iter().chain(keys) {
            for with_shift in [false, true] {
                let case = format!("{hotkey:?}, with Shift: {with_shift}");
                tracker.lock().unwrap().rebind(hotkey);
                // Nobody holds anything: the plain paste, not heard either.
                for held in [false, true] {
                    actions.lock().unwrap().clear();
                    if held {
                        hand(code, true);
                        assert_eq!(*actions.lock().unwrap(), [Action::Press], "{case}");
                    }
                    while screen.poll_for_event().unwrap().is_some() {}
                    send_paste(with_shift, || Ok(())).unwrap();
                    std::thread::sleep(Duration::from_millis(100));

                    let mut last = None;
                    while let Some(event) = screen.poll_for_event().unwrap() {
                        if let Event::KeyPress(key) = event {
                            if ![37, 50, 62, 105, 108].contains(&key.detail) {
                                last = Some(u16::from(key.state) & 0xff);
                            }
                        }
                    }
                    let chord = 4 | u16::from(with_shift);
                    assert_eq!(last, Some(chord), "{case}, held: {held}");

                    let before: &[Action] = if held { &[Action::Press] } else { &[] };
                    assert_eq!(*actions.lock().unwrap(), before, "{case}, held: {held}");
                    if held {
                        hand(code, false);
                        let last = actions.lock().unwrap().last().copied();
                        assert!(matches!(last, Some(Action::Release { .. })), "{case}");
                    }
                    let down = screen.query_keymap().unwrap().reply().unwrap().keys;
                    assert_eq!(down, [0; 32], "a key stays down: {case}, held: {held}");
                }
                // The next press is not the second one of a double tap.
                std::thread::sleep(Duration::from_millis(400));
            }
        }
    }

    #[test]
    fn our_own_text_is_ours_to_put_back() {
        assert!(should_restore(Some("dictated"), "dictated"));
    }

    /// The person copied something while the restore was pending. Theirs wins.
    #[test]
    fn a_persons_own_copy_is_never_overwritten() {
        assert!(!should_restore(Some("their own copy"), "dictated"));
        assert!(!should_restore(None, "dictated"));
    }

    /// Two dictations inside one restore window is ordinary life. The second one
    /// owns the clipboard, and therefore owns putting it back.
    #[test]
    fn a_second_dictation_takes_over_the_restore() {
        assert!(!should_restore(Some("the second dictation"), "the first"));
    }

    #[test]
    fn a_new_clipboard_owner_keeps_even_an_identical_copy() {
        let paste = PendingPaste {
            text: "dictation".into(),
            borrowed: Borrowed::Text("previous clipboard".into()),
            owner: Some(1),
        };
        assert!(paste.owns(Some("dictation"), Some(1)));
        assert!(!paste.owns(Some("dictation"), Some(2)));
    }

    #[test]
    fn text_is_put_back_and_an_empty_clipboard_is_emptied_again() {
        assert_eq!(restoration(&Borrowed::Text("notes".into())), Some("notes"));
        assert_eq!(restoration(&Borrowed::Nothing), Some(""));
    }

    /// An image the person copied is not something to overwrite with "". The
    /// dictation staying visible is recoverable; their picture is not.
    #[test]
    fn something_we_could_not_read_is_left_alone_rather_than_destroyed() {
        assert_eq!(restoration(&Borrowed::Unreadable), None);
    }

    #[test]
    fn the_restore_waits_long_enough_for_a_slow_application_to_read() {
        assert!(RESTORE_DELAY >= Duration::from_millis(500));
    }

    #[test]
    fn linux_terminal_wm_classes_use_ctrl_shift_v() {
        for raw in [
            &b"xfce4-terminal\0Xfce4-terminal\0"[..],
            &b"gnome-terminal-server\0Gnome-terminal\0"[..],
            &b"konsole\0konsole\0"[..],
            &b"Alacritty\0Alacritty\0"[..],
            &b"kitty\0kitty\0"[..],
            &b"org.wezfurlong.wezterm\0org.wezfurlong.wezterm\0"[..],
            &b"com.mitchellh.ghostty\0ghostty\0"[..],
            &b"xterm\0XTerm\0"[..],
        ] {
            assert!(is_linux_terminal_wm_class(raw), "{raw:?}");
        }
        for raw in [
            &b""[..],
            &b"firefox\0Firefox\0"[..],
            &b"code\0Code\0"[..],
            &b"gedit\0Gedit\0"[..],
            &b"chromium\0Chromium\0"[..],
        ] {
            assert!(!is_linux_terminal_wm_class(raw), "{raw:?}");
        }
    }

    #[test]
    fn windows_shell_surfaces_are_not_paste_targets() {
        for class_name in [
            "Progman",
            "WorkerW",
            "Shell_TrayWnd",
            "Shell_SecondaryTrayWnd",
            "NotifyIconOverflowWindow",
            "TaskListThumbnailWnd",
            "shell_traywnd",
        ] {
            assert!(is_windows_shell_surface(class_name), "{class_name}");
        }
        for class_name in [
            "",
            "Notepad",
            "Chrome_WidgetWin_1",
            "ConsoleWindowClass",
            "CASCADIA_HOSTING_WINDOW_CLASS",
            "Windows.UI.Core.CoreWindow",
        ] {
            assert!(!is_windows_shell_surface(class_name), "{class_name}");
        }
    }

    #[test]
    fn linux_wm_class_extracts_application_class_for_tone_profiles() {
        assert_eq!(
            linux_wm_class_app_id(b"Navigator\0firefox\0").as_deref(),
            Some("firefox")
        );
        assert_eq!(
            linux_wm_class_app_id(b"slack\0Slack\0").as_deref(),
            Some("Slack")
        );
        assert_eq!(
            linux_wm_class_app_id(b"Alacritty\0Alacritty\0").as_deref(),
            Some("Alacritty")
        );
        assert_eq!(
            linux_wm_class_app_id(b"gnome-terminal-server\0Gnome-terminal\0").as_deref(),
            Some("Gnome-terminal")
        );
        assert_eq!(linux_wm_class_app_id(b""), None);
    }

    #[test]
    fn windows_app_id_prefers_executable_stem_and_falls_back_to_class() {
        assert_eq!(
            windows_app_id_from_path_or_class(
                Some(r"C:\Users\dev\AppData\Local\slack\slack.exe"),
                "Chrome_WidgetWin_1"
            )
            .as_deref(),
            Some("slack")
        );
        assert_eq!(
            windows_app_id_from_path_or_class(
                Some(r"C:\Program Files\Microsoft VS Code\Code.EXE"),
                "Chrome_WidgetWin_1"
            )
            .as_deref(),
            Some("Code")
        );
        assert_eq!(
            windows_app_id_from_path_or_class(None, "Notepad").as_deref(),
            Some("Notepad")
        );
        assert_eq!(windows_app_id_from_path_or_class(None, ""), None);
    }
}
