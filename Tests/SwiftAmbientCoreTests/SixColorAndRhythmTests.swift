import XCTest
@testable import SwiftAmbientCore

final class SixColorAndRhythmTests: XCTestCase {
    func testSixColorPaletteExactValues() {
        let p = SixColorMusicPalette()
        XCTAssertEqual(p.bassKick, Rgb(255, 24, 24))
        XCTAssertEqual(p.bassSustain, Rgb(255, 110, 0))
        XCTAssertEqual(p.lowMidRhythm, Rgb(255, 185, 0))
        XCTAssertEqual(p.vocalMid, Rgb(0, 210, 175))
        XCTAssertEqual(p.highPercussion, Rgb(120, 150, 255))
        XCTAssertEqual(p.silenceRest, Rgb(255, 0, 0))
    }

    func testBassPriorityOverHighs() {
        let p = SixColorMusicPalette()
        let (slot, color) = p.resolve(bass: 0.7, mid: 0.4, high: 0.9, beatOnset: true, isSilent: false)
        XCTAssertEqual(slot, .bassKick)
        XCTAssertEqual(color, p.bassKick)
    }

    func testSilenceMapsToRestColor() {
        let p = SixColorMusicPalette()
        let (slot, color) = p.resolve(bass: 0.8, mid: 0.8, high: 0.8, beatOnset: true, isSilent: true)
        XCTAssertEqual(slot, .silenceRest)
        XCTAssertEqual(color, Rgb(255, 0, 0))
    }
}
