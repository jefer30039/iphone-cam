import XCTest
@testable import iPhoneCam

final class AnnexBTests: XCTestCase {
    func testSingleNAL() {
        let avcc = Data([0, 0, 0, 3, 0x65, 0xAA, 0xBB])
        XCTAssertEqual(AnnexB.fromAVCC(avcc), Data([0, 0, 0, 1, 0x65, 0xAA, 0xBB]))
    }

    func testMultipleNALs() {
        let avcc = Data([0, 0, 0, 2, 0x06, 0x01,
                         0, 0, 0, 3, 0x65, 0xAA, 0xBB])
        XCTAssertEqual(AnnexB.fromAVCC(avcc),
                       Data([0, 0, 0, 1, 0x06, 0x01,
                             0, 0, 0, 1, 0x65, 0xAA, 0xBB]))
    }

    func testTwoByteLengthPrefix() {
        let avcc = Data([0, 2, 0x41, 0x99])
        XCTAssertEqual(AnnexB.fromAVCC(avcc, nalLengthSize: 2), Data([0, 0, 0, 1, 0x41, 0x99]))
    }

    func testLargeNALLength() {
        let payload = Data(repeating: 0x7F, count: 70_000)
        var avcc = Data([0x00, 0x01, 0x11, 0x70]) // 70000 big-endian
        avcc.append(payload)
        XCTAssertEqual(AnnexB.fromAVCC(avcc), Data(AnnexB.startCode) + payload)
    }

    func testWorksOnDataSliceWithNonZeroStartIndex() {
        let buffer = Data([9, 9, 0, 0, 0, 1, 0x41])
        let slice = buffer.dropFirst(2)
        XCTAssertEqual(AnnexB.fromAVCC(slice), Data([0, 0, 0, 1, 0x41]))
    }

    func testTruncatedPayloadReturnsNil() {
        XCTAssertNil(AnnexB.fromAVCC(Data([0, 0, 0, 5, 0x65, 0x01])))
    }

    func testTruncatedLengthReturnsNil() {
        XCTAssertNil(AnnexB.fromAVCC(Data([0, 0, 1])))
    }

    func testInvalidLengthSizeReturnsNil() {
        XCTAssertNil(AnnexB.fromAVCC(Data([0, 1, 0x41]), nalLengthSize: 0))
    }

    func testEmptyInput() {
        XCTAssertEqual(AnnexB.fromAVCC(Data()), Data())
    }

    func testParameterSets() {
        let sps = Data([0x67, 0x64, 0x00, 0x28])
        let pps = Data([0x68, 0xEE])
        XCTAssertEqual(AnnexB.parameterSets([sps, pps]),
                       Data([0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28, 0, 0, 0, 1, 0x68, 0xEE]))
    }

    func testNalTypes() {
        let data = Data([0, 0, 0, 1, 0x67, 0x01,
                         0, 0, 1, 0x68, 0x02,
                         0, 0, 0, 1, 0x65, 0x03])
        XCTAssertEqual(AnnexB.nalTypes(in: data), [7, 8, 5])
    }
}
