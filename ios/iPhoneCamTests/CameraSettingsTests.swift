import XCTest
@testable import iPhoneCam

final class CameraSettingsTests: XCTestCase {
    private let capabilities = CameraCapabilities(lenses: [.wide, .front], maxZoom: 5, hasTorch: true, exposureRange: -3...3)

    func testClampsToCapabilities() {
        let settings = CameraSettings(lens: .wide, zoom: 50, torch: true, locked: true, exposure: -9)
        XCTAssertEqual(settings.clamped(to: capabilities),
                       CameraSettings(lens: .wide, zoom: 5, torch: true, locked: true, exposure: -3))
        XCTAssertEqual(CameraSettings(zoom: 0).clamped(to: capabilities).zoom, 1)
    }

    func testTorchIsOffWithoutTorch() {
        XCTAssertFalse(CameraSettings(torch: true).clamped(to: CameraCapabilities()).torch)
    }

    func testThermalPolicyHasHysteresis() {
        XCTAssertTrue(ThermalPolicy.shouldReduce(.serious, currentlyReduced: false))
        XCTAssertTrue(ThermalPolicy.shouldReduce(.critical, currentlyReduced: false))
        XCTAssertTrue(ThermalPolicy.shouldReduce(.fair, currentlyReduced: true))
        XCTAssertFalse(ThermalPolicy.shouldReduce(.fair, currentlyReduced: false))
        XCTAssertFalse(ThermalPolicy.shouldReduce(.nominal, currentlyReduced: true))
    }
}
