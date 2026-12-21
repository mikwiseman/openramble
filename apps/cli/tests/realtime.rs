//! Integration tests for `openramble serve --realtime` (`GET /v1/realtime`).
//!
//! Exercises real RFC 6455 WebSocket upgrade, authentication, session.update,
//! base64 PCM16 audio append (24 kHz -> 16 kHz resampling and 16 kHz native),
//! input_audio_buffer.commit, delta + completed transcription events, and clean
//! close over loopback with a deterministic fake recognizer.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use openramble_cli::pool::Recognize;
use openramble_cli::realtime::{self, Opcode};
use openramble_cli::serve::{Config, Keys, Server};
use ramble_engine::{EngineError, Recognized, Word};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const KEY: &str = "realtime-test-key";

struct RecordingFake {
    warmed: AtomicBool,
    seen_sample_counts: Arc<Mutex<Vec<usize>>>,
}

impl Recognize for RecordingFake {
    fn recognize(&self, samples: &[f32]) -> Result<Recognized, EngineError> {
        if !self.warmed.swap(true, Ordering::SeqCst) {
            return Ok(Recognized::default());
        }
        self.seen_sample_counts.lock().unwrap().push(samples.len());
        Ok(Recognized {
            text: "hello offline world".into(),
            words: vec![
                Word {
                    text: "hello".into(),
                    start_ms: 0,
                    end_ms: 250,
                },
                Word {
                    text: "offline".into(),
                    start_ms: 260,
                    end_ms: 600,
                },
                Word {
                    text: "world".into(),
                    start_ms: 610,
                    end_ms: 950,
                },
            ],
            truncated: false,
            used_speaker_conditioning: false,
        })
    }

    fn shutdown(self: Box<Self>) {}
}

fn start_realtime_server() -> (Server, tempfile::TempDir, Arc<Mutex<Vec<usize>>>) {
    let temp = tempfile::tempdir().unwrap();
    let seen = Arc::new(Mutex::new(Vec::new()));
    let seen_clone = seen.clone();
    let digest: String = Sha256::digest(KEY.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let server = Server::start(
        Config {
            listen: "127.0.0.1:0".into(),
            keys: Keys::parse(&format!("rt {digest}\n")).unwrap(),
            temp: temp.path().to_path_buf(),
            model: "openramble-test".into(),
            realtime: true,
            log: Arc::new(|_: &str| {}),
        },
        || {
            Ok(vec![Box::new(RecordingFake {
                warmed: AtomicBool::new(false),
                seen_sample_counts: seen_clone,
            }) as Box<dyn Recognize>])
        },
    )
    .unwrap();
    (server, temp, seen)
}

fn send_masked_client_frame(stream: &mut TcpStream, opcode: u8, payload: &[u8]) {
    let mask = [0x37u8, 0xFA, 0x21, 0x3D];
    let mut out = vec![0x80 | opcode];
    if payload.len() < 126 {
        out.push(0x80 | payload.len() as u8);
    } else if payload.len() <= u16::MAX as usize {
        out.push(0x80 | 126);
        out.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    } else {
        out.push(0x80 | 127);
        out.extend_from_slice(&(payload.len() as u64).to_be_bytes());
    }
    out.extend_from_slice(&mask);
    for (i, &b) in payload.iter().enumerate() {
        out.push(b ^ mask[i % 4]);
    }
    stream.write_all(&out).unwrap();
    stream.flush().unwrap();
}

fn read_http_head(stream: &mut TcpStream) -> String {
    let mut buf = Vec::new();
    let mut byte = [0u8; 1];
    while !buf.ends_with(b"\r\n\r\n") {
        let n = stream.read(&mut byte).unwrap();
        assert!(n > 0, "EOF before HTTP headers finished");
        buf.push(byte[0]);
    }
    String::from_utf8(buf).unwrap()
}

fn read_json_event(stream: &mut TcpStream) -> Value {
    let frame = realtime::read_frame(stream, false, realtime::MAX_FRAME_PAYLOAD).unwrap();
    assert_eq!(frame.opcode, Opcode::Text);
    serde_json::from_slice(&frame.payload).unwrap()
}

#[test]
fn realtime_endpoint_rejects_missing_auth_and_completes_full_ws_session() {
    let (server, _temp, seen) = start_realtime_server();
    let addr = server.address().to_string();

    // 1. Unauthorized request is rejected before upgrading.
    {
        let mut unauth = TcpStream::connect(&addr).unwrap();
        unauth
            .write_all(
                b"GET /v1/realtime HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
            )
            .unwrap();
        let head = read_http_head(&mut unauth);
        assert!(head.starts_with("HTTP/1.1 401 "), "{head}");
    }

    // 2. Authorized RFC 6455 upgrade + session flow with 24 kHz PCM16 audio.
    let mut ws = TcpStream::connect(&addr).unwrap();
    ws.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let req = format!(
        "GET /v1/realtime HTTP/1.1\r\n\
         Host: localhost\r\n\
         Authorization: Bearer {KEY}\r\n\
         Upgrade: websocket\r\n\
         Connection: Upgrade\r\n\
         Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\
         Sec-WebSocket-Version: 13\r\n\r\n"
    );
    ws.write_all(req.as_bytes()).unwrap();
    ws.flush().unwrap();

    let head = read_http_head(&mut ws);
    assert!(
        head.starts_with("HTTP/1.1 101 Switching Protocols"),
        "{head}"
    );
    assert!(
        head.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
        "{head}"
    );

    // Server immediately emits session.created
    let created = read_json_event(&mut ws);
    assert_eq!(created["type"], "session.created");
    assert_eq!(created["session"]["sample_rate"], 24_000);

    // Client sends session.update (24 kHz pcm16)
    let update = json!({
        "type": "session.update",
        "session": {
            "input_audio_format": "pcm16",
            "sample_rate": 24000
        }
    });
    send_masked_client_frame(&mut ws, 0x1, update.to_string().as_bytes());
    let updated = read_json_event(&mut ws);
    assert_eq!(updated["type"], "session.updated");
    assert_eq!(updated["session"]["sample_rate"], 24_000);

    // Client sends 0.25s of 24 kHz PCM16 audio (6000 samples -> 4000 samples at 16 kHz)
    let mut pcm24 = Vec::with_capacity(6000 * 2);
    for i in 0..6000 {
        let s = ((i as f32 / 24_000.0 * 440.0 * std::f32::consts::TAU).sin() * 12_000.0) as i16;
        pcm24.extend_from_slice(&s.to_le_bytes());
    }
    let append = json!({
        "type": "input_audio_buffer.append",
        "audio": realtime::base64_encode(&pcm24)
    });
    send_masked_client_frame(&mut ws, 0x1, append.to_string().as_bytes());

    // Client sends input_audio_buffer.commit
    let commit = json!({ "type": "input_audio_buffer.commit" });
    send_masked_client_frame(&mut ws, 0x1, commit.to_string().as_bytes());

    let committed = read_json_event(&mut ws);
    assert_eq!(committed["type"], "input_audio_buffer.committed");
    let item_id = committed["item_id"].as_str().unwrap().to_string();

    // Collect delta events until .completed arrives
    let mut deltas = Vec::new();
    let completed = loop {
        let evt = read_json_event(&mut ws);
        match evt["type"].as_str() {
            Some("conversation.item.input_audio_transcription.delta") => {
                assert_eq!(evt["item_id"], item_id);
                deltas.push(evt["delta"].as_str().unwrap().to_string());
            }
            Some("conversation.item.input_audio_transcription.completed") => break evt,
            other => panic!("unexpected realtime event: {other:?} ({evt})"),
        }
    };

    assert!(!deltas.is_empty(), "expected at least one delta event");
    assert_eq!(completed["item_id"], item_id);
    assert_eq!(completed["transcript"], "hello offline world");
    assert_eq!(deltas.concat().trim(), "hello offline world");

    // Verify 24 kHz audio was resampled cleanly to 16 kHz before reaching the engine.
    let counts = seen.lock().unwrap().clone();
    assert_eq!(counts.len(), 1);
    assert!(
        (counts[0] as isize - 4000).abs() <= 4,
        "expected ~4000 resampled 16 kHz samples, got {}",
        counts[0]
    );

    // Send Ping and confirm Pong
    send_masked_client_frame(&mut ws, 0x9, b"ping-1");
    let pong = realtime::read_frame(&mut ws, false, realtime::MAX_FRAME_PAYLOAD).unwrap();
    assert_eq!(pong.opcode, Opcode::Pong);
    assert_eq!(pong.payload, b"ping-1");

    // Clean close
    send_masked_client_frame(&mut ws, 0x8, &1000u16.to_be_bytes());
    let close = realtime::read_frame(&mut ws, false, realtime::MAX_FRAME_PAYLOAD).unwrap();
    assert_eq!(close.opcode, Opcode::Close);
    drop(ws);

    server.stop(Duration::ZERO);
}

#[test]
fn realtime_supports_16khz_native_binary_chunks_clear_and_fragmented_messages() {
    let (server, _temp, seen) = start_realtime_server();
    let addr = server.address().to_string();

    let mut ws = TcpStream::connect(&addr).unwrap();
    ws.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let req = format!(
        "GET /v1/realtime?api_key={KEY} HTTP/1.1\r\n\
         Host: localhost\r\n\
         Upgrade: websocket\r\n\
         Connection: Upgrade\r\n\
         Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\
         Sec-WebSocket-Version: 13\r\n\r\n"
    );
    ws.write_all(req.as_bytes()).unwrap();
    let head = read_http_head(&mut ws);
    assert!(head.starts_with("HTTP/1.1 101 "), "{head}");
    assert_eq!(read_json_event(&mut ws)["type"], "session.created");

    // Send session.update fragmented across two WebSocket frames (FIN=0 then Continuation FIN=1)
    let update = r#"{"type":"session.update","session":{"input_audio_format":"pcm16_16khz"}}"#;
    let (part1, part2) = update.as_bytes().split_at(24);
    let send_frag = |stream: &mut TcpStream, fin: bool, opcode: u8, payload: &[u8]| {
        let mask = [0xAA, 0x55, 0x11, 0x22];
        let mut out = vec![
            (if fin { 0x80 } else { 0x00 }) | opcode,
            0x80 | payload.len() as u8,
        ];
        out.extend_from_slice(&mask);
        for (i, &b) in payload.iter().enumerate() {
            out.push(b ^ mask[i % 4]);
        }
        stream.write_all(&out).unwrap();
    };
    send_frag(&mut ws, false, 0x1, part1);
    send_frag(&mut ws, true, 0x0, part2);
    ws.flush().unwrap();

    let updated = read_json_event(&mut ws);
    assert_eq!(updated["type"], "session.updated");
    assert_eq!(updated["session"]["sample_rate"], 16_000);

    // Send raw binary PCM16 chunk, clear it, then send a fresh 1600-sample 16 kHz binary chunk.
    let junk = vec![0u8; 400];
    send_masked_client_frame(&mut ws, 0x2, &junk);
    send_masked_client_frame(&mut ws, 0x1, br#"{"type":"input_audio_buffer.clear"}"#);
    assert_eq!(
        read_json_event(&mut ws)["type"],
        "input_audio_buffer.cleared"
    );

    let pcm16 = vec![0u8; 1600 * 2];
    send_masked_client_frame(&mut ws, 0x2, &pcm16);
    send_masked_client_frame(&mut ws, 0x1, br#"{"type":"input_audio_buffer.commit"}"#);
    assert_eq!(
        read_json_event(&mut ws)["type"],
        "input_audio_buffer.committed"
    );
    loop {
        let evt = read_json_event(&mut ws);
        if evt["type"] == "conversation.item.input_audio_transcription.completed" {
            assert_eq!(evt["transcript"], "hello offline world");
            break;
        }
    }
    assert_eq!(*seen.lock().unwrap(), vec![1600]);

    send_masked_client_frame(&mut ws, 0x8, &1000u16.to_be_bytes());
    let _ = realtime::read_frame(&mut ws, false, realtime::MAX_FRAME_PAYLOAD);
    drop(ws);
    server.stop(Duration::ZERO);
}
