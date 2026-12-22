//! Two devices of one person keep one dictionary and one set of numbers,
//! without the internet.
//!
//! This crate is the whole of it except the network: what is shared and how two
//! copies become one ([`Ledger`]), what is said on the wire and in which order
//! (`conversation.rs`), and whom to look for and to call ([`Circle`]). It opens
//! nothing, has no clock and no source of randomness. The app that uses it finds
//! the other device on the local network, carries frames both ways, and shows
//! the six digits.
//!
//! Dictations and sound are never part of what is shared. One text goes from one
//! known device to another one when the person sends it there (`text.rs`), and
//! only where the person allowed that. `docs/sync.md` describes the protocol. There is one implementation of it: Android and Apple's platforms
//! reach this one through `apps/android/native` and `core/ramble-ffi`.

mod book;
mod channel;
mod circle;
mod conversation;
mod ledger;
mod text;

pub use book::Book;
pub use circle::{Asking, Circle, Effect, Event, Here, Known, Sent, Trouble, View, Wish};
pub use conversation::{Device, Pair};
pub use ledger::{Entry, Ledger, Snippet, Word};
pub use text::Fate;

/// The Bonjour name of the service.
pub const SERVICE: &str = "_ramble-sync._tcp";

/// The longest frame either side reads. A dictionary of ten thousand entries
/// is under two megabytes.
pub const LONGEST_FRAME: usize = 8 * 1024 * 1024;
