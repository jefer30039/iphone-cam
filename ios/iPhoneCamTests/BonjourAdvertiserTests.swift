import XCTest
@testable import iPhoneCam

final class BonjourAdvertiserTests: XCTestCase {
    func testPublishesEveryServiceType() {
        let advertiser = BonjourAdvertiser()
        defer { advertiser.stop() }
        var published: Set<String> = []
        let done = expectation(description: "anunciado")
        advertiser.onPublished = { type in
            published.insert(type.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            if published == Set(BonjourAdvertiser.serviceTypes) { done.fulfill() }
        }
        advertiser.start(port: 5000)
        wait(for: [done], timeout: 10)
    }
}
