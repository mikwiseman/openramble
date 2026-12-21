//! Offline OpenAI-Realtime compatible WebSocket transcription server (RFC 6455).
//!
//! Pure safe Rust over any `Read + Write` stream — ZERO socket symbols in this
//! module (inbound connections live exclusively in `listen.rs`), ZERO unsafe
//! code, and ZERO extra crate dependencies beyond the existing server allowlist.

use std::io::{self, Read, Write};

use ramble_audio::{prepare_for_engine, resample, ENGINE_SAMPLE_RATE};
use ramble_engine::Recognized;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::http::Head;

/// RFC 6455 §1.3 WebSocket handshake magic GUID.
const WS_GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
/// Maximum buffered audio per Realtime turn (5 minutes at 16 kHz = 4.8M samples).
pub const MAX_BUFFER_SAMPLES: usize = 5 * 60 * 16_000;
/// Maximum single WebSocket message payload size (16 MiB).
pub const MAX_FRAME_PAYLOAD: usize = 16 * 1024 * 1024;
/// Default OpenAI Realtime PCM16 sample rate.
pub const DEFAULT_SAMPLE_RATE: u32 = 24_000;

/// WebSocket opcodes per RFC 6455 §5.2.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Opcode {
    Continuation,
    Text,
    Binary,
    Close,
    Ping,
    Pong,
}

impl Opcode {
    fn from_u8(byte: u8) -> Option<Self> {
        match byte {
            0x0 => Some(Opcode::Continuation),
            0x1 => Some(Opcode::Text),
            0x2 => Some(Opcode::Binary),
            0x8 => Some(Opcode::Close),
            0x9 => Some(Opcode::Ping),
            0xA => Some(Opcode::Pong),
            _ => None,
        }
    }

    fn as_u8(self) -> u8 {
        match self {
            Opcode::Continuation => 0x0,
            Opcode::Text => 0x1,
            Opcode::Binary => 0x2,
            Opcode::Close => 0x8,
            Opcode::Ping => 0x9,
            Opcode::Pong => 0xA,
        }
    }

    fn is_control(self) -> bool {
        matches!(self, Opcode::Close | Opcode::Ping | Opcode::Pong)
    }
}

/// One decoded WebSocket frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub fin: bool,
    pub opcode: Opcode,
    pub payload: Vec<u8>,
}

/// Errors encountered during WebSocket framing or session processing.
#[derive(Debug)]
pub enum RealtimeError {
    Protocol(&'static str),
    PayloadTooLarge,
    Closed,
    Io(io::Error),
}

impl From<io::Error> for RealtimeError {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::UnexpectedEof
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::BrokenPipe => RealtimeError::Closed,
            _ => RealtimeError::Io(error),
        }
    }
}

/// Pure-Rust SHA-1 (FIPS 180-4) used exclusively for RFC 6455 §1.3 handshake.
pub fn sha1(input: &[u8]) -> [u8; 20] {
    let mut h: [u32; 5] = [
        0x6745_2301,
        0xEFCD_AB89,
        0x98BA_DCFE,
        0x1032_5476,
        0xC3D2_E1F0,
    ];

    let bit_len = (input.len() as u64).wrapping_mul(8);
    let mut msg = Vec::with_capacity(input.len() + 72);
    msg.extend_from_slice(input);
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());

    for block in msg.chunks_exact(64) {
        let mut w = [0u32; 80];
        for (i, chunk) in block.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }

        let [mut a, mut b, mut c, mut d, mut e] = h;
        for (i, &word) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | ((!b) & d), 0x5A82_7999u32),
                20..=39 => (b ^ c ^ d, 0x6ED9_EBA1u32),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8F1B_BCDC_u32),
                _ => (b ^ c ^ d, 0xCA62_C1D6u32),
            };
            let temp = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(word);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }

        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
    }

    let mut out = [0u8; 20];
    for (i, word) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

const B64_TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Standard RFC 4648 base64 encoder.
pub fn base64_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0];
        let b1 = if chunk.len() > 1 { chunk[1] } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] } else { 0 };
        let n = (u32::from(b0) << 16) | (u32::from(b1) << 8) | u32::from(b2);
        out.push(B64_TABLE[((n >> 18) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            out.push(B64_TABLE[((n >> 6) & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(B64_TABLE[(n & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn b64_val(byte: u8) -> Option<u8> {
    match byte {
        b'A'..=b'Z' => Some(byte - b'A'),
        b'a'..=b'z' => Some(byte - b'a' + 26),
        b'0'..=b'9' => Some(byte - b'0' + 52),
        b'+' | b'-' => Some(62),
        b'/' | b'_' => Some(63),
        _ => None,
    }
}

/// Standard RFC 4648 base64 decoder (ignores ASCII whitespace).
pub fn base64_decode(input: &str) -> Result<Vec<u8>, &'static str> {
    let clean: Vec<u8> = input.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if clean.is_empty() {
        return Ok(Vec::new());
    }
    if !clean.len().is_multiple_of(4) {
        return Err("base64 length must be a multiple of 4");
    }
    let mut out = Vec::with_capacity((clean.len() / 4) * 3);
    for (idx, quad) in clean.chunks_exact(4).enumerate() {
        let is_last = (idx + 1) * 4 == clean.len();
        let v0 = b64_val(quad[0]).ok_or("invalid base64 character")?;
        let v1 = b64_val(quad[1]).ok_or("invalid base64 character")?;
        let pad2 = quad[2] == b'=';
        let pad3 = quad[3] == b'=';
        if (pad2 || pad3) && !is_last {
            return Err("unexpected base64 padding");
        }
        if pad2 && !pad3 {
            return Err("invalid base64 padding");
        }
        let v2 = if pad2 {
            0
        } else {
            b64_val(quad[2]).ok_or("invalid base64 character")?
        };
        let v3 = if pad3 {
            0
        } else {
            b64_val(quad[3]).ok_or("invalid base64 character")?
        };
        out.push((v0 << 2) | (v1 >> 4));
        if !pad2 {
            out.push((v1 << 4) | (v2 >> 2));
        }
        if !pad3 {
            out.push((v2 << 6) | v3);
        }
    }
    Ok(out)
}

/// Compute `Sec-WebSocket-Accept` from `Sec-WebSocket-Key` per RFC 6455 §1.3.
pub fn accept_key(client_key: &str) -> String {
    let mut combined = String::with_capacity(client_key.len() + WS_GUID.len());
    combined.push_str(client_key.trim());
    combined.push_str(WS_GUID);
    let digest = sha1(combined.as_bytes());
    base64_encode(&digest)
}

/// Validate an HTTP Upgrade request for RFC 6455 WebSocket and return `Sec-WebSocket-Accept`.
pub fn validate_upgrade(head: &Head) -> Result<String, &'static str> {
    let upgrade = head
        .header("upgrade")
        .ok_or("Missing Upgrade: websocket header.")?;
    if !upgrade.eq_ignore_ascii_case("websocket") {
        return Err("Upgrade header must be websocket.");
    }
    let connection = head
        .header("connection")
        .ok_or("Missing Connection: Upgrade header.")?;
    let has_upgrade = connection
        .split(',')
        .any(|token| token.trim().eq_ignore_ascii_case("upgrade"));
    if !has_upgrade {
        return Err("Connection header must include Upgrade.");
    }
    let version = head
        .header("sec-websocket-version")
        .ok_or("Missing Sec-WebSocket-Version header.")?;
    if version != "13" {
        return Err("Sec-WebSocket-Version must be 13.");
    }
    let key = head
        .header("sec-websocket-key")
        .filter(|k| !k.is_empty())
        .ok_or("Missing Sec-WebSocket-Key header.")?;
    Ok(accept_key(key))
}

/// Write an HTTP/1.1 101 Switching Protocols WebSocket upgrade response.
pub fn write_handshake_response(out: &mut impl Write, accept: &str) -> io::Result<()> {
    let response = format!(
        "HTTP/1.1 101 Switching Protocols\r\n\
         Upgrade: websocket\r\n\
         Connection: Upgrade\r\n\
         Sec-WebSocket-Accept: {accept}\r\n\r\n"
    );
    out.write_all(response.as_bytes())?;
    out.flush()
}

/// Read one RFC 6455 frame from `reader`.
pub fn read_frame(
    reader: &mut impl Read,
    require_masked: bool,
    max_payload: usize,
) -> Result<Frame, RealtimeError> {
    let mut header = [0u8; 2];
    reader.read_exact(&mut header)?;

    let fin = (header[0] & 0x80) != 0;
    let rsv = header[0] & 0x70;
    if rsv != 0 {
        return Err(RealtimeError::Protocol(
            "unsupported reserved WebSocket bits",
        ));
    }
    let opcode = Opcode::from_u8(header[0] & 0x0F)
        .ok_or(RealtimeError::Protocol("unknown WebSocket opcode"))?;
    let masked = (header[1] & 0x80) != 0;
    if require_masked && !masked {
        return Err(RealtimeError::Protocol(
            "client WebSocket frames must be masked",
        ));
    }

    let len_code = header[1] & 0x7F;
    let payload_len: usize = match len_code {
        0..=125 => usize::from(len_code),
        126 => {
            let mut ext = [0u8; 2];
            reader.read_exact(&mut ext)?;
            usize::from(u16::from_be_bytes(ext))
        }
        127 => {
            let mut ext = [0u8; 8];
            reader.read_exact(&mut ext)?;
            let raw = u64::from_be_bytes(ext);
            if raw > max_payload as u64 {
                return Err(RealtimeError::PayloadTooLarge);
            }
            raw as usize
        }
        _ => unreachable!(),
    };

    if opcode.is_control() && (payload_len > 125 || !fin) {
        return Err(RealtimeError::Protocol("invalid WebSocket control frame"));
    }
    if payload_len > max_payload {
        return Err(RealtimeError::PayloadTooLarge);
    }

    let mask_key = if masked {
        let mut mask = [0u8; 4];
        reader.read_exact(&mut mask)?;
        Some(mask)
    } else {
        None
    };

    let mut payload = vec![0u8; payload_len];
    reader.read_exact(&mut payload)?;
    if let Some(mask) = mask_key {
        for (i, byte) in payload.iter_mut().enumerate() {
            *byte ^= mask[i & 3];
        }
    }

    Ok(Frame {
        fin,
        opcode,
        payload,
    })
}

/// Write one unmasked server-to-client RFC 6455 frame to `writer`.
pub fn write_frame(writer: &mut impl Write, opcode: Opcode, payload: &[u8]) -> io::Result<()> {
    let mut head = Vec::with_capacity(10);
    head.push(0x80 | opcode.as_u8());
    let len = payload.len();
    if len < 126 {
        head.push(len as u8);
    } else if len <= u16::MAX as usize {
        head.push(126);
        head.extend_from_slice(&(len as u16).to_be_bytes());
    } else {
        head.push(127);
        head.extend_from_slice(&(len as u64).to_be_bytes());
    }
    writer.write_all(&head)?;
    writer.write_all(payload)?;
    writer.flush()
}

/// Write a UTF-8 JSON text frame.
pub fn write_text(writer: &mut impl Write, text: &str) -> io::Result<()> {
    write_frame(writer, Opcode::Text, text.as_bytes())
}

/// Write a WebSocket Close control frame with a 16-bit status code.
pub fn write_close(writer: &mut impl Write, code: u16, reason: &str) -> io::Result<()> {
    let mut payload = Vec::with_capacity(2 + reason.len());
    payload.extend_from_slice(&code.to_be_bytes());
    payload.extend_from_slice(reason.as_bytes());
    write_frame(writer, Opcode::Close, &payload)
}

/// Convert raw little-endian PCM16 bytes at `sample_rate` into 16 kHz mono `f32`.
pub fn decode_pcm16_bytes(bytes: &[u8], sample_rate: u32) -> Result<Vec<f32>, String> {
    if !bytes.len().is_multiple_of(2) {
        return Err("PCM16 payload must have an even byte length".into());
    }
    let samples: Vec<f32> = bytes
        .chunks_exact(2)
        .map(|pair| f32::from(i16::from_le_bytes([pair[0], pair[1]])) / 32_768.0)
        .collect();
    if sample_rate == ENGINE_SAMPLE_RATE {
        Ok(samples)
    } else {
        resample(&samples, sample_rate).map_err(|err| err.to_string())
    }
}

/// Decode base64 PCM16 little-endian audio and resample from `sample_rate` to 16 kHz.
pub fn decode_pcm16_base64(base64_audio: &str, sample_rate: u32) -> Result<Vec<f32>, String> {
    let bytes = base64_decode(base64_audio).map_err(str::to_string)?;
    decode_pcm16_bytes(&bytes, sample_rate)
}

struct SessionState {
    id: String,
    model: String,
    input_audio_format: String,
    sample_rate: u32,
    audio_16khz: Vec<f32>,
    event_seq: u64,
    turn_seq: u64,
    previous_item_id: Option<String>,
}

impl SessionState {
    fn new(session_id: &str, model: &str) -> Self {
        let hash = Sha256::digest(session_id.as_bytes());
        let short: String = hash[..6].iter().map(|b| format!("{b:02x}")).collect();
        Self {
            id: format!("sess_{short}"),
            model: model.to_string(),
            input_audio_format: "pcm16".to_string(),
            sample_rate: DEFAULT_SAMPLE_RATE,
            audio_16khz: Vec::new(),
            event_seq: 0,
            turn_seq: 0,
            previous_item_id: None,
        }
    }

    fn next_event_id(&mut self) -> String {
        self.event_seq += 1;
        format!("evt_{}_{}", self.id, self.event_seq)
    }

    fn next_item_id(&mut self) -> String {
        self.turn_seq += 1;
        format!("item_{}_{}", self.id, self.turn_seq)
    }

    fn session_json(&self) -> Value {
        json!({
            "id": self.id,
            "object": "realtime.session",
            "model": self.model,
            "input_audio_format": self.input_audio_format,
            "sample_rate": self.sample_rate,
            "turn_detection": Value::Null,
        })
    }

    fn append_samples(&mut self, samples: &[f32]) -> Result<(), &'static str> {
        if self.audio_16khz.len().saturating_add(samples.len()) > MAX_BUFFER_SAMPLES {
            return Err("audio buffer exceeded the 5-minute turn cap");
        }
        self.audio_16khz.extend_from_slice(samples);
        Ok(())
    }
}

fn send_event(out: &mut impl Write, payload: &Value) -> Result<(), RealtimeError> {
    let text = serde_json::to_string(payload).expect("JSON values serialize");
    write_text(out, &text)?;
    Ok(())
}

fn send_error(
    out: &mut impl Write,
    state: &mut SessionState,
    code: &str,
    message: &str,
) -> Result<(), RealtimeError> {
    let event = json!({
        "event_id": state.next_event_id(),
        "type": "error",
        "error": {
            "type": "invalid_request_error",
            "code": code,
            "message": message,
        }
    });
    send_event(out, &event)
}

/// Run an OpenAI-Realtime compatible transcription WebSocket session on `stream`.
///
/// `recognize` turns 16 kHz mono f32 samples into a [`Recognized`] result (in
/// production this dispatches through the server's engine [`crate::pool::Pool`]).
/// Returns the number of committed transcription turns completed in this session.
pub fn serve_session<S, F>(
    stream: &mut S,
    session_id: &str,
    model: &str,
    mut recognize: F,
) -> Result<usize, RealtimeError>
where
    S: Read + Write,
    F: FnMut(&[f32]) -> Result<Recognized, String>,
{
    let mut state = SessionState::new(session_id, model);
    let created = json!({
        "event_id": state.next_event_id(),
        "type": "session.created",
        "session": state.session_json(),
    });
    send_event(stream, &created)?;

    let mut pending_opcode: Option<Opcode> = None;
    let mut pending_payload: Vec<u8> = Vec::new();
    let mut completed_turns = 0usize;

    loop {
        let frame = match read_frame(stream, true, MAX_FRAME_PAYLOAD) {
            Ok(frame) => frame,
            Err(RealtimeError::Closed) => break,
            Err(RealtimeError::Protocol(msg)) => {
                let _ = write_close(stream, 1002, msg);
                return Err(RealtimeError::Protocol(msg));
            }
            Err(RealtimeError::PayloadTooLarge) => {
                let _ = write_close(stream, 1009, "payload too large");
                return Err(RealtimeError::PayloadTooLarge);
            }
            Err(err) => return Err(err),
        };

        match frame.opcode {
            Opcode::Ping => {
                write_frame(stream, Opcode::Pong, &frame.payload)?;
                continue;
            }
            Opcode::Pong => continue,
            Opcode::Close => {
                let _ = write_close(stream, 1000, "normal closure");
                break;
            }
            Opcode::Text | Opcode::Binary => {
                if pending_opcode.is_some() {
                    let _ = write_close(stream, 1002, "unexpected data frame during fragmentation");
                    return Err(RealtimeError::Protocol("interleaved fragmented message"));
                }
                if frame.fin {
                    handle_message(
                        stream,
                        &mut state,
                        frame.opcode,
                        &frame.payload,
                        &mut recognize,
                        &mut completed_turns,
                    )?;
                } else {
                    pending_opcode = Some(frame.opcode);
                    pending_payload.clear();
                    pending_payload.extend_from_slice(&frame.payload);
                }
            }
            Opcode::Continuation => {
                let Some(opcode) = pending_opcode else {
                    let _ = write_close(stream, 1002, "unexpected continuation frame");
                    return Err(RealtimeError::Protocol("unexpected continuation frame"));
                };
                if pending_payload.len().saturating_add(frame.payload.len()) > MAX_FRAME_PAYLOAD {
                    let _ = write_close(stream, 1009, "fragmented message too large");
                    return Err(RealtimeError::PayloadTooLarge);
                }
                pending_payload.extend_from_slice(&frame.payload);
                if frame.fin {
                    let payload = std::mem::take(&mut pending_payload);
                    pending_opcode = None;
                    handle_message(
                        stream,
                        &mut state,
                        opcode,
                        &payload,
                        &mut recognize,
                        &mut completed_turns,
                    )?;
                }
            }
        }
    }

    Ok(completed_turns)
}

fn handle_message<S, F>(
    stream: &mut S,
    state: &mut SessionState,
    opcode: Opcode,
    payload: &[u8],
    recognize: &mut F,
    completed_turns: &mut usize,
) -> Result<(), RealtimeError>
where
    S: Read + Write,
    F: FnMut(&[f32]) -> Result<Recognized, String>,
{
    if opcode == Opcode::Binary {
        match decode_pcm16_bytes(payload, state.sample_rate) {
            Ok(samples) => {
                if let Err(msg) = state.append_samples(&samples) {
                    send_error(stream, state, "buffer_overflow", msg)?;
                }
            }
            Err(msg) => send_error(stream, state, "invalid_audio", &msg)?,
        }
        return Ok(());
    }

    let text = match std::str::from_utf8(payload) {
        Ok(text) => text,
        Err(_) => {
            send_error(
                stream,
                state,
                "invalid_utf8",
                "Text frame must be valid UTF-8.",
            )?;
            return Ok(());
        }
    };

    let event: Value = match serde_json::from_str(text) {
        Ok(value) => value,
        Err(_) => {
            send_error(stream, state, "invalid_json", "Message is not valid JSON.")?;
            return Ok(());
        }
    };

    let Some(event_type) = event.get("type").and_then(Value::as_str) else {
        send_error(
            stream,
            state,
            "missing_type",
            "Event is missing a string `type`.",
        )?;
        return Ok(());
    };

    match event_type {
        "session.update" => {
            if let Some(session) = event.get("session").and_then(Value::as_object) {
                if let Some(fmt) = session.get("input_audio_format").and_then(Value::as_str) {
                    match fmt {
                        "pcm16" => {
                            state.input_audio_format = "pcm16".into();
                        }
                        "pcm16_16khz" => {
                            state.input_audio_format = "pcm16_16khz".into();
                            state.sample_rate = ENGINE_SAMPLE_RATE;
                        }
                        _ => {
                            send_error(
                                stream,
                                state,
                                "unsupported_format",
                                "Only pcm16 and pcm16_16khz input_audio_format are supported.",
                            )?;
                            return Ok(());
                        }
                    }
                }
                if let Some(rate) = session
                    .get("sample_rate")
                    .or_else(|| session.get("input_audio_sample_rate"))
                    .and_then(Value::as_u64)
                {
                    if matches!(rate, 16_000 | 24_000) {
                        state.sample_rate = rate as u32;
                    } else {
                        send_error(
                            stream,
                            state,
                            "unsupported_sample_rate",
                            "sample_rate must be 16000 or 24000.",
                        )?;
                        return Ok(());
                    }
                }
            }
            let updated = json!({
                "event_id": state.next_event_id(),
                "type": "session.updated",
                "session": state.session_json(),
            });
            send_event(stream, &updated)?;
        }
        "input_audio_buffer.append" => {
            let Some(audio_b64) = event.get("audio").and_then(Value::as_str) else {
                send_error(
                    stream,
                    state,
                    "missing_audio",
                    "input_audio_buffer.append requires base64 `audio`.",
                )?;
                return Ok(());
            };
            match decode_pcm16_base64(audio_b64, state.sample_rate) {
                Ok(samples) => {
                    if let Err(msg) = state.append_samples(&samples) {
                        send_error(stream, state, "buffer_overflow", msg)?;
                    }
                }
                Err(msg) => send_error(stream, state, "invalid_audio", &msg)?,
            }
        }
        "input_audio_buffer.clear" => {
            state.audio_16khz.clear();
            let cleared = json!({
                "event_id": state.next_event_id(),
                "type": "input_audio_buffer.cleared",
            });
            send_event(stream, &cleared)?;
        }
        "input_audio_buffer.commit" => {
            let item_id = state.next_item_id();
            let prev = state.previous_item_id.clone();
            let committed = json!({
                "event_id": state.next_event_id(),
                "type": "input_audio_buffer.committed",
                "previous_item_id": prev,
                "item_id": item_id,
            });
            send_event(stream, &committed)?;

            let raw_samples = std::mem::take(&mut state.audio_16khz);
            let prepared = prepare_for_engine(&raw_samples);
            match recognize(&prepared) {
                Ok(recognized) => {
                    emit_transcription_events(stream, state, &item_id, &recognized)?;
                    state.previous_item_id = Some(item_id);
                    *completed_turns += 1;
                }
                Err(err) => {
                    let failed = json!({
                        "event_id": state.next_event_id(),
                        "type": "conversation.item.input_audio_transcription.failed",
                        "item_id": item_id,
                        "content_index": 0,
                        "error": {
                            "type": "server_error",
                            "code": "transcription_failed",
                            "message": err,
                        }
                    });
                    send_event(stream, &failed)?;
                }
            }
        }
        other => {
            send_error(
                stream,
                state,
                "unknown_event",
                &format!("Unsupported realtime event type: {other}"),
            )?;
        }
    }

    Ok(())
}

fn emit_transcription_events(
    stream: &mut impl Write,
    state: &mut SessionState,
    item_id: &str,
    recognized: &Recognized,
) -> Result<(), RealtimeError> {
    if !recognized.words.is_empty() {
        for (idx, word) in recognized.words.iter().enumerate() {
            let delta = if idx == 0 {
                word.text.clone()
            } else {
                format!(" {}", word.text)
            };
            let evt = json!({
                "event_id": state.next_event_id(),
                "type": "conversation.item.input_audio_transcription.delta",
                "item_id": item_id,
                "content_index": 0,
                "delta": delta,
            });
            send_event(stream, &evt)?;
        }
    } else if !recognized.text.trim().is_empty() {
        let evt = json!({
            "event_id": state.next_event_id(),
            "type": "conversation.item.input_audio_transcription.delta",
            "item_id": item_id,
            "content_index": 0,
            "delta": recognized.text.trim(),
        });
        send_event(stream, &evt)?;
    }

    let words_json: Vec<Value> = recognized
        .words
        .iter()
        .map(|w| {
            json!({
                "word": w.text,
                "start_ms": w.start_ms,
                "end_ms": w.end_ms,
            })
        })
        .collect();
    let completed = json!({
        "event_id": state.next_event_id(),
        "type": "conversation.item.input_audio_transcription.completed",
        "item_id": item_id,
        "content_index": 0,
        "transcript": recognized.text,
        "words": words_json,
    });
    send_event(stream, &completed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha1_matches_fips_180_4_vectors() {
        let hex =
            |bytes: [u8; 20]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
        assert_eq!(hex(sha1(b"")), "da39a3ee5e6b4b0d3255bfef95601890afd80709");
        assert_eq!(
            hex(sha1(b"abc")),
            "a9993e364706816aba3e25717850c26c9cd0d89d"
        );
        assert_eq!(
            hex(sha1(
                b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
            )),
            "84983e441c3bd26ebaae4aa1f95129e5e54670f1"
        );
    }

    #[test]
    fn rfc6455_accept_key_matches_canonical_spec_vector() {
        assert_eq!(
            accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        );
    }

    #[test]
    fn base64_round_trips_all_padding_cases() {
        for raw in [
            b"".as_slice(),
            b"f",
            b"fo",
            b"foo",
            b"foob",
            b"fooba",
            b"foobar",
            &[0x00, 0xFF, 0x80, 0x7F, 0x01, 0xFE],
        ] {
            let encoded = base64_encode(raw);
            let decoded = base64_decode(&encoded).unwrap();
            assert_eq!(decoded, raw);
        }
    }

    #[test]
    fn frame_codec_round_trips_masked_small_and_extended_payloads() {
        fn build_masked_frame(opcode: u8, mask: [u8; 4], payload: &[u8]) -> Vec<u8> {
            let mut out = vec![0x80 | opcode];
            if payload.len() < 126 {
                out.push(0x80 | payload.len() as u8);
            } else {
                out.push(0x80 | 126);
                out.extend_from_slice(&(payload.len() as u16).to_be_bytes());
            }
            out.extend_from_slice(&mask);
            for (i, &b) in payload.iter().enumerate() {
                out.push(b ^ mask[i % 4]);
            }
            out
        }

        let small_bytes = build_masked_frame(0x1, [0x37, 0xfa, 0x21, 0x3d], b"hello");
        let small = read_frame(&mut small_bytes.as_slice(), true, MAX_FRAME_PAYLOAD).unwrap();
        assert!(small.fin);
        assert_eq!(small.opcode, Opcode::Text);
        assert_eq!(small.payload, b"hello");

        let large_payload = vec![b'A'; 300];
        let large_bytes = build_masked_frame(0x2, [0x12, 0x34, 0x56, 0x78], &large_payload);
        let large = read_frame(&mut large_bytes.as_slice(), true, MAX_FRAME_PAYLOAD).unwrap();
        assert_eq!(large.opcode, Opcode::Binary);
        assert_eq!(large.payload, large_payload);
    }

    #[test]
    fn decodes_and_resamples_24khz_and_16khz_pcm16_base64() {
        // 0.1 s at 24 kHz = 2400 samples -> resampled to 1600 samples at 16 kHz.
        let mut raw_24k = Vec::with_capacity(2400 * 2);
        for i in 0..2400 {
            let sample =
                ((i as f32 / 24_000.0 * 440.0 * std::f32::consts::TAU).sin() * 16_000.0) as i16;
            raw_24k.extend_from_slice(&sample.to_le_bytes());
        }
        let b64 = base64_encode(&raw_24k);
        let resampled = decode_pcm16_base64(&b64, 24_000).unwrap();
        assert!((resampled.len() as isize - 1600).abs() <= 4);

        let native = decode_pcm16_base64(&b64, 16_000).unwrap();
        assert_eq!(native.len(), 2400);
    }
}
