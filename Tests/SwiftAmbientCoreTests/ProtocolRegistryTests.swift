import XCTest
@testable import SwiftAmbientCore

final class ProtocolRegistryTests: XCTestCase {
    func testLedBlePowerFramesMatchAndroid253() {
        let profile = LedBleFfe0Profile()
        XCTAssertEqual(profile.encodePower(on: true), [0x7E, 0xFF, 0x04, 0x01, 0x00, 0xFF, 0xFF, 0x00, 0xEF])
        XCTAssertEqual(profile.encodePower(on: false), [0x7E, 0xFF, 0x04, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0xEF])
    }

    func testLedBleRgbAndBrightnessMatchAndroid253() {
        let profile = LedBleFfe0Profile()
        XCTAssertEqual(profile.encodeRgb(Rgb(255, 24, 24)), [0x7E, 0xFF, 0x05, 0x03, 0xFF, 0x18, 0x18, 0xFF, 0xEF])
        XCTAssertEqual(profile.encodeBrightness(percent: 50), [0x7E, 0xFF, 0x01, 0x32, 0x00, 0xFF, 0xFF, 0xFF, 0xEF])
        XCTAssertEqual(profile.encodeBrightness(percent: 150), [0x7E, 0xFF, 0x01, 100, 0x00, 0xFF, 0xFF, 0xFF, 0xEF])
    }

    func testHandshakeFrameStructure() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: 2026, month: 12, day: 22, hour: 14, minute: 35) // Tuesday -> dow=3 -> weekIndex=2
        let date = cal.date(from: components)!
        let frame = FrameUtils.buildFfe0Handshake(date: date, calendar: cal)
        XCTAssertEqual(frame.count, 9)
        XCTAssertEqual(frame[0], 0x2A)
        XCTAssertEqual(frame[1], 0x02)
        XCTAssertEqual(frame[6], UInt8((2 << 5) | 14))
        XCTAssertEqual(frame[7], 35)
        XCTAssertEqual(frame[8], 0xAF)
        XCTAssertEqual(FrameUtils.buildFfe0PasswordQuery(), [0x2A, 0x05, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xAF])
    }

    func testSelectCandidatePrioritizesGattOverName() {
        let ffe0 = [DiscoveredGattService(uuid: "0000FFE0-0000-1000-8000-00805F9B34FB")]
        let chosen = ProtocolRegistry.selectCandidate(deviceName: "ELK-BLEDOM", services: ffe0)
        XCTAssertEqual(chosen.id, "ledble_ffe0_v1")
    }
}
