//! The tray picture.
//!
//! One picture per state, never animated: the mark at rest, and the family's
//! sign while the app listens, writes, or needs the person. Done goes back to
//! ready. Which picture shows is decided here, in plain types, and the tray
//! only wears it.

use crate::take::{Block, Ending, Mark};

/// What the tray says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrayState {
    Ready,
    Listening,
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
}

impl TrayMemory {
    /// The tray's state while the block shows `block`.
    pub fn state(&mut self, block: &Block, model_ready: bool) -> TrayState {
        match block {
            Block::Take {
                mark: Mark::Recording,
                ..
            } => self.microphone_missing = false,
            Block::Ending {
                ending: Ending::NoMicrophone,
            } => self.microphone_missing = true,
            _ => {}
        }
        match block {
            Block::Take {
                mark: Mark::Recording,
                ..
            } => TrayState::Listening,
            Block::Take {
                mark: Mark::Working,
                ..
            } => TrayState::Writing,
            Block::Waiting { .. } => TrayState::NeedsYou,
            _ if self.microphone_missing || !model_ready => TrayState::NeedsYou,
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
/// Windows says whether its taskbar is light. Linux has no common answer
/// across desktops, so it gets the light bar's ink.
pub fn bar() -> Bar {
    #[cfg(windows)]
    {
        use winreg::enums::HKEY_CURRENT_USER;
        let light = winreg::RegKey::predef(HKEY_CURRENT_USER)
            .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
            .and_then(|key| key.get_value::<u32, _>("SystemUsesLightTheme"));
        // Missing means a Windows older than the setting: its taskbar is dark.
        if light.unwrap_or(0) == 0 {
            return Bar::Dark;
        }
    }
    Bar::Light
}

/// What the tray says when pointed at.
pub fn tooltip(state: TrayState, key: &str, model_ready: bool) -> String {
    match state {
        TrayState::Listening => "OpenRamble: listening".into(),
        TrayState::Writing => "OpenRamble: writing".into(),
        TrayState::NeedsYou if !model_ready => "OpenRamble: the model is not installed".into(),
        TrayState::NeedsYou => "OpenRamble: needs you".into(),
        TrayState::Ready => format!("OpenRamble: hold {key} to dictate"),
    }
}

/// The picture for `state`, drawn `size` pixels square for `bar`.
pub fn picture(state: TrayState, size: u32, bar: Bar) -> tauri::image::Image<'static> {
    use tauri::include_image as png;
    use Bar::{Dark, Light};
    use TrayState::{Listening, NeedsYou, Ready, Writing};
    match (state, size, bar) {
        (Ready, 16, Light) => png!("icons/tray/ready-16-light.png"),
        (Ready, 20, Light) => png!("icons/tray/ready-20-light.png"),
        (Ready, 24, Light) => png!("icons/tray/ready-24-light.png"),
        (Ready, _, Light) => png!("icons/tray/ready-32-light.png"),
        (Ready, 16, Dark) => png!("icons/tray/ready-16-dark.png"),
        (Ready, 20, Dark) => png!("icons/tray/ready-20-dark.png"),
        (Ready, 24, Dark) => png!("icons/tray/ready-24-dark.png"),
        (Ready, _, Dark) => png!("icons/tray/ready-32-dark.png"),
        (Listening, 16, Light) => png!("icons/tray/listening-16-light.png"),
        (Listening, 20, Light) => png!("icons/tray/listening-20-light.png"),
        (Listening, 24, Light) => png!("icons/tray/listening-24-light.png"),
        (Listening, _, Light) => png!("icons/tray/listening-32-light.png"),
        (Listening, 16, Dark) => png!("icons/tray/listening-16-dark.png"),
        (Listening, 20, Dark) => png!("icons/tray/listening-20-dark.png"),
        (Listening, 24, Dark) => png!("icons/tray/listening-24-dark.png"),
        (Listening, _, Dark) => png!("icons/tray/listening-32-dark.png"),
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
    memory: std::sync::Mutex<(TrayMemory, Option<TrayState>)>,
}

impl Tray {
    /// Put on the picture for `block`, if it changed.
    pub fn show(&self, app: &tauri::AppHandle, block: &Block) {
        use tauri::Manager;
        let model_ready = app
            .try_state::<std::sync::Arc<crate::dictation::Dictation>>()
            .is_some_and(|dictation| dictation.model_is_ready());
        let mut memory = self
            .memory
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let state = memory.0.state(block, model_ready);
        if memory.1 == Some(state) {
            return;
        }
        let Some(icon) = app.tray_by_id(ID) else {
            return;
        };
        let scale = app
            .primary_monitor()
            .ok()
            .flatten()
            .map_or(1.0, |monitor| monitor.scale_factor());
        let _ = icon.set_icon(Some(picture(state, picture_size(scale), bar())));
        let key = crate::adapters::hotkey::Hotkey::default().title();
        let _ = icon.set_tooltip(Some(tooltip(state, key, model_ready)));
        memory.1 = Some(state);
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
        .1 = None;
    tray.show(app, &block);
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

    /// Red only while the microphone captures; blue only on a long wait.
    #[test]
    fn the_tray_follows_the_take() {
        assert_eq!(state(&Block::Hidden), TrayState::Ready);
        assert_eq!(state(&take(Mark::Recording)), TrayState::Listening);
        assert_eq!(state(&take(Mark::Working)), TrayState::Writing);
    }

    /// The red must never lie about the microphone, and after release there
    /// is half a second with no colour.
    #[test]
    fn no_colour_before_the_microphone_is_live_or_just_after_it_closes() {
        assert_eq!(state(&take(Mark::Starting)), TrayState::Ready);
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
