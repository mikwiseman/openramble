//! Turns the computer's own sound down while the person dictates, and gives it
//! back afterwards.
//!
//! What the loudspeakers play reaches the microphone. A browser, a game or a
//! film cannot be paused from here, but all of them play through one volume.
//! `ramble_core::quieter` decides when and how far, this file asks and sets.
//!
//! The volume that was found is on disk from before the sound goes down until it
//! is back, so a crash leaves nobody with a quiet computer. A volume that the
//! person moved meanwhile is theirs and stays.
//!
//! All of it runs on the thread of `media.rs`, never on the dictation key's path.

use std::path::PathBuf;
use std::sync::Arc;

use ramble_core::quieter::{volume_during, PlayingSound};
use serde::{Deserialize, Serialize};

/// Whether this computer lets the app turn its sound down: Windows, and Linux
/// with `pactl` installed. The switch is not offered anywhere else.
pub fn can_turn_down() -> bool {
    cfg!(windows) || (cfg!(target_os = "linux") && super::media::has_program("pactl"))
}

/// Volumes in the device's own numbers, one for each channel it sets apart.
type Volume = Vec<f64>;

/// The output that plays now, as a dictation starts.
pub struct Output {
    pub device: String,
    pub sound: PlayingSound,
    pub volume: Volume,
}

/// Platform edge for the volume of the computer's sound.
pub trait VolumeBackend: Send + Sync {
    /// The output that plays now, or `None` where there is none or its volume
    /// cannot be set.
    fn output(&self) -> Option<Output>;
    /// `volume` made softer by so many decibels.
    fn softer(&self, volume: &[f64], decibels: f64) -> Volume;
    fn volume(&self, device: &str) -> Option<Volume>;
    fn set_volume(&self, device: &str, volume: &[f64]);
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct TurnedDown {
    device: String,
    before: Volume,
    during: Volume,
}

impl TurnedDown {
    /// Whether the volume is still where Ramble put it.
    fn is_untouched(&self, now: &[f64]) -> bool {
        now.len() == self.during.len()
            && std::iter::zip(now, &self.during).all(|(now, during)| (now - during).abs() < 0.005)
    }
}

/// The volume while a dictation runs. One of it is there, on one thread.
pub struct QuieterSound {
    backend: Arc<dyn VolumeBackend>,
    /// Where the volume that was found is kept until the sound is back.
    note: PathBuf,
    held: Option<TurnedDown>,
}

impl QuieterSound {
    /// Takes over what a run that ended in the middle of a dictation left.
    pub fn open(backend: Arc<dyn VolumeBackend>, note: PathBuf) -> Self {
        let held = std::fs::read(&note)
            .ok()
            .and_then(|note| serde_json::from_slice(&note).ok());
        Self {
            backend,
            note,
            held,
        }
    }

    /// Whether the sound is down, or was when the last run ended.
    pub fn is_down(&self) -> bool {
        self.held.is_some()
    }

    pub fn turn_down(&mut self) {
        self.give_back();
        // The device of the last time is gone. It is asked again next time.
        if self.held.is_some() {
            return;
        }
        let Some(output) = self.backend.output() else {
            return;
        };
        let Some(quieter) = volume_during(&output.sound) else {
            return;
        };
        let during = self
            .backend
            .softer(&output.volume, output.sound.volume - quieter);
        let mut held = TurnedDown {
            device: output.device,
            before: output.volume,
            during,
        };
        // Without a note there would be no way back after a crash.
        if !self.write(&held) {
            return;
        }
        self.backend.set_volume(&held.device, &held.during);
        // A device may take the nearest step it has.
        if let Some(took) = self.backend.volume(&held.device) {
            if took != held.during {
                held.during = took;
                self.write(&held);
            }
        }
        self.held = Some(held);
    }

    pub fn give_back(&mut self) {
        let Some(held) = &self.held else { return };
        let Some(now) = self.backend.volume(&held.device) else {
            return;
        };
        if held.is_untouched(&now) {
            self.backend.set_volume(&held.device, &held.before);
        }
        self.held = None;
        let _ = std::fs::remove_file(&self.note);
    }

    fn write(&self, held: &TurnedDown) -> bool {
        serde_json::to_vec(held).is_ok_and(|note| std::fs::write(&self.note, note).is_ok())
    }
}

/// The real volume: `IAudioEndpointVolume` on Windows, `pactl` on Linux.
pub struct SystemVolume;

#[cfg(target_os = "linux")]
impl VolumeBackend for SystemVolume {
    fn output(&self) -> Option<Output> {
        let info = pulse::ask(&["info"])?;
        let sinks = pulse::ask(&["list", "sinks"])?;
        let playing = pulse::ask(&["list", "sink-inputs"])?;
        let listening = pulse::ask(&["list", "source-outputs"])?;
        let clients = pulse::ask(&["list", "clients"])?;
        pulse::output(
            &info,
            &sinks,
            &playing,
            &listening,
            &clients,
            std::process::id(),
        )
    }

    fn softer(&self, volume: &[f64], decibels: f64) -> Volume {
        pulse::softer(volume, decibels)
    }

    fn volume(&self, device: &str) -> Option<Volume> {
        pulse::volume(pulse::sink(&pulse::ask(&["list", "sinks"])?, device)?)
    }

    fn set_volume(&self, device: &str, volume: &[f64]) {
        let steps = pulse::steps(volume);
        let mut command = std::process::Command::new("pactl");
        command.args(["set-sink-volume", device]).args(&steps);
        let _ = super::media::run_within(&mut command, super::media::PATIENCE);
    }
}

/// What `pactl --format=json` says. PipeWire answers it as PulseAudio does.
#[cfg(any(target_os = "linux", test))]
mod pulse {
    use super::{Output, PlayingSound, Volume};
    use serde_json::Value;

    /// The volume that is 100 %.
    const NORMAL: f64 = 65_536.0;
    /// PulseAudio goes down to nothing. Below this nobody hears anything.
    const SOFTEST: f64 = -60.0;

    #[cfg(target_os = "linux")]
    pub fn ask(question: &[&str]) -> Option<Value> {
        let mut command = std::process::Command::new("pactl");
        command.arg("--format=json").args(question);
        let answer =
            crate::adapters::media::run_within(&mut command, crate::adapters::media::PATIENCE)?;
        serde_json::from_slice(&answer.stdout).ok()
    }

    pub fn sink<'a>(sinks: &'a Value, name: &str) -> Option<&'a Value> {
        sinks.as_array()?.iter().find(|sink| sink["name"] == name)
    }

    /// The share of every channel, in the order that `set-sink-volume` takes them.
    pub fn volume(sink: &Value) -> Option<Volume> {
        let channels: Option<Volume> = sink["channel_map"]
            .as_str()?
            .split(',')
            .map(|channel| Some(sink["volume"][channel]["value"].as_f64()? / NORMAL))
            .collect();
        channels.filter(|channels| !channels.is_empty())
    }

    pub fn steps(volume: &[f64]) -> Vec<String> {
        let step = |share: &f64| format!("{:.0}", share * NORMAL);
        volume.iter().map(step).collect()
    }

    /// Its scale is cubic: 60 decibels for every factor of ten.
    pub fn softer(volume: &[f64], decibels: f64) -> Volume {
        let factor = 10f64.powf(-decibels / 60.0);
        volume.iter().map(|share| share * factor).collect()
    }

    pub fn output(
        info: &Value,
        sinks: &Value,
        playing: &Value,
        listening: &Value,
        clients: &Value,
        own: u32,
    ) -> Option<Output> {
        let device = info["default_sink_name"].as_str()?;
        let sink = sink(sinks, device)?;
        let volume = volume(sink)?;
        let loudest = volume.iter().copied().fold(0.0, f64::max);
        let is_ours = |stream: &Value| process(stream, clients) == Some(own);
        let runs = |stream: &&Value| stream["corked"] == false && !is_ours(stream);
        Some(Output {
            device: device.into(),
            sound: PlayingSound {
                is_aloud: is_aloud(sink),
                is_playing: sink["mute"] == false
                    && playing
                        .as_array()?
                        .iter()
                        .filter(runs)
                        .any(|stream| stream["sink"] == sink["index"] && stream["mute"] == false),
                is_in_call: listening.as_array()?.iter().any(|stream| runs(&stream)),
                volume: 60.0 * loudest.log10(),
                softest: SOFTEST,
            },
            volume,
        })
    }

    /// Which process a stream belongs to. PipeWire's own streams say it only at
    /// their client.
    fn process(stream: &Value, clients: &Value) -> Option<u32> {
        let id = |of: &Value| {
            of["properties"]["application.process.id"]
                .as_str()?
                .parse()
                .ok()
        };
        id(stream).or_else(|| {
            let client = stream["client"].as_str()?;
            let index = |of: &Value| of["index"].as_u64().map(|index| index.to_string());
            id(clients
                .as_array()?
                .iter()
                .find(|of| index(of).as_deref() == Some(client))?)
        })
    }

    /// Whether the sound comes out of loudspeakers. A sound card says so with
    /// the socket in use, and a headset with its kind.
    fn is_aloud(sink: &Value) -> bool {
        let of = |value: &Value| value.as_str().unwrap_or_default().to_lowercase();
        let kind = of(&sink["properties"]["device.form_factor"]);
        let socket = of(&sink["active_port"]);
        if ["speaker", "internal"].contains(&kind.as_str()) && socket.is_empty() {
            return true;
        }
        let is_bluetooth = of(&sink["properties"]["device.bus"]) == "bluetooth";
        let is_worn = ["head", "hand", "portable"]
            .iter()
            .any(|worn| kind.contains(worn) || socket.contains(worn));
        !is_bluetooth && !is_worn && (socket.contains("speaker") || socket.contains("lineout"))
    }
}

#[cfg(windows)]
#[allow(unsafe_code)]
mod windows_volume {
    use super::{Output, PlayingSound, SystemVolume, Volume, VolumeBackend};
    use windows::core::{Interface, Result, HSTRING};
    use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
    use windows::Win32::Media::Audio::{
        eCapture, eConsole, eRender, AudioSessionStateActive, IAudioSessionControl2,
        IAudioSessionManager2, IMMDevice, IMMDeviceEnumerator, MMDeviceEnumerator,
        PKEY_AudioEndpoint_FormFactor, Speakers, DEVICE_STATE_ACTIVE,
    };
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_MULTITHREADED,
        STGM_READ,
    };

    impl VolumeBackend for SystemVolume {
        fn output(&self) -> Option<Output> {
            look().ok()
        }

        /// The volume here is in decibels.
        fn softer(&self, volume: &[f64], decibels: f64) -> Volume {
            volume.iter().map(|now| now - decibels).collect()
        }

        fn volume(&self, device: &str) -> Option<Volume> {
            let volume = volume_of(device).ok()?;
            // SAFETY: a call on a live interface.
            unsafe { volume.GetMasterVolumeLevel() }
                .ok()
                .map(|level| vec![f64::from(level)])
        }

        fn set_volume(&self, device: &str, volume: &[f64]) {
            let ([level], Ok(device)) = (volume, volume_of(device)) else {
                return;
            };
            // SAFETY: a call on a live interface. No event context is allowed.
            let _ = unsafe { device.SetMasterVolumeLevel(*level as f32, std::ptr::null()) };
        }
    }

    fn devices() -> Result<IMMDeviceEnumerator> {
        // SAFETY: COM is started on the calling thread first. Started twice is
        // fine, and the thread that asks lives as long as the app.
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        }
    }

    fn volume_of(device: &str) -> Result<IAudioEndpointVolume> {
        // SAFETY: the name outlives the call that reads it.
        unsafe {
            devices()?
                .GetDevice(&HSTRING::from(device))?
                .Activate(CLSCTX_ALL, None)
        }
    }

    fn look() -> Result<Output> {
        // SAFETY: calls on live interfaces, with places for their answers that
        // outlive the calls. The device's name is copied and then given back.
        unsafe {
            let devices = devices()?;
            let device = devices.GetDefaultAudioEndpoint(eRender, eConsole)?;
            let volume: IAudioEndpointVolume = device.Activate(CLSCTX_ALL, None)?;
            let level = volume.GetMasterVolumeLevel()?;
            let (mut softest, mut loudest, mut step) = (0.0, 0.0, 0.0);
            volume.GetVolumeRange(&mut softest, &mut loudest, &mut step)?;

            let mut is_in_call = false;
            let microphones = devices.EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)?;
            for index in 0..microphones.GetCount()? {
                is_in_call |= is_used_by_others(&microphones.Item(index)?)?;
            }

            let name = device.GetId()?;
            let id = name.to_string();
            CoTaskMemFree(Some(name.0 as *const _));
            Ok(Output {
                device: id?,
                sound: PlayingSound {
                    is_aloud: is_aloud(&device)?,
                    is_playing: !volume.GetMute()?.as_bool() && is_used_by_others(&device)?,
                    is_in_call,
                    volume: f64::from(level),
                    softest: f64::from(softest),
                },
                volume: vec![f64::from(level)],
            })
        }
    }

    /// Windows knows loudspeakers from headphones and headsets.
    fn is_aloud(device: &IMMDevice) -> Result<bool> {
        // SAFETY: calls on live interfaces.
        let kind = unsafe {
            device
                .OpenPropertyStore(STGM_READ)?
                .GetValue(&PKEY_AudioEndpoint_FormFactor)?
        };
        Ok(u32::try_from(&kind)? == Speakers.0 as u32)
    }

    /// Whether an app other than Ramble plays or listens on this device now.
    fn is_used_by_others(device: &IMMDevice) -> Result<bool> {
        // SAFETY: calls on live interfaces.
        unsafe {
            let apps: IAudioSessionManager2 = device.Activate(CLSCTX_ALL, None)?;
            let apps = apps.GetSessionEnumerator()?;
            for index in 0..apps.GetCount()? {
                let app: IAudioSessionControl2 = apps.GetSession(index)?.cast()?;
                if app.GetState()? == AudioSessionStateActive
                    && app.GetProcessId()? != std::process::id()
                {
                    return Ok(true);
                }
            }
        }
        Ok(false)
    }
}

#[cfg(not(any(target_os = "linux", windows)))]
impl VolumeBackend for SystemVolume {
    fn output(&self) -> Option<Output> {
        None
    }
    fn softer(&self, volume: &[f64], _: f64) -> Volume {
        volume.to_vec()
    }
    fn volume(&self, _: &str) -> Option<Volume> {
        None
    }
    fn set_volume(&self, _: &str, _: &[f64]) {}
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::sync::Mutex;

    /// Loudspeakers whose volume is in decibels, from -65 up.
    struct Fake {
        device: Mutex<&'static str>,
        volumes: Mutex<Vec<(&'static str, f64)>>,
        /// The steps that the device has.
        step: f64,
    }

    impl Fake {
        fn at(volume: f64, step: f64) -> Arc<Self> {
            Arc::new(Self {
                device: Mutex::new("speakers"),
                volumes: Mutex::new(vec![("speakers", volume), ("headphones", -8.0)]),
                step,
            })
        }

        fn level(&self, device: &str) -> Option<f64> {
            let volumes = self.volumes.lock().unwrap();
            volumes.iter().find(|it| it.0 == device).map(|it| it.1)
        }

        fn set(&self, device: &str, level: f64) {
            let mut volumes = self.volumes.lock().unwrap();
            if let Some(it) = volumes.iter_mut().find(|it| it.0 == device) {
                it.1 = level;
            }
        }
    }

    impl VolumeBackend for Fake {
        fn output(&self) -> Option<Output> {
            let device = *self.device.lock().unwrap();
            let volume = self.level(device)?;
            Some(Output {
                device: device.into(),
                sound: PlayingSound {
                    is_aloud: device == "speakers",
                    is_playing: true,
                    is_in_call: false,
                    volume,
                    softest: -65.0,
                },
                volume: vec![volume],
            })
        }
        fn softer(&self, volume: &[f64], decibels: f64) -> Volume {
            volume.iter().map(|now| now - decibels).collect()
        }
        fn volume(&self, device: &str) -> Option<Volume> {
            self.level(device).map(|level| vec![level])
        }
        fn set_volume(&self, device: &str, volume: &[f64]) {
            let level = if self.step > 0.0 {
                (volume[0] / self.step).round() * self.step
            } else {
                volume[0]
            };
            self.set(device, level);
        }
    }

    fn note(name: &str) -> PathBuf {
        let name = format!("openramble-volume-{name}-{}.json", std::process::id());
        let note = std::env::temp_dir().join(name);
        let _ = std::fs::remove_file(&note);
        note
    }

    const DOWN: f64 = -10.0 - ramble_core::quieter::DECIBELS;

    #[test]
    fn the_sound_goes_down_and_comes_back() {
        let (fake, note) = (Fake::at(-10.0, 0.0), note("back"));
        let mut sound = QuieterSound::open(Arc::clone(&fake) as _, note.clone());
        sound.turn_down();
        assert_eq!(fake.level("speakers"), Some(DOWN));
        assert!(note.exists());
        // A start without an end before it does not go down twice.
        sound.turn_down();
        assert_eq!(fake.level("speakers"), Some(DOWN));

        sound.give_back();
        assert_eq!(fake.level("speakers"), Some(-10.0));
        assert!(!note.exists());
        sound.give_back();
        assert_eq!(fake.level("speakers"), Some(-10.0));
    }

    #[test]
    fn a_volume_moved_during_the_dictation_stays() {
        let (fake, note) = (Fake::at(-10.0, 0.0), note("moved"));
        let mut sound = QuieterSound::open(Arc::clone(&fake) as _, note.clone());
        sound.turn_down();
        fake.set("speakers", -16.0);
        sound.give_back();
        assert_eq!(fake.level("speakers"), Some(-16.0));
        assert!(!note.exists());
    }

    /// The nearest step of the device is not the person's hand.
    #[test]
    fn a_device_with_steps_gets_its_volume_back() {
        let (fake, note) = (Fake::at(-10.0, 2.0), note("steps"));
        let mut sound = QuieterSound::open(Arc::clone(&fake) as _, note);
        sound.turn_down();
        assert_eq!(fake.level("speakers"), Some(-26.0));
        sound.give_back();
        assert_eq!(fake.level("speakers"), Some(-10.0));
    }

    #[test]
    fn headphones_plugged_in_meanwhile_are_not_touched() {
        let (fake, note) = (Fake::at(-10.0, 0.0), note("headphones"));
        let mut sound = QuieterSound::open(Arc::clone(&fake) as _, note.clone());
        sound.turn_down();
        *fake.device.lock().unwrap() = "headphones";
        sound.turn_down();
        assert_eq!(fake.level("speakers"), Some(-10.0));
        assert_eq!(fake.level("headphones"), Some(-8.0));
        assert!(!note.exists());
    }

    #[test]
    fn after_a_crash_the_next_run_gives_the_volume_back() {
        let (fake, note) = (Fake::at(-10.0, 0.0), note("crash"));
        QuieterSound::open(Arc::clone(&fake) as _, note.clone()).turn_down();
        assert_eq!(fake.level("speakers"), Some(DOWN));

        QuieterSound::open(Arc::clone(&fake) as _, note.clone()).give_back();
        assert_eq!(fake.level("speakers"), Some(-10.0));
        assert!(!note.exists());
    }

    /// Without the note a crash would leave the computer quiet.
    #[test]
    fn nothing_goes_down_where_the_note_cannot_be_written() {
        let fake = Fake::at(-10.0, 0.0);
        let nowhere = note("nowhere").join("no-folder").join("volume.json");
        QuieterSound::open(Arc::clone(&fake) as _, nowhere).turn_down();
        assert_eq!(fake.level("speakers"), Some(-10.0));
    }

    /// As `pactl --format=json` of PulseAudio 16 says it, cut to what is read.
    fn heard(
        sink: serde_json::Value,
        playing: serde_json::Value,
        listening: serde_json::Value,
    ) -> Output {
        let sound = json!({"index": 7, "name": "out", "mute": false, "active_port": null,
            "channel_map": "front-right,front-left", "properties": {},
            "volume": {"front-left": {"value": 65536}, "front-right": {"value": 32768}}});
        let mut whole = sound.as_object().unwrap().clone();
        whole.extend(sink.as_object().unwrap().clone());
        let clients = json!([{"index": 3, "properties": {"application.process.id": "41"}}]);
        let info = json!({"default_sink_name": "out"});
        pulse::output(
            &info,
            &json!([{"name": "other"}, whole]),
            &playing,
            &listening,
            &clients,
            41,
        )
        .unwrap()
    }

    fn stream(process: &str, corked: bool) -> serde_json::Value {
        json!([{"sink": 7, "corked": corked, "mute": false, "client": "9",
            "properties": {"application.process.id": process}}])
    }

    #[test]
    fn the_sound_server_says_what_plays() {
        let speaker = json!({"active_port": "analog-output-speaker"});
        let output = heard(speaker.clone(), stream("77", false), json!([]));
        assert!(output.sound.is_aloud && output.sound.is_playing && !output.sound.is_in_call);
        assert_eq!(output.sound.volume, 0.0);
        assert_eq!(
            output.volume,
            vec![0.5, 1.0],
            "in the order of its channels"
        );
        assert_eq!(pulse::steps(&output.volume), ["32768", "65536"]);

        // Paused, muted, on another output, or Ramble's own.
        let elsewhere = json!([{"sink": 1, "corked": false, "mute": false, "properties": {}}]);
        let unnamed =
            json!([{"sink": 7, "corked": false, "mute": false, "client": "3", "properties": {}}]);
        for quiet in [stream("77", true), stream("41", false), elsewhere, unnamed] {
            assert!(!heard(speaker.clone(), quiet, json!([])).sound.is_playing);
        }
        let muted = json!({"active_port": "analog-output-speaker", "mute": true});
        assert!(
            !heard(muted, stream("77", false), json!([]))
                .sound
                .is_playing
        );

        // Ramble listens too. Only somebody else makes it a call.
        for (process, is_in_call) in [("41", false), ("77", true)] {
            let output = heard(speaker.clone(), json!([]), stream(process, false));
            assert_eq!(output.sound.is_in_call, is_in_call);
        }
    }

    #[test]
    fn the_sound_server_says_where_it_comes_out() {
        for (sink, is_aloud) in [
            (json!({"active_port": "analog-output-speaker"}), true),
            (json!({"active_port": "[Out] Speaker"}), true),
            (json!({"active_port": "analog-output-lineout"}), true),
            (
                json!({"properties": {"device.form_factor": "speaker"}}),
                true,
            ),
            (json!({"active_port": "analog-output-headphones"}), false),
            (json!({"active_port": "[Out] Headphones"}), false),
            (
                json!({"active_port": "headset-output", "properties": {"device.bus": "bluetooth"}}),
                false,
            ),
            (
                json!({"active_port": "speaker-output", "properties": {"device.bus": "bluetooth"}}),
                false,
            ),
            (
                json!({"active_port": "analog-output", "properties": {"device.form_factor": "headset"}}),
                false,
            ),
            (json!({"active_port": "hdmi-output-0"}), false),
            (json!({}), false),
        ] {
            let output = heard(sink.clone(), json!([]), json!([]));
            assert_eq!(output.sound.is_aloud, is_aloud, "{sink}");
        }
    }

    /// Its scale is cubic: at 60 % it says -13.31 dB.
    #[test]
    fn the_scale_of_the_sound_server_is_its_own() {
        assert!((60.0 * 0.6f64.log10() + 13.31).abs() < 0.01);
        let softer = pulse::softer(&[1.0, 0.5], 60.0 * 2f64.log10());
        assert!((softer[0] - 0.5).abs() < 1e-9 && (softer[1] - 0.25).abs() < 1e-9);
    }
}
