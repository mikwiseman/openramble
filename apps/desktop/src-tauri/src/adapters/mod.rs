//! Everything that touches a specific operating system.
//!
//! Each module keeps its platform code at the edge and its decisions in a plain
//! type that can be tested without the platform present.

pub mod block_window;
pub mod capture;
pub mod download;
// The decision is pure, so it is tested on every system.
#[cfg(any(windows, test))]
mod held_keys;
pub mod hotkey;
pub mod inject;
#[cfg(target_os = "linux")]
pub mod linux_keyboard;
#[cfg(target_os = "linux")]
pub mod linux_portal;
#[cfg(target_os = "linux")]
pub mod linux_tray;
#[cfg(target_os = "linux")]
#[allow(unsafe_code)]
pub mod linux_x11;
pub mod media;
pub(crate) mod memory;
pub mod microphone;
pub mod nearby;
pub mod noise;
pub mod player;
pub mod volume;
#[cfg(windows)]
#[allow(unsafe_code)]
pub mod windows_keyboard;
#[cfg(windows)]
#[allow(unsafe_code)]
pub mod windows_paste;

// Compiled everywhere, not just on Linux. The decisions in it are pure and the
// tests are the point — gating the module would mean the table that decides
// whether a person can dictate at all is only ever checked on one runner. That
// is the mistake the Windows clipboard code already made once.
pub mod linux_session;
