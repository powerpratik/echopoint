import CoreGraphics
import Testing
@testable import SonarCore

@Suite struct RestClickTests {
    let button = CGRect(x: 100, y: 100, width: 80, height: 30), other = CGRect(x: 300, y: 100, width: 80, height: 30)
    /// Plays (seconds, target, moving) steps at 120 Hz and returns when it clicked.
    func clicks(_ steps: [(Double, CGRect?, Bool)]) -> [Double] {
        var c = RestClick(), now = 0.0, out: [Double] = []
        for (seconds, target, moving) in steps {
            for _ in 0..<Int(seconds * 120) {
                let p = target.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
                if c.update(target: target, pointer: p, moving: moving, now: now) { out.append(now) }
                now += 1 / 120.0
            }
        }
        return out
    }
    @Test func restingClicksOnceAfterTheWait() {
        let c = clicks([(0.5, button, true), (4, button, false)])
        #expect(c.count == 1); #expect(abs((c.first ?? 0) - 1.4) < 0.03, "\(c)")
    }
    @Test func movingStartsTheCountOver() { #expect(clicks([(0.7, button, false), (0.1, button, true), (0.7, button, false)]).isEmpty) }
    @Test func nothingHappensAwayFromButtons() { #expect(clicks([(3, nil, false)]).isEmpty) }
    @Test func comingBackClicksAgain() { #expect(clicks([(1.2, button, false), (0.2, nil, true), (1.2, button, false)]).count == 2) }
    @Test func eachButtonGetsItsOwnCount() { #expect(clicks([(0.6, button, false), (0.6, other, false)]).isEmpty) }
}
