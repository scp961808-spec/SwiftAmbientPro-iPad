import XCTest
@testable import SwiftAmbientCore

final class EffectsEngineTests: XCTestCase {
    func testNoBlackoutAcrossCatalog() {
        for effect in AmbientCatalog.effects {
            for step in 0...20 {
                let phase = Double(step) / 20.0
                let (_, env) = effect.evaluate(phaseRaw: phase)
                XCTAssertGreaterThanOrEqual(env, 0.22, "Effect \(effect.id) hit blackout at phase \(phase)")
                XCTAssertLessThanOrEqual(env, 1.0)
            }
        }
    }

    func testNightModeCapsBrightness() {
        let engine = EffectsEngine(effect: AmbientCatalog.defaultEffect)
        engine.setNightMode(true)
        let frame = engine.step(monotonicSeconds: 10.0, maxBrightnessPercent: 100, hourOfDay: 22)
        XCTAssertLessThanOrEqual(frame.logicalBrightness, 0.341)
    }
}
