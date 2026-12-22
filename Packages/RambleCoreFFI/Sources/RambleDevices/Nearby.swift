#if canImport(Network)
import Foundation
import Network

/// The other devices of this person, on the same network and nowhere else.
///
/// The one file of the Mac and iPhone apps that talks to them, and
/// `scripts/check-network-surface.sh` knows it by name. It says over Bonjour
/// that Ramble is here, finds the others, and carries frames between two
/// devices. What the frames say, who is known and what is shared is decided by
/// `core/ramble-sync`, which has no network access of its own.
///
/// Three things hold here. Nothing is opened before the person adds a first
/// device. Only addresses of the local network are called or answered. And no
/// frame is ever written in a log.
@MainActor
public final class Nearby: DevicesNetwork {
    private nonisolated static let service = "_ramble-sync._tcp"
    private nonisolated static let connectWithin = 4
    fileprivate nonisolated static let answerWithin = 10.0
    /// Enough for a household. A stranger who opens many gets fewer: the circle
    /// cuts one off when there are too many that it does not know.
    private nonisolated static let mostAtOnce = 8
    /// And no more than ten in a second, however often they come.
    private nonisolated static let betweenVisitors: Duration = .milliseconds(100)

    private let tell: @MainActor (DeviceEvent) -> Void
    private let door: NWListener
    private let browser: NWBrowser
    private var found: [String: NWEndpoint] = [:]
    private var lines: [Int64: Line] = [:]
    private var visitors: Set<Int64> = []
    private var lastVisitor: Int64 = 0
    private var lastVisit: ContinuousClock.Instant?
    private var isClosed = false

    /// Opens a door on the local network and looks for the others.
    public init(tell: @escaping @MainActor (DeviceEvent) -> Void) throws {
        self.tell = tell
        door = try NWListener(using: Self.local())
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: "local."), using: Self.local())
        door.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .failed = state { self?.say(.noNetwork) }
            }
        }
        door.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                self.welcome(connection)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.browser(is: state) }
        }
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            MainActor.assumeIsolated { changes.forEach { self?.browser(found: $0) } }
        }
        door.start(queue: .main)
        browser.start(queue: .main)
    }

    /// TCP on the local network: no mobile connection, and only the addresses
    /// that `isLocal` can tell.
    private static func local() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = connectWithin
        let parameters = NWParameters(tls: nil, tcp: tcp)
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    /// An address at home or at work, not on the internet.
    nonisolated static func isLocal(_ endpoint: NWEndpoint?) -> Bool {
        guard case let .hostPort(.ipv4(address), _) = endpoint else { return false }
        let part = [UInt8](address.rawValue)
        guard part.count == 4 else { return false }
        return switch (part[0], part[1]) {
        case (10, _), (127, _), (172, 16...31), (192, 168), (169, 254): true
        default: false
        }
    }

    // MARK: - What the circle asks for

    public func announce(_ text: [String: String]) {
        door.service = NWListener.Service(
            name: text["i"], type: Self.service, domain: "local.", txtRecord: NWTXTRecord(text)
        )
    }

    public func call(_ call: Int64, name: String) {
        guard let endpoint = found[name] else {
            // Later: what one event comes to is carried out before the next one.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.say(.closed(call)) }
            }
            return
        }
        talk(call, over: NWConnection(to: endpoint, using: Self.local()))
    }

    public func send(_ call: Int64, frame: Data) { lines[call]?.send(frame) }

    public func wait(_ call: Int64, seconds: Double, longest: Int) { lines[call]?.wait(seconds, longest: longest) }

    public func hang(_ call: Int64) { lines[call]?.hang() }

    public func cut(_ call: Int64) { lines[call]?.end() }

    public func close() {
        isClosed = true
        door.cancel()
        browser.cancel()
        let open = lines.values
        lines = [:]
        open.forEach { $0.end() }
    }

    // MARK: - What happens

    private func say(_ event: DeviceEvent) {
        if !isClosed { tell(event) }
    }

    private func browser(is state: NWBrowser.State) {
        switch state {
        case .ready:
            say(.permission(true))
        case .waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))):
            // The person has not allowed the local network, or not yet. The
            // browser goes on by itself once they do.
            say(.permission(false))
        case .failed:
            say(.noNetwork)
        default:
            break
        }
    }

    private func browser(found change: NWBrowser.Result.Change) {
        switch change {
        case let .added(result), let .changed(_, result, _):
            guard case let .service(name, _, _, _) = result.endpoint,
                  case let .bonjour(text) = result.metadata else { return }
            found[name] = result.endpoint
            say(.found(name: name, text: text.dictionary))
        case let .removed(result):
            guard case let .service(name, _, _, _) = result.endpoint else { return }
            found[name] = nil
            say(.gone(name: name))
        default:
            break
        }
    }

    private func welcome(_ connection: NWConnection) {
        guard !isClosed, Self.isLocal(connection.endpoint), visitors.count < Self.mostAtOnce else {
            return connection.cancel()
        }
        let now = ContinuousClock.now
        if let lastVisit, now - lastVisit < Self.betweenVisitors { return connection.cancel() }
        lastVisit = now
        lastVisitor += 1
        let call = lastVisitor
        visitors.insert(call)
        talk(call, over: connection)
        say(.called(call))
    }

    private func talk(_ call: Int64, over connection: NWConnection) {
        lines[call] = Line(connection) { [weak self] frame in
            self?.say(.heard(call, frame: frame))
        } ended: { [weak self] in
            guard let self else { return }
            lines[call] = nil
            visitors.remove(call)
            say(.closed(call))
        }
    }

    /// What Bonjour would say of `other`, on the same computer.
    func find(_ other: Nearby, saying text: [String: String]) {
        guard let port = other.door.port, let name = text["i"] else { return }
        found[name] = .hostPort(host: .ipv4(.loopback), port: port)
        say(.found(name: name, text: text))
    }

    var isOpen: Bool { door.port != nil && door.state == .ready }
}

/// One connection: frames both ways, each with its length in front.
@MainActor
private final class Line {
    private let connection: NWConnection
    private let heard: @MainActor (Data) -> Void
    private var ended: (@MainActor () -> Void)?
    /// What is ordered before the other device answers. Nothing is said before
    /// its address is known to be a local one.
    private var early: [@MainActor () -> Void]? = []
    private var patience = Nearby.answerWithin
    /// The most bytes the next frame may have. `wait` says so.
    private var longest = 0
    /// The last word is said, and nothing is heard any more.
    private var isOver = false
    private var clock: Task<Void, Never>?

    init(_ connection: NWConnection, heard: @escaping @MainActor (Data) -> Void, ended: @escaping @MainActor () -> Void) {
        self.connection = connection
        self.heard = heard
        self.ended = ended
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connection(is: state) }
        }
        connection.start(queue: .main)
        rest()
    }

    private func connection(is state: NWConnection.State) {
        switch state {
        case .ready:
            guard Nearby.isLocal(connection.currentPath?.remoteEndpoint ?? connection.endpoint) else { return end() }
            let orders = early ?? []
            early = nil
            listen()
            orders.forEach { $0() }
        // A connection that waits for a better network is one that is not there.
        case .failed, .waiting, .cancelled:
            end()
        default:
            break
        }
    }

    private func order(_ work: @escaping @MainActor () -> Void) {
        rest()
        if early == nil { work() } else { early?.append(work) }
    }

    func send(_ frame: Data) {
        order { [weak self] in
            var framed = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
            framed.append(frame)
            self?.connection.send(content: framed, completion: .contentProcessed { error in
                MainActor.assumeIsolated { if error != nil { self?.end() } }
            })
        }
    }

    func wait(_ seconds: Double, longest: Int) {
        patience = seconds
        self.longest = longest
        rest()
    }

    /// Says that nothing more comes. The other device closes its side when it
    /// has read everything. One that does not is not waited for.
    func hang() {
        isOver = true
        patience = Nearby.answerWithin
        order { [weak self] in
            self?.connection.send(
                content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in }
            )
        }
    }

    func end() {
        guard let ended else { return }
        self.ended = nil
        clock?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        ended()
    }

    /// Ends the call when nothing is ordered for too long.
    private func rest() {
        clock?.cancel()
        clock = Task { [weak self, patience] in
            try? await Task.sleep(for: .seconds(patience))
            if !Task.isCancelled { self?.end() }
        }
    }

    // MARK: - Reading

    private func listen() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            MainActor.assumeIsolated {
                guard let self, self.ended != nil else { return }
                guard let head, head.count == 4 else { return self.end() }
                let length = head.reduce(0) { $0 << 8 | Int($1) }
                guard length <= self.longest, !self.isOver else { return self.end() }
                self.read(length, into: Data())
            }
        }
    }

    /// Grows as the bytes come, so a length alone takes no memory.
    private func read(_ length: Int, into frame: Data) {
        guard frame.count < length else {
            heard(frame)
            return listen()
        }
        let most = min(64 * 1024, length - frame.count)
        connection.receive(minimumIncompleteLength: 1, maximumLength: most) { [weak self] piece, _, _, _ in
            MainActor.assumeIsolated {
                guard let self, self.ended != nil else { return }
                guard let piece, !piece.isEmpty else { return self.end() }
                self.read(length, into: frame + piece)
            }
        }
    }
}
#endif
