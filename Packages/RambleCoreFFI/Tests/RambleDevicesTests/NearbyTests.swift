import DictationCore
import Foundation
import Network
import XCTest

@testable import RambleDevices

/// The real connection, on this computer. Bonjour is told by hand, because a
/// machine that runs tests may not let it out.
@MainActor
final class NearbyTests: XCTestCase {
    func testOnlyAnAddressAtHomeIsLocal() throws {
        func isLocal(_ address: String) throws -> Bool {
            Nearby.isLocal(.hostPort(host: .ipv4(try XCTUnwrap(IPv4Address(address))), port: 1))
        }
        for near in ["192.168.1.7", "10.0.0.3", "172.16.4.4", "172.31.0.1", "169.254.1.1", "127.0.0.1"] {
            XCTAssertTrue(try isLocal(near), near)
        }
        for far in ["8.8.8.8", "172.32.0.1", "100.64.0.1", "0.0.0.0", "192.169.0.1"] {
            XCTAssertFalse(try isLocal(far), far)
        }
        XCTAssertFalse(Nearby.isLocal(.hostPort(host: "example.com", port: 1)))
        XCTAssertFalse(Nearby.isLocal(.hostPort(host: .ipv6(.loopback), port: 1)))
        XCTAssertFalse(Nearby.isLocal(nil))
    }

    func testFramesOfEverySizeGoBothWaysAndHangingUpEndsBoth() async throws {
        var heard: [String] = []
        var events: [DeviceEvent] = []
        var answerer: Nearby?
        let sizes = [0, 5, 300_000]
        let door = try Nearby { event in
            switch event {
            case let .called(call): answerer?.wait(call, seconds: 10, longest: 300_000)
            case let .heard(call, frame): answerer?.send(call, frame: Data(frame.reversed()))
            default: break
            }
            events.append(event)
        }
        answerer = door
        var caller: Nearby?
        let visitor = try Nearby { event in
            switch event {
            case let .heard(_, frame):
                heard.append("\(frame.count) \(frame.first ?? 0)")
                if heard.count == sizes.count { caller?.hang(-1) }
            case .closed(-1): heard.append("closed")
            default: break
            }
        }
        caller = visitor
        defer {
            door.close()
            visitor.close()
        }
        try await until { door.isOpen }
        visitor.find(door, saying: ["i": "there"])
        visitor.call(-1, name: "there")
        visitor.wait(-1, seconds: 10, longest: 300_000)
        for size in sizes { visitor.send(-1, frame: Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })) }
        try await until { heard.last == "closed" }
        XCTAssertEqual(heard, ["0 0", "5 4", "300000 \(299_999 & 0xff)", "closed"])
        try await until { events.contains(.closed(1)) }
        XCTAssertTrue(events.contains(.called(1)))
    }

    /// A device that nobody has allowed a longer frame gets no more than its
    /// length read.
    func testAFrameLongerThanAllowedEndsTheCall() async throws {
        var events: [DeviceEvent] = []
        var answerer: Nearby?
        let door = try Nearby { event in
            if case let .called(call) = event { answerer?.wait(call, seconds: 10, longest: 4) }
            events.append(event)
        }
        answerer = door
        let visitor = try Nearby { _ in }
        defer {
            door.close()
            visitor.close()
        }
        try await until { door.isOpen }
        visitor.find(door, saying: ["i": "there"])
        visitor.call(-1, name: "there")
        visitor.send(-1, frame: Data([1, 2, 3, 4]))
        visitor.send(-1, frame: Data([1, 2, 3, 4, 5]))
        try await until { events.contains(.closed(1)) }
        XCTAssertEqual(events.filter { if case .heard = $0 { true } else { false } }, [.heard(1, frame: Data([1, 2, 3, 4]))])
    }

    func testAnUnknownNameIsACallThatEnds() async throws {
        var events: [DeviceEvent] = []
        let nearby = try Nearby { events.append($0) }
        defer { nearby.close() }
        nearby.call(-1, name: "nobody")
        XCTAssertFalse(events.contains(.closed(-1)), "not before the call is made")
        try await until { events.contains(.closed(-1)) }
    }

    private func until(_ isSo: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !isSo() {
            guard ContinuousClock.now < end else { return XCTFail("it never came") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
