//! The tray picture.
//!
//! Six static pictures, never animated: ready, turning on, listening,
//! recording a meeting, writing, and needs you. Done goes back to ready.
//! Each state is readable without colour. Which picture shows is decided here,
//! in plain types, and the tray only wears it.

use crate::take::{Block, Ending, Mark};

/// What the tray says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrayState {
    Ready,
    TurningOn,
    Listening,
    Recording,
    Writing,
    NeedsYou,
}

/// The bar the tray sits on, which decides the picture's ink.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bar {
    Light,
    Dark,
}

/// What the tray remembers between blocks.
#[derive(Debug, Default)]
pub struct TrayMemory {
    /// A microphone that gave nothing is still a thing to fix after the block
    /// has gone, until a take records.
    microphone_missing: bool,
    /// A failed dictation keeps the tray in NeedsYou until the next take starts
    /// or succeeds.
    last_failed: bool,
}

impl TrayMemory {
    /// The tray's state while the block shows `block`.
    pub fn state(&mut self, block: &Block, model_ready: bool) -> TrayState {
        self.state_with_meeting(block, model_ready, false)
    }

    /// The tray's state while the block shows `block` and optional meeting recording runs.
    pub fn state_with_meeting(
        &mut self,
        block: &Block,
        model_ready: bool,
        recording_meeting: bool,
    ) -> TrayState {
        match block {
            Block::Take {
                mark: Mark::Recording | Mark::HandsFree,
                ..
            } => {
                self.microphone_missing = false;
                self.last_failed = false;
            }
            Block::Ending {
                ending: Ending::NoMicrophone,
            } => self.microphone_missing = true,
            Block::Ending {
                ending: Ending::Failed | Ending::FailedHeld,
            } => self.last_failed = true,
            Block::Ending {
                ending: Ending::Pasted | Ending::Copied | Ending::Kept | Ending::NothingToInsert,
            } => self.last_failed = false,
            _ => {}
        }
        match block {
            Block::Take {
                mark: Mark::Recording | Mark::HandsFree,
                ..
            } => TrayState::Listening,
            _ if recording_meeting => TrayState::Recording,
            Block::Take {
                mark: Mark::Working,
                ..
            } => TrayState::Writing,
            Block::Waiting { .. } => TrayState::NeedsYou,
            _ if self.microphone_missing || self.last_failed || !model_ready => TrayState::NeedsYou,
            Block::Take {
                mark: Mark::Starting,
                ..
            } => TrayState::TurningOn,
            _ => TrayState::Ready,
        }
    }
}

/// The sizes the pictures are drawn at.
const SIZES: [u32; 4] = [16, 20, 24, 32];

/// The picture's size in pixels for a tray drawn at `scale`.
pub fn picture_size(scale: f64) -> u32 {
    if !scale.is_finite() || scale <= 0.0 {
        return SIZES[0];
    }
    let wanted = 16.0 * scale;
    SIZES
        .into_iter()
        .find(|&size| f64::from(size) >= wanted - 0.01)
        .unwrap_or(SIZES[SIZES.len() - 1])
}

/// The bar the tray sits on.
///
/// Windows says whether its taskbar is light. On Linux `theme` is the
/// desktop's light or dark style, as the window reads it; see [`linux_bar`].
pub fn bar(theme: Option<tauri::Theme>) -> Bar {
    #[cfg(windows)]
    {
        let _ = theme;
        use winreg::enums::HKEY_CURRENT_USER;
        let light = winreg::RegKey::predef(HKEY_CURRENT_USER)
            .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
            .and_then(|key| key.get_value::<u32, _>("SystemUsesLightTheme"));
        // Missing means a Windows older than the setting: its taskbar is dark.
        if light.unwrap_or(0) == 0 {
            Bar::Dark
        } else {
            Bar::Light
        }
    }
    #[cfg(target_os = "linux")]
    {
        linux_bar(std::env::var("XDG_CURRENT_DESKTOP").ok().as_deref(), theme)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = theme;
        Bar::Light
    }
}

/// The panel a Linux tray sits on.
///
/// GNOME, Ubuntu and Cinnamon keep a dark panel in both styles. Desktops whose
/// panels follow the light/dark desktop theme (KDE Plasma, Xfce, MATE, LXQt,
/// Budgie, COSMIC, Sway, Hyprland) receive the light set on light themes.
/// `desktop` is `XDG_CURRENT_DESKTOP`, a colon-separated list such as
/// `ubuntu:GNOME`.
pub fn linux_bar(desktop: Option<&str>, theme: Option<tauri::Theme>) -> Bar {
    let follows_theme = desktop.is_some_and(|names| {
        names.split(':').any(|name| {
            matches!(
                name.to_ascii_uppercase().as_str(),
                "KDE" | "XFCE" | "MATE" | "LXQT" | "BUDGIE" | "COSMIC" | "SWAY" | "HYPRLAND"
            )
        })
    });
    if follows_theme && theme == Some(tauri::Theme::Light) {
        Bar::Light
    } else {
        Bar::Dark
    }
}

/// What the tray says when pointed at: the state in words, so the picture is
/// never the only place it is said. The sentence's id in the language tables;
/// the one at rest names the dictation key as `{key}`.
pub fn tooltip(state: TrayState, model_ready: bool, microphone_missing: bool) -> &'static str {
    tooltip_for(state, model_ready, microphone_missing, false)
}

pub fn tooltip_for(
    state: TrayState,
    model_ready: bool,
    microphone_missing: bool,
    last_failed: bool,
) -> &'static str {
    match state {
        TrayState::TurningOn => "tray.turningOn",
        TrayState::Listening => "tray.listening",
        TrayState::Recording => "tray.recording",
        TrayState::Writing => "tray.writing",
        TrayState::NeedsYou if !model_ready => "tray.noModel",
        TrayState::NeedsYou if microphone_missing => "tray.noMicrophone",
        TrayState::NeedsYou if last_failed => "tray.failed",
        TrayState::NeedsYou => "tray.waiting",
        TrayState::Ready => "tray.ready",
    }
}

/// The picture for `state`, drawn `size` pixels square for `bar`.
pub fn picture(state: TrayState, size: u32, bar: Bar) -> tauri::image::Image<'static> {
    use tauri::include_image as png;
    use Bar::{Dark, Light};
    use TrayState::{Listening, NeedsYou, Ready, Recording, TurningOn, Writing};
    match (state, size, bar) {
        (Ready, 16, Light) => png!("icons/tray/ready-16-light.png"),
        (Ready, 20, Light) => png!("icons/tray/ready-20-light.png"),
        (Ready, 24, Light) => png!("icons/tray/ready-24-light.png"),
        (Ready, _, Light) => png!("icons/tray/ready-32-light.png"),
        (Ready, 16, Dark) => png!("icons/tray/ready-16-dark.png"),
        (Ready, 20, Dark) => png!("icons/tray/ready-20-dark.png"),
        (Ready, 24, Dark) => png!("icons/tray/ready-24-dark.png"),
        (Ready, _, Dark) => png!("icons/tray/ready-32-dark.png"),
        (TurningOn, 16, Light) => png!("icons/tray/turning-on-16-light.png"),
        (TurningOn, 20, Light) => png!("icons/tray/turning-on-20-light.png"),
        (TurningOn, 24, Light) => png!("icons/tray/turning-on-24-light.png"),
        (TurningOn, _, Light) => png!("icons/tray/turning-on-32-light.png"),
        (TurningOn, 16, Dark) => png!("icons/tray/turning-on-16-dark.png"),
        (TurningOn, 20, Dark) => png!("icons/tray/turning-on-20-dark.png"),
        (TurningOn, 24, Dark) => png!("icons/tray/turning-on-24-dark.png"),
        (TurningOn, _, Dark) => png!("icons/tray/turning-on-32-dark.png"),
        (Listening, 16, Light) => png!("icons/tray/listening-16-light.png"),
        (Listening, 20, Light) => png!("icons/tray/listening-20-light.png"),
        (Listening, 24, Light) => png!("icons/tray/listening-24-light.png"),
        (Listening, _, Light) => png!("icons/tray/listening-32-light.png"),
        (Listening, 16, Dark) => png!("icons/tray/listening-16-dark.png"),
        (Listening, 20, Dark) => png!("icons/tray/listening-20-dark.png"),
        (Listening, 24, Dark) => png!("icons/tray/listening-24-dark.png"),
        (Listening, _, Dark) => png!("icons/tray/listening-32-dark.png"),
        (Recording, 16, Light) => png!("icons/tray/recording-16-light.png"),
        (Recording, 20, Light) => png!("icons/tray/recording-20-light.png"),
        (Recording, 24, Light) => png!("icons/tray/recording-24-light.png"),
        (Recording, _, Light) => png!("icons/tray/recording-32-light.png"),
        (Recording, 16, Dark) => png!("icons/tray/recording-16-dark.png"),
        (Recording, 20, Dark) => png!("icons/tray/recording-20-dark.png"),
        (Recording, 24, Dark) => png!("icons/tray/recording-24-dark.png"),
        (Recording, _, Dark) => png!("icons/tray/recording-32-dark.png"),
        (Writing, 16, Light) => png!("icons/tray/writing-16-light.png"),
        (Writing, 20, Light) => png!("icons/tray/writing-20-light.png"),
        (Writing, 24, Light) => png!("icons/tray/writing-24-light.png"),
        (Writing, _, Light) => png!("icons/tray/writing-32-light.png"),
        (Writing, 16, Dark) => png!("icons/tray/writing-16-dark.png"),
        (Writing, 20, Dark) => png!("icons/tray/writing-20-dark.png"),
        (Writing, 24, Dark) => png!("icons/tray/writing-24-dark.png"),
        (Writing, _, Dark) => png!("icons/tray/writing-32-dark.png"),
        (NeedsYou, 16, Light) => png!("icons/tray/needs-16-light.png"),
        (NeedsYou, 20, Light) => png!("icons/tray/needs-20-light.png"),
        (NeedsYou, 24, Light) => png!("icons/tray/needs-24-light.png"),
        (NeedsYou, _, Light) => png!("icons/tray/needs-32-light.png"),
        (NeedsYou, 16, Dark) => png!("icons/tray/needs-16-dark.png"),
        (NeedsYou, 20, Dark) => png!("icons/tray/needs-20-dark.png"),
        (NeedsYou, 24, Dark) => png!("icons/tray/needs-24-dark.png"),
        (NeedsYou, _, Dark) => png!("icons/tray/needs-32-dark.png"),
    }
}

/// The tray icon and what it remembers, kept by the app.
#[derive(Default)]
pub struct Tray {
    memory: std::sync::Mutex<Worn>,
}

#[derive(Default)]
struct Worn {
    take: TrayMemory,
    /// The desktop's light or dark style, as last heard. Kept rather than
    /// asked for: on Linux asking is a call to the desktop portal, and the
    /// tray changes on the frame the dictation key goes down.
    theme: Option<tauri::Theme>,
    picture: Option<(TrayState, Bar)>,
}

impl Tray {
    pub fn new(theme: Option<tauri::Theme>) -> Self {
        Tray {
            memory: std::sync::Mutex::new(Worn {
                theme,
                ..Worn::default()
            }),
        }
    }

    /// Put on the picture for `block`, if it changed.
    pub fn show(&self, app: &tauri::AppHandle, block: &Block) {
        use tauri::Manager;
        let model_ready = app
            .try_state::<std::sync::Arc<crate::dictation::Dictation>>()
            .is_some_and(|dictation| dictation.model_is_ready());
        let recording_meeting = app
            .try_state::<std::sync::Arc<crate::meetings::MeetingService>>()
            .is_some_and(|m| m.status().state == "recording");
        let (state, bar, tip) = {
            let mut memory = self
                .memory
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let state = memory
                .take
                .state_with_meeting(block, model_ready, recording_meeting);
            let bar = bar(memory.theme);
            if memory.picture == Some((state, bar)) {
                return;
            }
            let missing = memory.take.microphone_missing;
            let failed = memory.take.last_failed;
            let active_key = app
                .try_state::<std::sync::Arc<crate::adapters::hotkey::HotkeyStore>>()
                .map_or_else(crate::adapters::hotkey::Hotkey::default, |store| {
                    store.current()
                });
            let tip = app.try_state::<crate::l10n::Words>().map(|words| {
                let key = words.say(active_key.words(), &[]);
                words.line(
                    tooltip_for(state, model_ready, missing, failed),
                    &[("key", &key)],
                )
            });
            memory.picture = Some((state, bar));
            (state, bar, tip)
        };
        let main_app = app.clone();
        let _ = app.run_on_main_thread(move || {
            let Some(icon) = main_app.tray_by_id(ID) else {
                return;
            };
            let scale = main_app
                .primary_monitor()
                .ok()
                .flatten()
                .map_or(1.0, |monitor| monitor.scale_factor());
            let _ = icon.set_icon(Some(picture(state, picture_size(scale), bar)));
            let _ = icon.set_tooltip(tip);
        });
    }

    /// The desktop changed between light and dark, and the bar may have
    /// changed with it.
    pub fn follow_theme(&self, app: &tauri::AppHandle, theme: tauri::Theme) {
        self.memory
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .theme = Some(theme);
        refresh(app);
    }
}

/// The picture again, for a change that came from outside a take: the model
/// arriving, or going.
pub fn refresh(app: &tauri::AppHandle) {
    use tauri::Manager;
    let Some(tray) = app.try_state::<Tray>() else {
        return;
    };
    let block = app
        .try_state::<std::sync::Arc<crate::runner::Runner>>()
        .map_or(Block::Hidden, |runner| runner.block());
    tray.memory
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .picture = None;
    tray.show(app, &block);
}

/// The tray menu's items, kept so that their words can change with the
/// language or app state.
pub struct TrayMenu {
    pub status: tauri::menu::MenuItem<tauri::Wry>,
    pub copy_last: tauri::menu::MenuItem<tauri::Wry>,
    pub record_meeting: tauri::menu::MenuItem<tauri::Wry>,
    pub open: tauri::menu::MenuItem<tauri::Wry>,
    pub quit: tauri::menu::MenuItem<tauri::Wry>,
}

/// Say everything the tray says again, in the language chosen now: the menu
/// and the words under the pointer.
pub fn speak(app: &tauri::AppHandle) {
    use tauri::Manager;
    if let (Some(menu), Some(words)) = (
        app.try_state::<TrayMenu>(),
        app.try_state::<crate::l10n::Words>(),
    ) {
        let vl_active = app
            .try_state::<std::sync::Arc<crate::dictation::Dictation>>()
            .is_some_and(|d| {
                let s = crate::commands::current_voice_lock_status(&d);
                s.enabled && s.model_ready && s.profile_ready
            });
        let status_key = if vl_active {
            "tray.statusVoiceLock"
        } else {
            "tray.statusReady"
        };
        let meeting_recording = app
            .try_state::<std::sync::Arc<crate::meetings::MeetingService>>()
            .is_some_and(|m| m.status().state == "recording");
        let meeting_key = if meeting_recording {
            "meetings.stop"
        } else {
            "meetings.start"
        };
        let _ = menu.status.set_text(words.line(status_key, &[]));
        let _ = menu.copy_last.set_text(words.line("tray.copyLast", &[]));
        let _ = menu.record_meeting.set_text(words.line(meeting_key, &[]));
        let _ = menu.open.set_text(words.line("tray.open", &[]));
        let _ = menu.quit.set_text(words.line("tray.quit", &[]));
    }
    refresh(app);
}

/// The tray icon's id.
pub const ID: &str = "main";

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::hotkey::Hotkey;
    use crate::take::{KeyJob, Waiting};
    use std::time::Duration;

    fn take(mark: Mark) -> Block {
        Block::take(mark, Duration::from_secs(2))
    }

    fn waiting(copied: bool) -> Block {
        Block::Waiting {
            waiting: Waiting {
                words: "Ship it Friday.".into(),
                copied,
                job: KeyJob::Paste,
                kept_nowhere_else: false,
                from: None,
            },
            key: Hotkey::RightControl,
            key_down: false,
        }
    }

    fn ending(ending: Ending) -> Block {
        Block::Ending { ending }
    }

    fn state(block: &Block) -> TrayState {
        TrayMemory::default().state(block, true)
    }

    /// Red only while the microphone captures; each state has a distinct shape.
    #[test]
    fn the_tray_follows_the_take() {
        assert_eq!(state(&Block::Hidden), TrayState::Ready);
        assert_eq!(state(&take(Mark::Starting)), TrayState::TurningOn);
        assert_eq!(state(&take(Mark::Recording)), TrayState::Listening);
        assert_eq!(state(&take(Mark::HandsFree)), TrayState::Listening);
        assert_eq!(state(&take(Mark::Working)), TrayState::Writing);
        assert_eq!(
            TrayMemory::default().state_with_meeting(&Block::Hidden, true, true),
            TrayState::Recording
        );
    }

    /// The red must never lie about the microphone: turning on uses the neutral
    /// ring mark, and after release there is half a second with no colour.
    #[test]
    fn no_colour_before_the_microphone_is_live_or_just_after_it_closes() {
        assert_eq!(state(&take(Mark::Starting)), TrayState::TurningOn);
        assert_eq!(state(&take(Mark::Closed)), TrayState::Ready);
    }

    /// Done goes back to ready: the cursor, or the block, already said it.
    #[test]
    fn done_goes_back_to_ready() {
        for done in [Ending::Pasted, Ending::Copied, Ending::Kept] {
            assert_eq!(state(&ending(done)), TrayState::Ready, "{done:?}");
        }
    }

    #[test]
    fn words_that_wait_need_the_person() {
        assert_eq!(state(&waiting(false)), TrayState::NeedsYou);
        assert_eq!(state(&waiting(true)), TrayState::NeedsYou);
    }

    #[test]
    fn no_model_needs_the_person_until_it_is_there() {
        let mut tray = TrayMemory::default();
        assert_eq!(tray.state(&Block::Hidden, false), TrayState::NeedsYou);
        assert_eq!(tray.state(&Block::Hidden, true), TrayState::Ready);
    }

    #[test]
    fn a_failed_dictation_puts_the_tray_in_needs_you_until_the_next_take() {
        let mut tray = TrayMemory::default();
        assert_eq!(
            tray.state(&ending(Ending::Failed), true),
            TrayState::NeedsYou
        );
        assert_eq!(tray.state(&Block::Hidden, true), TrayState::NeedsYou);
        assert_eq!(
            tooltip_for(TrayState::NeedsYou, true, false, true),
            "tray.failed"
        );
        assert_eq!(
            tray.state(&take(Mark::Recording), true),
            TrayState::Listening
        );
        assert_eq!(tray.state(&Block::Hidden, true), TrayState::Ready);
    }

    /// A microphone that gave nothing stays the thing to fix once the block
    /// has gone, and the next take that records clears it.
    #[test]
    fn a_missing_microphone_stays_until_a_take_records() {
        let mut tray = TrayMemory::default();
        assert_eq!(
            tray.state(&ending(Ending::NoMicrophone), true),
            TrayState::NeedsYou
        );
        assert_eq!(tray.state(&Block::Hidden, true), TrayState::NeedsYou);
        assert_eq!(tray.state(&take(Mark::Starting), true), TrayState::NeedsYou);
        assert_eq!(
            tray.state(&take(Mark::Recording), true),
            TrayState::Listening
        );
        assert_eq!(tray.state(&Block::Hidden, true), TrayState::Ready);
    }

    /// GNOME's top bar, and Ubuntu's, stays dark when the style is light; a
    /// Plasma panel follows the style.
    #[test]
    fn only_a_panel_that_follows_the_style_gets_light_pictures() {
        use tauri::Theme::{Dark, Light};
        assert_eq!(linux_bar(Some("GNOME"), Some(Light)), Bar::Dark);
        assert_eq!(linux_bar(Some("ubuntu:GNOME"), Some(Light)), Bar::Dark);
        assert_eq!(linux_bar(Some("X-Cinnamon"), Some(Light)), Bar::Dark);
        assert_eq!(linux_bar(None, Some(Light)), Bar::Dark);
        assert_eq!(linux_bar(Some("KDE"), Some(Light)), Bar::Light);
        assert_eq!(linux_bar(Some("kde"), Some(Light)), Bar::Light);
        assert_eq!(linux_bar(Some("KDE"), Some(Dark)), Bar::Dark);
        assert_eq!(linux_bar(Some("KDE"), None), Bar::Dark);
    }

    #[test]
    fn an_xfce_panel_follows_the_desktop_style() {
        use tauri::Theme::{Dark, Light};
        assert_eq!(linux_bar(Some("XFCE"), Some(Light)), Bar::Light);
        assert_eq!(linux_bar(Some("XFCE"), Some(Dark)), Bar::Dark);
    }

    /// The words under the pointer, as the tray would say them in `code`.
    fn tip(code: &str, state: TrayState, model_ready: bool, microphone_missing: bool) -> String {
        let language = crate::l10n::named(code).unwrap();
        let key = crate::l10n::say(language, Hotkey::default().words(), &[]);
        let id = tooltip(state, model_ready, microphone_missing);
        crate::l10n::line(language, id, &[("key", &key)])
    }

    /// The words under the pointer name what needs the person.
    #[test]
    fn the_tooltip_says_what_needs_you() {
        assert_eq!(
            tip("en", TrayState::NeedsYou, false, false),
            "Ramble: no speech model"
        );
        assert_eq!(
            tip("en", TrayState::NeedsYou, true, true),
            "Ramble: no microphone"
        );
        assert_eq!(
            tip("en", TrayState::NeedsYou, true, false),
            "Ramble: couldn’t paste the text"
        );
    }

    /// The tray speaks the chosen language, and names the key in it.
    #[test]
    fn the_tooltip_follows_the_language() {
        assert_eq!(
            tip("en", TrayState::Ready, true, false),
            "Ramble: hold right Ctrl to dictate"
        );
        assert_eq!(
            tip("ru", TrayState::Ready, true, false),
            "Ramble: удерживайте правый Ctrl, чтобы диктовать"
        );
        assert_eq!(
            tip("ru", TrayState::Listening, true, false),
            "Ramble: слушает"
        );
        assert_eq!(
            tip("ru", TrayState::NeedsYou, false, false),
            "Ramble: нет речевой модели"
        );
        // Every state has its words, with nothing left to fill in.
        for state in [
            TrayState::Ready,
            TrayState::TurningOn,
            TrayState::Listening,
            TrayState::Recording,
            TrayState::Writing,
            TrayState::NeedsYou,
        ] {
            for (model_ready, microphone_missing) in [(true, false), (false, false), (true, true)] {
                let said = tip("en", state, model_ready, microphone_missing);
                assert!(said.starts_with("Ramble: "), "{said}");
                assert!(!said.contains('{'), "{said}");
            }
        }
    }

    /// 16 pixels at 100 %, and the drawn size that fits each common scale.
    /// Past the largest drawing, the largest is used.
    #[test]
    fn the_picture_is_drawn_for_the_tray_scale() {
        assert_eq!(picture_size(1.0), 16);
        assert_eq!(picture_size(1.25), 20);
        assert_eq!(picture_size(1.5), 24);
        assert_eq!(picture_size(1.75), 32);
        assert_eq!(picture_size(2.0), 32);
        assert_eq!(picture_size(3.0), 32);
        assert_eq!(picture_size(0.0), 16);
        assert_eq!(picture_size(f64::NAN), 16);
    }
}
