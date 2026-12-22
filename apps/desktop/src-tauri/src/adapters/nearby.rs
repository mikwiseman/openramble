//! The other devices of this person, on the same network and nowhere else.
//!
//! The second and last place in this application that opens a connection, and
//! `scripts/check-network-surface.sh` knows it by name. It says over Bonjour
//! that Ramble is here, finds the others, and carries frames between two
//! devices. What the frames say, who is known and what is shared is decided by
//! `ramble-sync`, which has no network access of its own.
//!
//! Three things hold here. Nothing is opened before the person adds a first
//! device. Only addresses of the local network are called or answered. And no
//! frame is ever written in a log.

use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::Duration;

use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use ramble_sync::{Conversation, Device, Effect, Ledger, Pair, Problem, LONGEST_FRAME, SERVICE};

const CONNECT_WITHIN: Duration = Duration::from_secs(4);
const ANSWER_WITHIN: Duration = Duration::from_secs(10);
/// Two people look at two screens.
const COMPARE_WITHIN: Duration = Duration::from_secs(180);
/// Enough for a household. A stranger who opens many gets no more.
const MOST_AT_ONCE: usize = 8;

/// Another copy of Ramble on this network.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    /// What it goes by until it is started again.
    pub name: String,
    pub addresses: Vec<SocketAddr>,
    /// For the devices that know it. See [`Pair::find`].
    pub hints: String,
    /// What to call it and which sign to show, while a person adds a device there.
    pub adding: Option<(String, String)>,
}

/// Why a conversation came to nothing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Trouble {
    /// The connection could not be made, or was lost.
    Lost,
    Said(Problem),
}

/// What the app does with what happens on the network.
pub trait Listener: Send + Sync + 'static {
    fn found(&self, other: Found);
    fn gone(&self, name: &str);
    /// Somebody calls. Who may, the conversation knows.
    fn called(&self) -> Conversation;
    /// Show the digits, and send the person's answer.
    fn compare(&self, digits: String, device: Device, answer: Sender<bool>);
    fn keep(&self, pair: Pair);
    fn join(&self, from: &str, ledger: Ledger);
    /// A conversation is over. `asked` says whether a person saw digits in it.
    fn over(&self, asked: bool, end: Result<(), Trouble>);
}

/// Ramble as the others see it. Closes everything when dropped.
pub struct Nearby {
    daemon: ServiceDaemon,
    name: String,
    port: u16,
    closed: Arc<AtomicBool>,
}

impl Nearby {
    /// Opens a door on the local network and looks for the others.
    pub fn open(name: String, listener: Arc<dyn Listener>) -> Result<Self, String> {
        let door = TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).map_err(|e| e.to_string())?;
        let port = door.local_addr().map_err(|e| e.to_string())?.port();
        let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
        let _ = daemon.disable_interface(IfKind::IPv6);
        let closed = Arc::new(AtomicBool::new(false));

        let (for_door, door_closed) = (Arc::clone(&listener), Arc::clone(&closed));
        std::thread::spawn(move || {
            let busy = Arc::new(());
            for visitor in door.incoming() {
                if door_closed.load(Ordering::Relaxed) {
                    break;
                }
                let Ok(stream) = visitor else { continue };
                let is_near = stream.peer_addr().is_ok_and(|from| is_local(from.ip()));
                if !is_near || Arc::strong_count(&busy) > MOST_AT_ONCE {
                    continue;
                }
                let (listener, guard) = (Arc::clone(&for_door), Arc::clone(&busy));
                std::thread::spawn(move || {
                    talk(stream, listener.called(), Vec::new(), &*listener);
                    drop(guard);
                });
            }
        });

        let events = daemon.browse(&service()).map_err(|e| e.to_string())?;
        let me = name.clone();
        std::thread::spawn(move || {
            for event in events {
                match event {
                    ServiceEvent::ServiceResolved(found) => {
                        let name = instance(&found.fullname);
                        if name == me {
                            continue;
                        }
                        let text = |key| found.txt_properties.get_property_val_str(key);
                        let hints = text("p").unwrap_or_default().to_string();
                        let adding = text("n").map(|called| {
                            (
                                called.to_string(),
                                text("k").unwrap_or_default().to_string(),
                            )
                        });
                        let addresses = found
                            .addresses
                            .iter()
                            .map(|address| address.to_ip_addr())
                            .filter(|address| is_local(*address))
                            .map(|address| SocketAddr::new(address, found.port))
                            .collect();
                        listener.found(Found {
                            name: name.to_string(),
                            addresses,
                            hints,
                            adding,
                        });
                    }
                    ServiceEvent::ServiceRemoved(_, fullname) => listener.gone(instance(&fullname)),
                    _ => {}
                }
            }
        });

        Ok(Self {
            daemon,
            name,
            port,
            closed,
        })
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    /// This device as another one on the same computer finds it.
    #[cfg(test)]
    pub fn found_here(&self, hints: String, adding: Option<(String, String)>) -> Found {
        Found {
            name: self.name.clone(),
            addresses: vec![(Ipv4Addr::LOCALHOST, self.port).into()],
            hints,
            adding,
        }
    }

    /// Says that this device is here. Its own name is said only while the
    /// person is adding a device.
    pub fn announce(&self, hints: &str, adding: Option<&Device>) -> Result<(), String> {
        let mut text = vec![("v", "1"), ("p", hints)];
        if let Some(device) = adding {
            text.extend([("n", device.name.as_str()), ("k", device.kind.as_str())]);
        }
        let host = format!("{}.local.", self.name);
        let info = ServiceInfo::new(&service(), &self.name, &host, "", self.port, &text[..])
            .map_err(|e| e.to_string())?
            .enable_addr_auto();
        self.daemon.register(info).map_err(|e| e.to_string())
    }
}

impl Drop for Nearby {
    fn drop(&mut self) {
        self.closed.store(true, Ordering::Relaxed);
        let _ = self
            .daemon
            .unregister(&format!("{}.{}", self.name, service()));
        let _ = self.daemon.shutdown();
        // Wakes the door, so that it closes.
        let _ = TcpStream::connect((Ipv4Addr::LOCALHOST, self.port));
    }
}

/// Calls `other` and has the conversation. Blocks until it is over.
pub fn call(other: &Found, conversation: (Conversation, Vec<Effect>), listener: &dyn Listener) {
    let connected = other
        .addresses
        .iter()
        .filter(|address| is_local(address.ip()))
        .find_map(|address| TcpStream::connect_timeout(address, CONNECT_WITHIN).ok());
    match connected {
        Some(stream) => talk(stream, conversation.0, conversation.1, listener),
        None => listener.over(false, Err(Trouble::Lost)),
    }
}

enum Event {
    Frame(Vec<u8>),
    Closed,
}

fn talk(
    mut stream: TcpStream,
    mut conversation: Conversation,
    first: Vec<Effect>,
    listener: &dyn Listener,
) {
    let _ = stream.set_nodelay(true);
    let _ = stream.set_write_timeout(Some(ANSWER_WITHIN));
    let (heard, events) = channel();
    if let Ok(mut reader) = stream.try_clone() {
        std::thread::spawn(move || {
            while let Ok(frame) = read_frame(&mut reader) {
                if heard.send(Event::Frame(frame)).is_err() {
                    return;
                }
            }
            let _ = heard.send(Event::Closed);
        });
    }

    let mut asked = false;
    let mut answers = None;
    let mut effects = first;
    let end = 'talk: loop {
        for effect in effects.drain(..) {
            match effect {
                Effect::Send(frame) => {
                    if write_frame(&mut stream, &frame).is_err() {
                        break 'talk Err(Trouble::Lost);
                    }
                }
                Effect::Compare { digits, device } => {
                    let (answer, answered) = channel();
                    asked = true;
                    answers = Some((answered, std::time::Instant::now()));
                    listener.compare(digits, device, answer);
                }
                Effect::Paired(pair) => listener.keep(pair),
                Effect::Join { from, ledger } => listener.join(&from, ledger),
                Effect::Done => break 'talk Ok(()),
                Effect::Failed(problem) => break 'talk Err(Trouble::Said(problem)),
            }
        }
        // Either the person answers or the other device does, whichever is first.
        let wait = if answers.is_some() {
            Duration::from_millis(100)
        } else {
            ANSWER_WITHIN
        };
        match events.recv_timeout(wait) {
            Ok(Event::Frame(frame)) => effects = conversation.hear(&frame),
            Ok(Event::Closed) | Err(RecvTimeoutError::Disconnected) => {
                break Err(Trouble::Lost);
            }
            Err(RecvTimeoutError::Timeout) => {
                let Some((answered, since)) = &answers else {
                    break Err(Trouble::Lost);
                };
                if let Ok(same) = answered.try_recv() {
                    effects = conversation.compared(same);
                } else if since.elapsed() > COMPARE_WITHIN {
                    break Err(Trouble::Lost);
                }
            }
        }
    };
    let _ = stream.shutdown(std::net::Shutdown::Write);
    listener.over(asked, end);
}

fn write_frame(to: &mut impl Write, frame: &[u8]) -> std::io::Result<()> {
    let mut bytes = (frame.len() as u32).to_be_bytes().to_vec();
    bytes.extend_from_slice(frame);
    to.write_all(&bytes)
}

fn read_frame(from: &mut impl Read) -> std::io::Result<Vec<u8>> {
    let mut length = [0; 4];
    from.read_exact(&mut length)?;
    let length = u32::from_be_bytes(length) as usize;
    if length > LONGEST_FRAME {
        return Err(std::io::ErrorKind::InvalidData.into());
    }
    // Grows as the bytes come, so a length alone takes no memory.
    let mut frame = Vec::new();
    from.take(length as u64).read_to_end(&mut frame)?;
    if frame.len() == length {
        Ok(frame)
    } else {
        Err(std::io::ErrorKind::UnexpectedEof.into())
    }
}

fn service() -> String {
    format!("{SERVICE}.local.")
}

fn instance(fullname: &str) -> &str {
    fullname.split('.').next().unwrap_or_default()
}

/// Whether an address belongs to a network at home or at work, not to the
/// internet.
fn is_local(address: IpAddr) -> bool {
    match address {
        IpAddr::V4(v4) => v4.is_private() || v4.is_link_local() || v4.is_loopback(),
        IpAddr::V6(_) => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_local_address_is_called() {
        for near in [
            "192.168.1.7",
            "10.0.0.3",
            "172.16.4.4",
            "169.254.1.1",
            "127.0.0.1",
        ] {
            assert!(is_local(near.parse().unwrap()), "{near}");
        }
        for far in [
            "8.8.8.8",
            "172.32.0.1",
            "100.64.0.1",
            "0.0.0.0",
            "2001:4860:4860::8888",
        ] {
            assert!(!is_local(far.parse().unwrap()), "{far}");
        }
    }

    #[test]
    fn a_frame_comes_back_as_it_was_and_a_long_one_is_refused() {
        let mut wire = Vec::new();
        write_frame(&mut wire, b"hello").unwrap();
        assert_eq!(read_frame(&mut &wire[..]).unwrap(), b"hello");
        assert!(read_frame(&mut &wire[..7]).is_err());
        let long = (LONGEST_FRAME as u32 + 1).to_be_bytes();
        assert!(read_frame(&mut &long[..]).is_err());
    }
}
