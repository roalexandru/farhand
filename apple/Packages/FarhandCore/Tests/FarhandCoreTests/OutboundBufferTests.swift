import Foundation
import XCTest
@testable import FarhandCore

final class OutboundBufferTests: XCTestCase {
    func testDrainsInOrderAndEmpties() {
        var b = OutboundBuffer()
        b.append(Data([1])); b.append(Data([2]))
        XCTAssertEqual(b.drain(), [Data([1]), Data([2])])
        XCTAssertEqual(b.count, 0)
        XCTAssertEqual(b.drain(), [])
    }

    func testDropsStaleFrames() {
        var b = OutboundBuffer()
        let t0 = Date()
        b.append(Data([1]), now: t0)
        b.append(Data([2]), now: t0.addingTimeInterval(8))
        XCTAssertEqual(b.drain(now: t0.addingTimeInterval(12)), [Data([2])], "older than 10 s is dropped")
    }

    func testBoundedKeepsNewest() {
        var b = OutboundBuffer()
        b.maxCount = 3
        for i in 0..<5 { b.append(Data([UInt8(i)])) }
        XCTAssertEqual(b.drain(), [Data([2]), Data([3]), Data([4])])
    }
}
