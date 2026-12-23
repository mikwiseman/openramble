
import IOSurface

// MARK: - Probe, not to be merged

extension ReedsViewTests {
    func testProbeTheReeds() async throws {
        for place in ["one point", "all of it"] {
            let motion = ReedMotion(size: .capsule)
            let view = ReedsView(motion: motion, phase: .listening) { 0.8 }
                .frame(width: ReedsView.small.width, height: ReedsView.small.height)
            let (window, field) = try show(view)
            if place == "all of it", let screen = NSScreen.main {
                window.setFrameOrigin(NSPoint(x: screen.frame.minX + 40, y: screen.frame.minY + 40)); window.orderFrontRegardless()
            }
            let clock = ScreenClock(of: field)
            var seen: [ObjectIdentifier] = [], times: [String] = []
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 5 {
                if let picture = field.layer?.contents as AnyObject?, seen.last != ObjectIdentifier(picture) {
                    seen.append(ObjectIdentifier(picture))
                    if times.count < 12 { times.append(String(format: "%.2f", CACurrentMediaTime() - start)) }
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            let surface = field.layer?.contents as? IOSurface
            print("PROBE reeds \(place): screen \(NSScreen.main?.frame ?? .zero) window \(window.frame) pictures \(seen.count) at \(times), different \(Set(seen).count), clock \(clock.turns), needs display \(field.needsDisplay), in use \(surface.map { "\($0.isInUse)" } ?? "none")")
            clock.stop()
        }
    }
}
