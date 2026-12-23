//! The chosen microphone over a sound server, as PipeWire and PulseAudio have
//! one. The server here is our own: it speaks their protocol and has three
//! microphones that each say one number, so this runs without a sound card.
//!
//! One test in a program of its own, because the server and ALSA's default are
//! found through the environment, which belongs to the whole program.
#![cfg(target_os = "linux")]

use openramble_desktop_lib::adapters::capture::Capture;
use openramble_desktop_lib::adapters::microphone::{self, Choice};
use pulseaudio::protocol::{
    self, AuthReply, ChannelMap, Command, CreateRecordStreamReply, RecordLatency, SampleFormat,
    SampleSpec, SetClientNameReply, SinkInfo, SourceInfo, MAX_VERSION,
};
use std::collections::BTreeMap;
use std::ffi::CString;
use std::io::BufReader;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const RATE: u32 = 48_000;

/// What the server has, and what it was asked.
#[derive(Default)]
struct Server {
    sources: Vec<(SourceInfo, f32)>,
    /// Accepts, and never says a word.
    silent: bool,
    connections: Vec<UnixStream>,
    connected: usize,
    /// Bytes at a time that the last recording asked for.
    fragment: u32,
    /// The recordings that were begun, and whether each is heard now.
    heard: BTreeMap<u32, bool>,
}

fn source(index: u32, name: &str, description: &str) -> SourceInfo {
    SourceInfo {
        index,
        name: CString::new(name).unwrap(),
        description: Some(CString::new(description).unwrap()),
        sample_spec: SampleSpec {
            format: SampleFormat::S16Le,
            channels: 1,
            sample_rate: RATE,
        },
        channel_map: ChannelMap::mono(),
        ..SourceInfo::default()
    }
}

fn serve(at: &Path, server: &Arc<Mutex<Server>>) {
    let _ = std::fs::remove_file(at);
    let door = UnixListener::bind(at).unwrap();
    let server = Arc::clone(server);
    std::thread::spawn(move || {
        for socket in door.incoming() {
            let socket = socket.unwrap();
            {
                let mut server = server.lock().unwrap();
                server.connected += 1;
                server.connections.push(socket.try_clone().unwrap());
            }
            let server = Arc::clone(&server);
            // It ends with an error when the other side hangs up.
            std::thread::spawn(move || answer(&socket, &server));
        }
    });
}

fn answer(socket: &UnixStream, server: &Arc<Mutex<Server>>) -> Result<(), protocol::ProtocolError> {
    let mut questions = BufReader::new(socket.try_clone()?);
    let out = Arc::new(Mutex::new(socket.try_clone()?));
    loop {
        let (seq, question) = protocol::read_command_message(&mut questions, MAX_VERSION)?;
        macro_rules! reply {
            ($reply:expr) => {{
                let reply = $reply;
                protocol::write_reply_message(&mut *out.lock().unwrap(), seq, &reply, MAX_VERSION)?
            }};
        }
        match question {
            Command::Auth(_) => reply!(AuthReply {
                version: MAX_VERSION,
                use_memfd: false,
                use_shm: false,
            }),
            Command::SetClientName(_) => reply!(SetClientNameReply { client_id: 1 }),
            Command::GetSinkInfoList => reply!(Vec::<SinkInfo>::new()),
            Command::GetSourceInfoList => {
                let sources = server.lock().unwrap().sources.clone();
                let sources: Vec<SourceInfo> = sources.into_iter().map(|(it, _)| it).collect();
                reply!(sources)
            }
            // Only ever asked for the system's own, which is the first.
            Command::GetSourceInfo(_) => reply!(server.lock().unwrap().sources[0].0.clone()),
            Command::CreateRecordStream(wanted) => {
                let channel = {
                    let mut server = server.lock().unwrap();
                    server.fragment = wanted.buffer_attr.fragment_size;
                    let channel = server.heard.len() as u32 * 100 + wanted.source_index.unwrap();
                    server.heard.insert(channel, false);
                    channel
                };
                reply!(CreateRecordStreamReply {
                    channel,
                    stream_index: channel,
                    buffer_attr: wanted.buffer_attr,
                    sample_spec: wanted.sample_spec,
                    channel_map: wanted.channel_map,
                    ..CreateRecordStreamReply::default()
                });
            }
            Command::CorkRecordStream(it) => {
                protocol::write_ack_message(&mut *out.lock().unwrap(), seq)?;
                let says = {
                    let mut server = server.lock().unwrap();
                    server.heard.insert(it.channel, !it.cork);
                    let index = it.channel % 100;
                    let mut sources = server.sources.iter();
                    let says = sources.find(|(one, _)| one.index == index).unwrap().1;
                    (!it.cork && !server.silent).then_some(says)
                };
                if let Some(says) = says {
                    let (out, server) = (Arc::clone(&out), Arc::clone(server));
                    std::thread::spawn(move || say(says, it.channel, &out, &server));
                }
            }
            Command::GetRecordLatency(it) => reply!(RecordLatency {
                sink_usec: 0,
                source_usec: 1_000,
                playing: true,
                local_time: it.now,
                remote_time: it.now,
                write_offset: 0,
                read_offset: 0,
            }),
            Command::DeleteRecordStream(channel) => {
                server.lock().unwrap().heard.insert(channel, false);
                protocol::write_ack_message(&mut *out.lock().unwrap(), seq)?;
            }
            _ => {
                let no = protocol::PulseError::NotSupported;
                protocol::write_error(&mut *out.lock().unwrap(), seq, &no)?;
            }
        }
    }
}

/// Send what a microphone hears, 20 milliseconds at a time.
fn say(number: f32, channel: u32, out: &Mutex<UnixStream>, server: &Mutex<Server>) {
    let sample = (number * f32::from(i16::MAX)) as i16;
    let block = sample.to_le_bytes().repeat(RATE as usize / 50);
    while server.lock().unwrap().heard[&channel] {
        if protocol::write_memblock(&mut *out.lock().unwrap(), channel, &block, 0).is_err() {
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn names(now: &microphone::Microphones) -> Vec<&str> {
    now.list.iter().map(|it| it.name.as_str()).collect()
}

/// Whether anything is recorded from the server a moment from now.
fn is_recording(server: &Mutex<Server>) -> bool {
    std::thread::sleep(Duration::from_millis(200));
    server.lock().unwrap().heard.values().any(|heard| *heard)
}

#[test]
fn the_chosen_microphone_is_heard_through_the_sound_server() {
    let root = std::env::temp_dir().join(format!("openramble-sound-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).unwrap();
    let door = root.join("native");
    // ALSA's default, for the times when the chosen one is not here.
    let alsa = root.join("alsa.conf");
    std::fs::write(
        &alsa,
        "pcm.default { type null }\nctl.default { type null }\n",
    )
    .unwrap();
    std::env::set_var("ALSA_CONFIG_PATH", &alsa);
    std::env::set_var("PULSE_SERVER", format!("unix:{}", door.display()));

    let built_in = (source(1, "alsa_input.pci", "Built-in Audio"), 0.25);
    let yeti = (source(2, "alsa_input.usb-Yeti", "Blue Yeti"), 0.5);
    let played = (
        source(3, "alsa_output.pci.monitor", "Monitor of Built-in"),
        0.75,
    );
    let server = Arc::new(Mutex::new(Server {
        sources: vec![built_in.clone(), yeti.clone(), played],
        ..Server::default()
    }));
    serve(&door, &server);

    // The list is what a person knows, and the system's own has its real name.
    let now = microphone::now();
    assert_eq!(names(&now), ["Built-in Audio", "Blue Yeti"]);
    assert_eq!(now.in_use.as_deref(), Some("Built-in Audio"));
    assert_eq!((now.chosen, now.missing), (None, None));

    // The chosen one is heard, and Voice Lock is told which one it was.
    let chosen: Choice = now.list[1].clone();
    microphone::choose(Some(chosen.clone()));
    let capture = Capture::start().unwrap();
    assert_eq!(capture.device_uid(), Some(chosen.id.as_str()));
    assert_eq!(capture.sample_rate(), RATE);
    std::thread::sleep(Duration::from_millis(300));
    assert!(capture.level() > 0.9);
    let (samples, _) = capture.finish();
    assert!(samples.len() > RATE as usize / 10, "{}", samples.len());
    assert!(samples.iter().all(|it| (it - 0.5).abs() < 0.001));
    // A server left alone would send two seconds at a time.
    let fragment = server.lock().unwrap().fragment;
    assert!(fragment <= RATE / 20 * 2, "{fragment} bytes at a time");
    // The light goes out.
    assert!(!is_recording(&server));
    assert_eq!(
        microphone::in_use(),
        (Some(chosen.id.clone()), Some(chosen.name.clone()))
    );

    // Unplugged: the system's own hears, and the page can say so.
    server.lock().unwrap().sources.remove(1);
    let now = microphone::now();
    assert_eq!(now.missing.as_deref(), Some("Blue Yeti"));
    assert_eq!(now.in_use.as_deref(), Some("Built-in Audio"));
    let capture = Capture::start().unwrap();
    assert_eq!(capture.device_uid(), Some("alsa:default"));
    drop(capture);
    assert_eq!(microphone::in_use().0.as_deref(), Some("alsa:default"));

    // Asking so often took one connection. A server that was started again
    // needs another, and nobody notices.
    assert_eq!(server.lock().unwrap().connected, 1);
    server.lock().unwrap().sources.push(yeti);
    for old in server.lock().unwrap().connections.drain(..) {
        old.shutdown(std::net::Shutdown::Both).unwrap();
    }
    let capture = Capture::start().unwrap();
    assert_eq!(capture.device_uid(), Some(chosen.id.as_str()));
    drop(capture);
    assert_eq!(server.lock().unwrap().connected, 2);

    // One that is open and never says anything is given up and shut.
    server.lock().unwrap().silent = true;
    let began = Instant::now();
    let capture = Capture::start().unwrap();
    assert!(began.elapsed() < Duration::from_secs(5));
    assert_eq!(capture.device_uid(), Some("alsa:default"));
    drop(capture);
    assert!(!is_recording(&server));
    assert_eq!(microphone::now().missing.as_deref(), Some("Blue Yeti"));

    // It works again, and is the one that hears again.
    server.lock().unwrap().silent = false;
    let capture = Capture::start().unwrap();
    assert_eq!(capture.device_uid(), Some(chosen.id.as_str()));
    drop(capture);
    assert_eq!(microphone::now().missing, None);

    // The last one is unplugged. The server lets the recording go on with what
    // the speakers play, and it ends all the same.
    let capture = Capture::start().unwrap();
    let (say, told) = std::sync::mpsc::channel();
    capture.when_lost(move || say.send(()).unwrap());
    assert!(told.recv_timeout(Duration::from_millis(1_500)).is_err());
    let is_played = |it: &SourceInfo| it.name.to_string_lossy().ends_with(".monitor");
    let mut now = server.lock().unwrap();
    now.sources.retain(|(it, _)| is_played(it));
    drop(now);
    assert_eq!(told.recv_timeout(Duration::from_secs(5)), Ok(()));
    assert!(capture.is_lost());
    drop(capture);

    let _ = std::fs::remove_dir_all(&root);
}
