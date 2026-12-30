//! What this Linux session will and will not let a dictation tool do.
//!
//! X11 lets any program watch the keyboard and type into any window. Wayland,
//! deliberately, does not — and that is not a bug to work around but a security
//! decision. What a dictation tool can do there depends on the compositor, the
//! portals installed, and what the person has allowed there: see `linux_portal`.
//!
//! The rule this module exists to enforce: **whatever cannot work is said, not
//! silently skipped**. A dictation tool that quietly does nothing is worse than
//! one that admits it cannot type into this window, because the person cannot
//! tell the difference between "broken" and "I did not hold the key properly"
//! and will keep trying.

use std::sync::OnceLock;

/// Which display server this session is running.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplayServer {
    X11,
    Wayland,
    /// Neither could be determined — a bare TTY, or a session that reports
    /// nothing useful.
    Unknown,
}

/// How the finished text can be delivered on this session, best to worst.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InjectionTier {
    /// Synthesize the paste directly. What X11 allows and what everything else
    /// is an approximation of.
    Direct,
    /// A keyboard that the desktop lends, once the person has allowed it.
    Portal,
    /// Nothing can type for us. The text goes to the clipboard and the person
    /// pastes it themselves.
    ///
    /// Still useful — the words are recognized and one keystroke away — but it
    /// must be stated, or it looks like the dictation failed.
    ClipboardOnly,
}

impl InjectionTier {
    /// Can we put the text in place ourselves?
    pub fn types_for_you(self) -> bool {
        self != InjectionTier::ClipboardOnly
    }
}

/// How the dictation key can be watched.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HotkeyCapability {
    /// Press and release are both visible, so hold-to-talk works.
    HoldToTalk,
    /// The desktop tells about keys that the person chose in a window of its own.
    Portal,
    /// Only activation is visible, so dictation must be started and stopped by
    /// two separate presses.
    ///
    /// The GlobalShortcuts portal reports Activated and Deactivated, but some
    /// compositors deliver only the first. Hold-to-talk silently becomes
    /// "recording forever" there, so it is turned into a toggle on purpose.
    ToggleOnly,
    /// The keyboard cannot be watched at all.
    Unavailable,
}

/// What this session supports, decided once at startup.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionCapabilities {
    pub display_server: DisplayServer,
    pub injection: InjectionTier,
    pub hotkey: HotkeyCapability,
}

/// What the person has allowed where the desktop asks them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Allowed {
    pub keys: bool,
    pub typing: bool,
}

impl SessionCapabilities {
    /// Everything a person should be told: plain sentences, each named by
    /// its id in the language tables.
    ///
    /// Empty when the session can do everything.
    pub fn notices(&self, allowed: Allowed) -> Vec<&'static str> {
        match self.hotkey {
            HotkeyCapability::Unavailable => return vec!["notice.noKey"],
            // The same press of a button asks about the typing as well.
            HotkeyCapability::Portal if !allowed.keys => return vec!["notice.askKeys"],
            _ => {}
        }

        let mut notices = Vec::new();
        match self.injection {
            InjectionTier::Portal if !allowed.typing => notices.push("notice.askTyping"),
            InjectionTier::ClipboardOnly => notices.push("notice.clipboardOnly"),
            _ => {}
        }
        if self.hotkey == HotkeyCapability::ToggleOnly {
            notices.push("notice.toggleOnly");
        }
        notices
    }
}

/// Read the session type from the environment.
///
/// `XDG_SESSION_TYPE` is the stated answer; `WAYLAND_DISPLAY` is the one that is
/// actually true, because a session can be launched under Wayland while the
/// variable still says x11. When they disagree, believe the socket.
pub fn detect_display_server(
    wayland_display: Option<&str>,
    xdg_session_type: Option<&str>,
    x11_display: Option<&str>,
) -> DisplayServer {
    if wayland_display.is_some_and(|value| !value.is_empty()) {
        return DisplayServer::Wayland;
    }
    match xdg_session_type.map(str::trim) {
        Some("wayland") => DisplayServer::Wayland,
        Some("x11") => DisplayServer::X11,
        _ if x11_display.is_some_and(|value| !value.is_empty()) => DisplayServer::X11,
        _ => DisplayServer::Unknown,
    }
}

/// Which injection tier this session gets, where the portal lends a keyboard or
/// does not.
///
/// Pure, so the whole decision table is testable without a desktop attached.
pub fn choose_injection(display_server: DisplayServer, has_portal: bool) -> InjectionTier {
    match display_server {
        // X11 and an unknown session both allow direct synthesis; on an unknown
        // session that is a guess, but a wrong guess degrades to "nothing was
        // typed", which the person can see, rather than to a silent misbehaviour.
        DisplayServer::X11 | DisplayServer::Unknown => InjectionTier::Direct,
        DisplayServer::Wayland if has_portal => InjectionTier::Portal,
        DisplayServer::Wayland => InjectionTier::ClipboardOnly,
    }
}

fn choose_hotkey(display_server: DisplayServer, has_portal: bool) -> HotkeyCapability {
    match display_server {
        DisplayServer::X11 | DisplayServer::Unknown => HotkeyCapability::HoldToTalk,
        // XWayland cannot see keys in native Wayland apps.
        DisplayServer::Wayland if has_portal => HotkeyCapability::Portal,
        DisplayServer::Wayland => HotkeyCapability::Unavailable,
    }
}

/// The display server that this program was started under.
pub fn display_server() -> DisplayServer {
    let env = |name: &str| std::env::var(name).ok();
    detect_display_server(
        env("WAYLAND_DISPLAY").as_deref(),
        env("XDG_SESSION_TYPE").as_deref(),
        env("DISPLAY").as_deref(),
    )
}

/// Look at the running system and decide, once.
pub fn detect() -> &'static SessionCapabilities {
    static SESSION: OnceLock<SessionCapabilities> = OnceLock::new();
    SESSION.get_or_init(|| {
        let display_server = display_server();
        let (keys, typing) = match display_server {
            #[cfg(target_os = "linux")]
            DisplayServer::Wayland => super::linux_portal::offered(),
            _ => (false, false),
        };
        SessionCapabilities {
            display_server,
            injection: choose_injection(display_server, typing),
            hotkey: choose_hotkey(display_server, keys),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALL: Allowed = Allowed {
        keys: true,
        typing: true,
    };

    /// What the session tells the person, as the English table says it.
    fn said(session: &SessionCapabilities, allowed: Allowed) -> Vec<String> {
        let english = crate::l10n::named("en").unwrap();
        session
            .notices(allowed)
            .into_iter()
            .map(|id| {
                let sentence = crate::l10n::say(english, id, &[]);
                assert_ne!(sentence, id, "no sentence for {id}");
                sentence
            })
            .collect()
    }

    #[test]
    fn the_wayland_socket_outranks_what_the_session_claims() {
        // A session can be launched under Wayland while the variable still says
        // x11. The socket is the one that is actually true.
        assert_eq!(
            detect_display_server(Some("wayland-0"), Some("x11"), Some(":0")),
            DisplayServer::Wayland
        );
        assert_eq!(
            detect_display_server(None, Some("x11"), Some(":0")),
            DisplayServer::X11
        );
        assert_eq!(
            detect_display_server(None, None, Some(":0")),
            DisplayServer::X11
        );
        assert_eq!(
            detect_display_server(None, None, None),
            DisplayServer::Unknown
        );
        // An empty variable is not a session.
        assert_eq!(
            detect_display_server(Some(""), None, None),
            DisplayServer::Unknown
        );
    }

    /// The whole table: what a session can do, with a portal and without one.
    #[test]
    fn a_wayland_session_does_what_its_portal_offers() {
        use DisplayServer::{Unknown, Wayland, X11};
        for (server, has_portal, injection, hotkey) in [
            (
                X11,
                true,
                InjectionTier::Direct,
                HotkeyCapability::HoldToTalk,
            ),
            (
                Unknown,
                false,
                InjectionTier::Direct,
                HotkeyCapability::HoldToTalk,
            ),
            (
                Wayland,
                true,
                InjectionTier::Portal,
                HotkeyCapability::Portal,
            ),
            (
                Wayland,
                false,
                InjectionTier::ClipboardOnly,
                HotkeyCapability::Unavailable,
            ),
        ] {
            assert_eq!(choose_injection(server, has_portal), injection);
            assert_eq!(choose_hotkey(server, has_portal), hotkey);
        }
    }

    fn wayland(injection: InjectionTier, hotkey: HotkeyCapability) -> SessionCapabilities {
        SessionCapabilities {
            display_server: DisplayServer::Wayland,
            injection,
            hotkey,
        }
    }

    /// One question at a time, and none that was answered.
    #[test]
    fn what_the_person_has_not_allowed_yet_is_asked_for() {
        let session = wayland(InjectionTier::Portal, HotkeyCapability::Portal);
        let allowed = |keys, typing| session.notices(Allowed { keys, typing });
        assert_eq!(allowed(false, false), ["notice.askKeys"]);
        assert_eq!(allowed(false, true), ["notice.askKeys"]);
        assert_eq!(allowed(true, false), ["notice.askTyping"]);
        assert!(allowed(true, true).is_empty());
    }

    /// The point of the whole module: a degraded session says so, and what to
    /// do about it.
    #[test]
    fn a_degraded_session_explains_itself() {
        let limited = wayland(InjectionTier::ClipboardOnly, HotkeyCapability::Portal);
        let notices = said(&limited, ALL);
        assert_eq!(notices.len(), 1);
        assert!(notices[0].contains("Ctrl+V"), "{}", notices[0]);

        let keyless = wayland(InjectionTier::Portal, HotkeyCapability::Unavailable);
        let notices = said(&keyless, ALL);
        assert_eq!(notices.len(), 1);
        assert!(notices[0].contains("Wayland") && notices[0].contains("X11"));

        let toggle = wayland(InjectionTier::Direct, HotkeyCapability::ToggleOnly);
        let notices = said(&toggle, ALL);
        assert_eq!(notices.len(), 1);
        assert!(notices[0].contains("again to stop"), "{}", notices[0]);
    }

    #[test]
    fn a_capable_session_says_nothing_at_all() {
        // A message that appears when nothing is wrong stops being read.
        let full = SessionCapabilities {
            display_server: DisplayServer::X11,
            injection: InjectionTier::Direct,
            hotkey: HotkeyCapability::HoldToTalk,
        };
        assert!(full
            .notices(Allowed {
                keys: false,
                typing: false
            })
            .is_empty());
    }

    #[test]
    fn only_the_clipboard_leaves_the_paste_to_the_person() {
        assert!(InjectionTier::Direct.types_for_you());
        assert!(InjectionTier::Portal.types_for_you());
        assert!(!InjectionTier::ClipboardOnly.types_for_you());
    }
}
