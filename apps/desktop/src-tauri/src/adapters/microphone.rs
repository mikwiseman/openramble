//! Can the app hear? Asked by the first run, at the moment it needs the
//! microphone, and never at launch.
//!
//! Windows asks a desktop app nothing: its privacy switches are on or off,
//! and an app that is off simply hears nothing. Linux has no such switch,
//! only a device that is there or is not. So the answer is read, not asked,
//! and the decision is a plain function the tests can hold.

use serde::Serialize;

/// What the first run's microphone step shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Microphone {
    Ready,
    /// Windows' privacy settings keep desktop apps off the microphone.
    Off,
    /// No input device this app can open.
    Missing,
}

/// Every switch Windows keeps for the microphone, as the registry writes
/// it: "Allow", "Deny", or nothing when nobody has touched it.
///
/// Three switches gate a desktop app: the computer's own (set by an
/// administrator), the person's "let apps use the microphone", and the
/// person's "let desktop apps use the microphone". Any one at "Deny" is off.
pub fn allowed(switches: &[Option<&str>]) -> bool {
    !switches.contains(&Some("Deny"))
}

/// The answer: a switch that is off outranks a missing device, because it
/// is the one the person can turn on from here.
pub fn decide(allowed: bool, has_device: bool) -> Microphone {
    if !allowed {
        Microphone::Off
    } else if has_device {
        Microphone::Ready
    } else {
        Microphone::Missing
    }
}

/// Look at this computer.
pub fn check() -> Microphone {
    decide(switches_allow(), has_device())
}

/// Name of the default input device, when available.
pub fn default_name() -> Option<String> {
    use cpal::traits::{DeviceTrait, HostTrait};
    cpal::default_host()
        .default_input_device()
        .and_then(|device| device.description().ok().map(|d| d.name().to_string()))
        .map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
}

/// Stable identifier of the default input device, matching [`crate::adapters::capture::Capture`].
pub fn default_device_uid() -> Option<String> {
    use cpal::traits::{DeviceTrait, HostTrait};
    let device = cpal::default_host().default_input_device()?;
    device
        .id()
        .ok()
        .map(|id| id.to_string())
        .or_else(|| device.description().ok().map(|d| d.name().to_string()))
}

#[cfg(windows)]
fn switches_allow() -> bool {
    use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    use winreg::RegKey;
    const STORE: &str = r"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
    let read = |root, path: &str| -> Option<String> {
        RegKey::predef(root)
            .open_subkey(path)
            .and_then(|key| key.get_value::<String, _>("Value"))
            .ok()
    };
    let machine = read(HKEY_LOCAL_MACHINE, STORE);
    let apps = read(HKEY_CURRENT_USER, STORE);
    let desktop_apps = read(HKEY_CURRENT_USER, &format!(r"{STORE}\NonPackaged"));
    allowed(&[machine.as_deref(), apps.as_deref(), desktop_apps.as_deref()])
}

#[cfg(not(windows))]
fn switches_allow() -> bool {
    true
}

fn has_device() -> bool {
    use cpal::traits::{DeviceTrait, HostTrait};
    let Some(device) = cpal::default_host().default_input_device() else {
        return false;
    };
    // Windows names a default input only when one exists. ALSA always names
    // "default", so on Linux the device has to be opened far enough to say
    // what it records; that is a moment, and nothing is recorded.
    cfg!(windows) || device.default_input_config().is_ok()
}

/// Open the page of Windows Settings where the microphone switches are.
/// Elsewhere there is no such page, so nothing is opened.
pub fn open_settings() -> Result<(), String> {
    #[cfg(windows)]
    {
        tauri_plugin_opener::open_url("ms-settings:privacy-microphone", None::<&str>)
            .map_err(|error| error.to_string())
    }
    #[cfg(not(windows))]
    {
        Err("this system has no microphone settings page".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn any_switch_at_deny_turns_the_microphone_off() {
        assert!(allowed(&[None, None, None]));
        assert!(allowed(&[Some("Allow"), Some("Allow"), Some("Allow")]));
        assert!(!allowed(&[Some("Allow"), Some("Allow"), Some("Deny")]));
        assert!(!allowed(&[Some("Deny"), None, None]));
        // Something Windows might write one day is not a refusal.
        assert!(allowed(&[Some("Prompt"), None, None]));
    }

    /// The switch is the person's to turn on from here, so it is asked first.
    #[test]
    fn a_switch_that_is_off_comes_before_a_missing_device() {
        assert_eq!(decide(false, false), Microphone::Off);
        assert_eq!(decide(false, true), Microphone::Off);
        assert_eq!(decide(true, false), Microphone::Missing);
        assert_eq!(decide(true, true), Microphone::Ready);
    }

    #[test]
    fn the_page_reads_the_answer_as_a_word() {
        assert_eq!(
            serde_json::to_value(Microphone::Off).unwrap(),
            serde_json::json!("off")
        );
        assert_eq!(
            serde_json::to_value(Microphone::Missing).unwrap(),
            serde_json::json!("missing")
        );
        assert_eq!(
            serde_json::to_value(Microphone::Ready).unwrap(),
            serde_json::json!("ready")
        );
    }
}
