import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import MotionLabCore

@Suite("Motion path generator")
struct MotionPathGeneratorTests {
    private let bounds = CGRect(x: 100, y: 100, width: 400, height: 300)

    @Test func stepCountAndEndpoint() {
        var rng = SeededRandomGenerator(seed: 1)
        let end = CGPoint(x: 400, y: 300)
        let path = MotionPathGenerator.path(from: CGPoint(x: 150, y: 150), to: end, pattern: .straight,
                                            duration: 0.5, stepRate: 60, bounds: bounds, using: &rng)
        #expect(path.count == 30)
        #expect(path.last == end)
    }

    @Test func straightPathIsCollinearAndMonotonic() {
        var rng = SeededRandomGenerator(seed: 2)
        let start = CGPoint(x: 120, y: 120)
        let end = CGPoint(x: 420, y: 320)
        let path = MotionPathGenerator.path(from: start, to: end, pattern: .straight, duration: 1,
                                            bounds: bounds, using: &rng)
        var previousX = start.x
        for point in path {
            // On the line from start to end: (y - 120) / (x - 120) == 200 / 300
            #expect(abs((point.y - start.y) * 300 - (point.x - start.x) * 200) < 0.001)
            #expect(point.x >= previousX)
            previousX = point.x
        }
    }

    @Test func curvedPathDeviatesFromStraightLineAndStaysInBounds() {
        var rng = SeededRandomGenerator(seed: 3)
        let start = CGPoint(x: 150, y: 250)
        let end = CGPoint(x: 450, y: 250)
        let path = MotionPathGenerator.path(from: start, to: end, pattern: .curved, duration: 1,
                                            bounds: bounds, using: &rng)
        let maxDeviation = path.map { abs($0.y - 250) }.max() ?? 0
        #expect(maxDeviation > 5, "curved movement should bend away from the straight line")
        for point in path {
            #expect(bounds.insetBy(dx: -0.001, dy: -0.001).contains(point), "\(point) outside bounds")
        }
        #expect(path.last == end)
    }

    @Test func deterministicForSameSeed() {
        var a = SeededRandomGenerator(seed: 99)
        var b = SeededRandomGenerator(seed: 99)
        let p1 = MotionPathGenerator.path(from: .zero, to: CGPoint(x: 300, y: 200), pattern: .curved,
                                          duration: 0.3, bounds: nil, using: &a)
        let p2 = MotionPathGenerator.path(from: .zero, to: CGPoint(x: 300, y: 200), pattern: .curved,
                                          duration: 0.3, bounds: nil, using: &b)
        #expect(p1 == p2)
    }

    @Test func endOutsideBoundsIsClamped() {
        var rng = SeededRandomGenerator(seed: 4)
        let path = MotionPathGenerator.path(from: CGPoint(x: 200, y: 200), to: CGPoint(x: 5_000, y: -50),
                                            pattern: .straight, duration: 0.2, bounds: bounds, using: &rng)
        #expect(path.last == CGPoint(x: bounds.maxX, y: bounds.minY))
    }

    @Test func randomPointInsideRect() {
        var rng = SeededRandomGenerator(seed: 5)
        for _ in 0..<500 {
            let point = MotionPathGenerator.randomPoint(in: bounds, using: &rng)
            #expect(bounds.insetBy(dx: -0.001, dy: -0.001).contains(point))
        }
    }

    @Test func movementBoundsFallsBackWhenInsetTooLarge() {
        let window = CGRect(x: 0, y: 0, width: 100, height: 80)
        #expect(MotionPathGenerator.movementBounds(window: window, inset: 10) == CGRect(x: 10, y: 10, width: 80, height: 60))
        #expect(MotionPathGenerator.movementBounds(window: window, inset: 60) == window)
    }

    @Test func minimumTwoSteps() {
        var rng = SeededRandomGenerator(seed: 6)
        let path = MotionPathGenerator.path(from: .zero, to: CGPoint(x: 10, y: 10), pattern: .straight,
                                            duration: 0, bounds: nil, using: &rng)
        #expect(path.count == 2)
    }
}
