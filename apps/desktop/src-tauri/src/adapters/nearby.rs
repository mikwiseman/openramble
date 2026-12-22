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
use std::io::{ErrorKind, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use ramble_sync::{Event, SERVICE};

const CONNECT_WITHIN: Duration = Duration::from_secs(4);
const ANSWER_WITHIN: Duration = Duration::from_secs(10);
/// Longer than the longest wait anyone asks for.
const SILENT_FOR: Duration = Duration::from_secs(240);
/// How soon a line that was cut is let go.
const LETS_GO_WITHIN: Duration = Duration::from_millis(100);
/// Enough for a household. A stranger who opens many gets fewer: the circle
/// cuts one off when there are too many that it does not know.
const MOST_AT_ONCE: usize = 8;
/// And no more than ten in a second, however often they come.
const BETWEEN_VISITORS: Duration = Duration::from_millis(100);
/// Nobody has more than a few addresses in one house.
const MOST_ADDRESSES: usize = 4;

/// Hears what happens on the network, from any thread.
pub type Listener = Arc<dyn Fn(Event) + Send + Sync>;

/// What to do with a call.
pub enum Order {
    Send(Vec<u8>),
    /// The next order or frame may take this long.
    Wait(Duration),
    /// Close it once everything is sent.
    Hang,
    /// Close it now: others need its place.
    Cut,
}

/// Where the orders for one call go, as long as it goes on.
struct Line {
    orders: Sender<Order>,
    /// The most bytes the next frame may have. [`Nearby::allow`] says so.
    longest: Arc<AtomicUsize>,
}

/// The other end of a [`Line`].
struct Talk {
    call: i64,
    orders: Receiver<Order>,
    longest: Arc<AtomicUsize>,
}

type Calls = Arc<Mutex<HashMap<i64, Line>>>;
type Addresses = Arc<Mutex<HashMap<String, Vec<SocketAddr>>>>;

impl Line {
    fn open(call: i64, calls: &Calls) -> Talk {
        let (line, orders) = channel();
        let longest = Arc::new(AtomicUsize::new(0));
        let line = Line {
            orders: line,
            longest: Arc::clone(&longest),
        };
        hold(calls).insert(call, line);
        Talk {
            call,
            orders,
            longest,
        }
    }
}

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
        #[cfg(test)]
        if !wire::ON_AIR.load(Ordering::Relaxed) {
            return Ok(this);
        }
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
            let mut last = Instant::now();
            for visitor in door.incoming() {
                if closed.load(Ordering::Relaxed) {
                    break;
                }
                // What the last one took is part of the pause.
                std::thread::sleep(BETWEEN_VISITORS.saturating_sub(last.elapsed()));
                last = Instant::now();
                let Ok(stream) = visitor else { continue };
                let is_near = stream.peer_addr().is_ok_and(|from| is_local(from.ip()));
                if !is_near || !has_place(&busy) {
                    continue;
                }
                call += 1;
                let guard = Arc::clone(&busy);
                // It is said that somebody called before anything they say.
                let line = Line::open(call, &calls);
                listener(Event::Called { call });
                talk(line, move || Some(stream), &calls, &listener, guard);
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
                        let near: Vec<_> = found
                            .addresses
                            .iter()
                            .map(|address| address.to_ip_addr())
                            .filter(|address| is_local(*address))
                            .map(|address| SocketAddr::new(address, found.port))
                            .collect();
                        // Bonjour may name a device before it knows where that
                        // one is, and once more when it does. Until then a call
                        // would come to nothing, and the next one is a minute away.
                        if near.is_empty() {
                            continue;
                        }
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
        {
            hold(&self.said).clone_from(text);
            if !wire::ON_AIR.load(Ordering::Relaxed) {
                return Ok(());
            }
        }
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
                .take(MOST_ADDRESSES)
                .find_map(|address| TcpStream::connect_timeout(address, CONNECT_WITHIN).ok())
        };
        let line = Line::open(call, &self.calls);
        talk(line, connect, &self.calls, &self.listener, Arc::default());
    }

    pub fn order(&self, call: i64, order: Order) {
        if let Some(line) = hold(&self.calls).get(&call) {
            let _ = line.orders.send(order);
        }
    }

    /// The next frame of `call` may have so many bytes.
    pub fn allow(&self, call: i64, longest: usize) {
        if let Some(line) = hold(&self.calls).get(&call) {
            line.longest.store(longest, Ordering::Relaxed);
        }
    }

    #[cfg(test)]
    pub fn port(&self) -> u16 {
        self.port
    }

    /// What Bonjour would say of `other`, on the same computer. `port` is where
    /// it answers, or somebody in between.
    #[cfg(test)]
    pub fn find(&self, other: &Nearby, port: u16) -> Event {
        let name = other.name.clone();
        let address = (Ipv4Addr::LOCALHOST, port).into();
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

/// Whether one more can come in. A stranger who was sent away leaves a moment
/// later, and a known device that finds no place calls again only in a minute.
fn has_place(busy: &Arc<()>) -> bool {
    (0..10).any(|_| {
        let is_free = Arc::strong_count(busy) <= MOST_AT_ONCE;
        if !is_free {
            std::thread::sleep(BETWEEN_VISITORS);
        }
        is_free
    })
}

/// Carries the frames of one call both ways on threads of its own. `guard`
/// lives until the call is over, and is the place of a visitor.
fn talk(
    line: Talk,
    connect: impl FnOnce() -> Option<TcpStream> + Send + 'static,
    calls: &Calls,
    listener: &Listener,
    guard: Arc<()>,
) {
    let Talk {
        call,
        orders,
        longest,
    } = line;
    let (calls, listener) = (Arc::clone(calls), Arc::clone(listener));
    std::thread::spawn(move || {
        let is_cut = Arc::new(AtomicBool::new(false));
        let hear = |stream: &TcpStream| {
            Some(Ear {
                stream: stream.try_clone().ok()?,
                is_cut: Arc::clone(&is_cut),
            })
        };
        let reader = connect().and_then(|stream| Some((hear(&stream)?, stream)));
        let Some((mut reader, mut stream)) = reader else {
            hold(&calls).remove(&call);
            listener(Event::Closed { call });
            return;
        };
        let _ = stream.set_nodelay(true);
        let _ = stream.set_write_timeout(Some(ANSWER_WITHIN));
        let _ = stream.set_read_timeout(Some(LETS_GO_WITHIN));
        let is_over = Arc::new(AtomicBool::new(false));
        let (ear, silence) = channel::<()>();
        let (hears, lines) = (Arc::clone(&is_over), Arc::clone(&calls));
        std::thread::spawn(move || {
            // What one frame comes to is done before the next one is read. After
            // the last word nothing is heard any more.
            while let Ok(frame) = read_frame(&mut reader, &longest) {
                if hears.load(Ordering::Relaxed) {
                    break;
                }
                listener(Event::Heard { call, frame });
            }
            hold(&lines).remove(&call);
            listener(Event::Closed { call });
            drop(ear);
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
                Ok(Order::Hang) => break Shutdown::Write,
                Ok(Order::Cut) => break Shutdown::Both,
                Err(_) => break Shutdown::Both,
            }
        };
        hold(&calls).remove(&call);
        is_over.store(true, Ordering::Relaxed);
        is_cut.store(end == Shutdown::Both, Ordering::Relaxed);
        let _ = stream.shutdown(end);
        // One that was sent away leaves its place at once. Its reader may take
        // half a second more to see that the line is cut.
        let place = (end == Shutdown::Write).then_some(guard);
        // The other device closes its side when it has read everything. One
        // that does not is not waited for.
        let _ = silence.recv_timeout(ANSWER_WITHIN);
        is_cut.store(true, Ordering::Relaxed);
        let _ = stream.shutdown(Shutdown::Both);
        drop(place);
    });
}

/// Hears what comes on a line until that is cut. Windows does not wake somebody
/// who waits for bytes when the line is closed, and a stranger who says nothing
/// would keep their place.
struct Ear {
    stream: TcpStream,
    is_cut: Arc<AtomicBool>,
}

impl Read for Ear {
    fn read(&mut self, bytes: &mut [u8]) -> std::io::Result<usize> {
        let since = Instant::now();
        loop {
            let read = self.stream.read(bytes);
            let is_early = read.as_ref().is_err_and(|error| {
                matches!(error.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut)
            }) && !self.is_cut.load(Ordering::Relaxed)
                && since.elapsed() < SILENT_FOR;
            if !is_early {
                return read;
            }
        }
    }
}

fn write_frame(to: &mut impl Write, frame: &[u8]) -> std::io::Result<()> {
    let mut bytes = (frame.len() as u32).to_be_bytes().to_vec();
    bytes.extend_from_slice(frame);
    to.write_all(&bytes)
}

fn read_frame(from: &mut impl Read, longest: &AtomicUsize) -> std::io::Result<Vec<u8>> {
    let mut length = [0; 4];
    from.read_exact(&mut length)?;
    let length = u32::from_be_bytes(length) as usize;
    if length > longest.load(Ordering::Relaxed) {
        return Err(ErrorKind::InvalidData.into());
    }
    // Grows as the bytes come, so a length alone takes no memory.
    let mut frame = Vec::new();
    from.take(length as u64).read_to_end(&mut frame)?;
    if frame.len() == length {
        Ok(frame)
    } else {
        Err(ErrorKind::UnexpectedEof.into())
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

/// Others on the wire, for the tests of the devices.
#[cfg(test)]
pub mod wire {
    use super::*;

    /// Whether devices find each other over Bonjour, as they do outside of the
    /// tests. A test says itself who finds whom and where, and Bonjour would
    /// put another address in that place, or bring in the devices of a test
    /// that runs beside it.
    pub static ON_AIR: AtomicBool = AtomicBool::new(false);

    fn reach(port: u16) -> TcpStream {
        let here = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
        TcpStream::connect_timeout(&here, CONNECT_WITHIN).unwrap()
    }

    /// Somebody on the wire who gets every frame in their hands: whether the
    /// caller said it, which one of theirs it is, and what it says. They pass
    /// something on, or cut the line. Returns the port where they answer for
    /// `port`.
    pub fn between(
        port: u16,
        hands: impl FnMut(bool, usize, Vec<u8>) -> Option<Vec<u8>> + Send + 'static,
    ) -> u16 {
        let door = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let here = door.local_addr().unwrap().port();
        let hands = Arc::new(Mutex::new(hands));
        std::thread::spawn(move || {
            for visitor in door.incoming().flatten() {
                let other = reach(port);
                let ways = [(true, &visitor, &other), (false, &other, &visitor)];
                for (is_caller, from, to) in ways {
                    let (mut from, mut to) = (from.try_clone().unwrap(), to.try_clone().unwrap());
                    let hands = Arc::clone(&hands);
                    std::thread::spawn(move || {
                        for nth in 0.. {
                            let Ok(frame) = read_frame(&mut from, &AtomicUsize::new(usize::MAX))
                            else {
                                // It has said everything.
                                let _ = to.shutdown(Shutdown::Write);
                                return;
                            };
                            let passes = hold(&hands)(is_caller, nth, frame);
                            if passes.is_none_or(|frame| write_frame(&mut to, &frame).is_err()) {
                                break;
                            }
                        }
                        let _ = from.shutdown(Shutdown::Both);
                        let _ = to.shutdown(Shutdown::Both);
                    });
                }
            }
        });
        here
    }

    /// So many who hold the line and say nothing, or something else.
    pub fn crowd(port: u16, count: usize) -> Vec<TcpStream> {
        let join = |nth| {
            let mut one = reach(port);
            if nth % 2 == 0 {
                let _ = write_frame(&mut one, b"hello");
            }
            one
        };
        (0..count).map(join).collect()
    }

    /// How many of them were sent away.
    pub fn sent_away(crowd: &[TcpStream]) -> usize {
        let is_gone = |one: &&TcpStream| {
            let _ = one.set_nonblocking(true);
            match one.peek(&mut [0]) {
                Ok(count) => count == 0,
                Err(error) => error.kind() != ErrorKind::WouldBlock,
            }
        };
        crowd.iter().filter(is_gone).count()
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
        let read = |mut wire: &[u8], longest| read_frame(&mut wire, &AtomicUsize::new(longest));
        assert_eq!(read(&wire, 5).unwrap(), b"hello");
        assert!(read(&wire[..7], 5).is_err());
        assert!(read(&wire, 4).is_err());
    }

    /// Somebody who goes on talking after the last word is not heard, and does
    /// not keep the place of another one.
    #[test]
    fn nothing_is_heard_after_the_last_word() {
        let heard = Arc::new(Mutex::new(Vec::new()));
        let events = Arc::clone(&heard);
        let door = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let mut visitor =
            TcpStream::connect_timeout(&door.local_addr().unwrap(), CONNECT_WITHIN).unwrap();
        let (stream, _) = door.accept().unwrap();
        let calls = Calls::default();
        let listener: Listener = Arc::new(move |event| hold(&events).push(event));
        let line = Line::open(1, &calls);
        line.longest.store(5, Ordering::Relaxed);
        talk(line, || Some(stream), &calls, &listener, Arc::default());

        let count = || hold(&heard).len();
        let until = |so_many| {
            let start = std::time::Instant::now();
            while count() < so_many {
                assert!(start.elapsed() < Duration::from_secs(5));
                std::thread::sleep(Duration::from_millis(5));
            }
        };
        write_frame(&mut visitor, b"hello").unwrap();
        until(1);
        let _ = hold(&calls)[&1].orders.send(Order::Hang);
        // The end of what this side says.
        assert_eq!(visitor.read(&mut [0; 1]).unwrap(), 0);
        while write_frame(&mut visitor, b"again").is_ok() {}
        until(2);
        let heard = hold(&heard);
        assert!(matches!(
            heard[..],
            [Event::Heard { .. }, Event::Closed { call: 1 }]
        ));
    }
}
