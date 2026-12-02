import LocalASR
import MachO
import XCTest

/// The app recognizes speech with OpenRamble's own statically linked engine
/// (`ore`) and embeds no third-party inference framework.
final class RuntimeBindingTests: XCTestCase {
    func testTheAppShipsOwnEngineWithoutThirdPartyRuntimeFramework() {
        XCTAssertTrue(LocalTranscriber.shippingEngine() is OreAdapter)
        let count = _dyld_image_count()
        for index in 0..<count {
            guard let name = _dyld_get_image_name(index) else { continue }
            let path = String(cString: name)
            XCTAssertFalse(path.contains("CTranscribe"), "retired runtime framework still loaded: \(path)")
        }
    }
}
