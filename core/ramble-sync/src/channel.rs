//! The locks. Nothing here is invented: X25519 agrees on a secret, HKDF makes
//! keys of it, ChaCha20-Poly1305 seals every frame.

use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};

/// Why a conversation ended without joining anything.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
    /// The other device is not one of this person's, or has forgotten this one.
    Stranger,
    /// One of the two people said that the numbers differ.
    Refused,
    /// The other device speaks a later version of this.
    NeedsUpdate,
    /// Not what this protocol says, or changed on the way.
    Damaged,
}

/// A key pair for one conversation.
pub(crate) struct Keys {
    secret: StaticSecret,
    pub public: [u8; 32],
}

impl Keys {
    pub fn new(random: [u8; 32]) -> Self {
        let secret = StaticSecret::from(random);
        let public = PublicKey::from(&secret).to_bytes();
        Self { secret, public }
    }

    /// The secret both sides reach. A key made to give a known one is refused.
    pub fn agree(&self, theirs: [u8; 32]) -> Result<[u8; 32], Problem> {
        let shared = self.secret.diffie_hellman(&PublicKey::from(theirs));
        if shared.was_contributory() {
            Ok(shared.to_bytes())
        } else {
            Err(Problem::Damaged)
        }
    }
}

/// Everything said in the open so far, as one number. Keys and digits are made
/// of it, so a changed letter anywhere gives other ones.
#[derive(Clone, Default)]
pub(crate) struct Transcript(Sha256);

impl Transcript {
    pub fn add(&mut self, frame: &[u8]) {
        self.0.update((frame.len() as u32).to_be_bytes());
        self.0.update(frame);
    }

    pub fn hash(&self) -> [u8; 32] {
        self.0.clone().finalize().into()
    }
}

pub(crate) fn derive(transcript: &[u8; 32], secret: &[u8], name: &str) -> [u8; 32] {
    let mut key = [0; 32];
    Hkdf::<Sha256>::new(Some(transcript), secret)
        .expand(name.as_bytes(), &mut key)
        .expect("32 bytes are within what HKDF gives");
    key
}

/// Shows that whoever made it holds `key`.
pub(crate) fn tag(key: &[u8; 32], name: &str, parts: &[&[u8]]) -> Hmac<Sha256> {
    let mut mac = <Hmac<Sha256> as Mac>::new_from_slice(key).expect("any length is a key");
    mac.update(name.as_bytes());
    for part in parts {
        mac.update(part);
    }
    mac
}

/// The six digits both screens show.
pub(crate) fn digits(transcript: &[u8; 32]) -> String {
    let hash = Sha256::new()
        .chain_update(b"ramble digits")
        .chain_update(transcript)
        .finalize();
    let mut first = [0; 8];
    first.copy_from_slice(&hash[..8]);
    format!("{:06}", u64::from_be_bytes(first) % 1_000_000)
}

/// Sealed frames in both directions. Each has its own number, so one that is
/// missing, repeated or out of order does not open.
pub(crate) struct Channel {
    mine: ChaCha20Poly1305,
    theirs: ChaCha20Poly1305,
    sent: u64,
    received: u64,
}

impl Channel {
    pub fn new(transcript: &[u8; 32], secret: &[u8], called: bool) -> Self {
        let key = |name| ChaCha20Poly1305::new(Key::from_slice(&derive(transcript, secret, name)));
        let (caller, listener) = (key("ramble caller"), key("ramble listener"));
        let (mine, theirs) = if called {
            (caller, listener)
        } else {
            (listener, caller)
        };
        Self {
            mine,
            theirs,
            sent: 0,
            received: 0,
        }
    }

    pub fn seal(&mut self, plain: &[u8]) -> Vec<u8> {
        let sealed = self
            .mine
            .encrypt(&number(self.sent), plain)
            .expect("a frame is shorter than the cipher's limit");
        self.sent += 1;
        sealed
    }

    pub fn open(&mut self, sealed: &[u8]) -> Result<Vec<u8>, Problem> {
        let plain = self
            .theirs
            .decrypt(&number(self.received), sealed)
            .map_err(|_| Problem::Damaged)?;
        self.received += 1;
        Ok(plain)
    }
}

fn number(count: u64) -> Nonce {
    let mut nonce = [0; 12];
    nonce[4..].copy_from_slice(&count.to_be_bytes());
    nonce.into()
}
