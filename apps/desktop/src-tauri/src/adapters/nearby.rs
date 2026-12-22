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

use std::collections::{BTreeMap, HashMap};
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use ramble_sync::{Event, LONGEST_FRAME, SERVICE};

const CONNECT_WITHIN: Duration = Duration::from_secs(4);
const ANSWER_WITHIN: Duration = Duration::from_secs(10);
/// Longer than the longest wait anyone asks for.
const SILENT_FOR: Duration = Duration::from_secs(240);
/// Enough for a household. A stranger who opens many gets no more.
const MOST_AT_ONCE: usize = 8;

/// Hears what happens on the network, from any thread.
pub type Listener = Arc<dyn Fn(Event) + Send + Sync>;

/// What to do with a call.
pub enum Order {
    Send(Vec<u8>),
    /// The next order or frame may take this long.
    Wait(Duration),
    /// Close it once everything is sent.
    Hang,
}

type Calls = Arc<Mutex<HashMap<i64, Sender<Order>>>>;
type Addresses = Arc<Mutex<HashMap<String, Vec<SocketAddr>>>>;

fn hold<T>(what: &Mutex<T>) -> MutexGuard<'_, T> {
    what.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Ramble as the others see it. Closes everything when dropped.
pub struct Nearby {
    daemon: ServiceDaemon,
    name: String,
    port: u16,
    closed: Arc<AtomicBool>,
    found: Addresses,
    calls: Calls,
    listener: Listener,
    #[cfg(test)]
    said: Mutex<BTreeMap<String, String>>,
}

impl Nearby {
    /// Opens a door on the local network and looks for the others.
    pub fn open(name: String, listener: Listener) -> Result<Self, String> {
        let door = TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).map_err(|e| e.to_string())?;
        let port = door.local_addr().map_err(|e| e.to_string())?.port();
        let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
        let _ = daemon.disable_interface(IfKind::IPv6);
        let this = Self {
            daemon,
            name,
            port,
            closed: Arc::default(),
            found: Arc::default(),
            calls: Arc::default(),
            listener,
            #[cfg(test)]
            said: Mutex::default(),
        };
        this.answer(door);
        this.look()?;
        Ok(this)
    }

    /// Lets others in, one thread for each.
    fn answer(&self, door: TcpListener) {
        let (closed, calls) = (Arc::clone(&self.closed), Arc::clone(&self.calls));
        let listener = Arc::clone(&self.listener);
        std::thread::spawn(move || {
            let busy = Arc::new(());
            let mut call = 0;
            for visitor in door.incoming() {
                if closed.load(Ordering::Relaxed) {
                    break;
                }
                let Ok(stream) = visitor else { continue };
                let is_near = stream.peer_addr().is_ok_and(|from| is_local(from.ip()));
                if !is_near || Arc::strong_count(&busy) > MOST_AT_ONCE {
                    continue;
                }
                call += 1;
                let guard = Arc::clone(&busy);
                talk(call, move || Some(stream), &calls, &listener, guard);
                listener(Event::Called { call });
            }
        });
    }

    fn look(&self) -> Result<(), String> {
        let events = self.daemon.browse(&service()).map_err(|e| e.to_string())?;
        let (me, addresses) = (self.name.clone(), Arc::clone(&self.found));
        let listener = Arc::clone(&self.listener);
        std::thread::spawn(move || {
            for event in events {
                match event {
                    ServiceEvent::ServiceResolved(found) => {
                        let name = instance(&found.fullname).to_string();
                        if name == me {
                            continue;
                        }
                        let near = found
                            .addresses
                            .iter()
                            .map(|address| address.to_ip_addr())
                            .filter(|address| is_local(*address))
                            .map(|address| SocketAddr::new(address, found.port))
                            .collect();
                        hold(&addresses).insert(name.clone(), near);
                        let text = found.txt_properties.iter();
                        let text = text
                            .map(|said| (said.key().to_string(), said.val_str().to_string()))
                            .collect();
                        listener(Event::Found { name, text });
                    }
                    ServiceEvent::ServiceRemoved(_, fullname) => {
                        let name = instance(&fullname).to_string();
                        hold(&addresses).remove(&name);
                        listener(Event::Gone { name });
                    }
                    _ => {}
                }
            }
        });
        Ok(())
    }

    /// Says `text` to everybody on the local network.
    pub fn announce(&self, text: &BTreeMap<String, String>) -> Result<(), String> {
        #[cfg(test)]
        hold(&self.said).clone_from(text);
        let text: Vec<(&str, &str)> = text.iter().map(|(key, said)| (&**key, &**said)).collect();
        let host = format!("{}.local.", self.name);
        let info = ServiceInfo::new(&service(), &self.name, &host, "", self.port, &text[..])
            .map_err(|e| e.to_string())?
            .enable_addr_auto();
        self.daemon.register(info).map_err(|e| e.to_string())
    }

    /// Calls the device found as `name`. What is ordered before it answers
    /// waits for it.
    pub fn call(&self, call: i64, name: &str) {
        let addresses = hold(&self.found).get(name).cloned().unwrap_or_default();
        let connect = move || {
            addresses
                .iter()
                .filter(|address| is_local(address.ip()))
                .find_map(|address| TcpStream::connect_timeout(address, CONNECT_WITHIN).ok())
        };
        talk(call, connect, &self.calls, &self.listener, Arc::default());
    }

    pub fn order(&self, call: i64, order: Order) {
        if let Some(line) = hold(&self.calls).get(&call) {
            let _ = line.send(order);
        }
    }

    /// What Bonjour would say of `other`, on the same computer.
    #[cfg(test)]
    pub fn find(&self, other: &Nearby) -> Event {
        let name = other.name.clone();
        let address = (Ipv4Addr::LOCALHOST, other.port).into();
        hold(&self.found).insert(name.clone(), vec![address]);
        let text = hold(&other.said).clone();
        Event::Found { name, text }
    }
}

impl Drop for Nearby {
    fn drop(&mut self) {
        self.closed.store(true, Ordering::Relaxed);
        hold(&self.calls).clear();
        let _ = self
            .daemon
            .unregister(&format!("{}.{}", self.name, service()));
        let _ = self.daemon.shutdown();
        // Wakes the door, so that it closes.
        let _ = TcpStream::connect((Ipv4Addr::LOCALHOST, self.port));
    }
}

/// Carries the frames of one call both ways on threads of its own. `guard`
/// lives as long as the call.
fn talk(
    call: i64,
    connect: impl FnOnce() -> Option<TcpStream> + Send + 'static,
    calls: &Calls,
    listener: &Listener,
    guard: Arc<()>,
) {
    let (line, orders) = channel();
    hold(calls).insert(call, line);
    let (calls, listener) = (Arc::clone(calls), Arc::clone(listener));
    std::thread::spawn(move || {
        let reader = connect().and_then(|stream| Some((stream.try_clone().ok()?, stream)));
        let Some((mut reader, mut stream)) = reader else {
            hold(&calls).remove(&call);
            listener(Event::Closed { call });
            return;
        };
        let _ = stream.set_nodelay(true);
        let _ = stream.set_write_timeout(Some(ANSWER_WITHIN));
        let _ = stream.set_read_timeout(Some(SILENT_FOR));
        std::thread::spawn(move || {
            while let Ok(frame) = read_frame(&mut reader) {
                listener(Event::Heard { call, frame });
            }
            listener(Event::Closed { call });
            drop(guard);
        });

        let mut wait = ANSWER_WITHIN;
        let end = loop {
            match orders.recv_timeout(wait) {
                Ok(Order::Send(frame)) => {
                    if write_frame(&mut stream, &frame).is_err() {
                        break Shutdown::Both;
                    }
                }
                Ok(Order::Wait(longer)) => wait = longer,
                // The other device closes its side when it has read everything.
                Ok(Order::Hang) => break Shutdown::Write,
                Err(_) => break Shutdown::Both,
            }
        };
        let _ = stream.shutdown(end);
        hold(&calls).remove(&call);
    });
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
