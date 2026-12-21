import XCTest
@testable import iPhoneCam

/// Verifica que el Info.plist generado por XcodeGen tenga los permisos que la app necesita.
final class InfoPlistTests: XCTestCase {
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    func testCameraUsageDescriptionPresent() {
        XCTAssertNotNil(info["NSCameraUsageDescription"] as? String)
    }

    func testLocalNetworkUsageDescriptionPresent() {
        XCTAssertNotNil(info["NSLocalNetworkUsageDescription"] as? String)
    }

    func testBonjourServiceDeclared() {
        let services = info["NSBonjourServices"] as? [String] ?? []
        XCTAssertTrue(Set(services).isSuperset(of: BonjourAdvertiser.serviceTypes))
    }
}
