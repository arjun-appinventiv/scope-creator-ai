import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// SplitMix64: a small, fast, seedable generator so tests are deterministic.
public struct SeededRandomGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Produces the sequence of pointer positions for one movement.
public enum MotionPathGenerator {
    /// Default pointer update rate in events per second.
    public static let defaultStepRate: Double = 60

    /// Returns the points to visit, excluding `start` and ending exactly at `end`
    /// (after clamping into `bounds`). Timing uses an ease-in-out curve.
    public static func path(
        from start: CGPoint,
        to end: CGPoint,
        pattern: MovementPattern,
        duration: TimeInterval,
        stepRate: Double = defaultStepRate,
        bounds: CGRect? = nil,
        using rng: inout some RandomNumberGenerator
    ) -> [CGPoint] {
        let steps = max(2, Int((max(0, duration) * max(1, stepRate)).rounded()))
        let p0 = start
        let p3 = clamp(end, to: bounds)

        let dx = p3.x - p0.x
        let dy = p3.y - p0.y
        let length = (dx * dx + dy * dy).squareRoot()

        // Control points for the curved pattern: offset perpendicular to the straight line.
        var c1 = p0
        var c2 = p3
        if pattern == .curved, length > 1 {
            let nx = -dy / length
            let ny = dx / length
            let side: CGFloat = Bool.random(using: &rng) ? 1 : -1
            let bend1 = CGFloat(Double.random(in: 0.12...0.35, using: &rng)) * length * side
            let bend2 = CGFloat(Double.random(in: 0.05...0.30, using: &rng)) * length * side
            c1 = CGPoint(x: p0.x + dx * 0.3 + nx * bend1, y: p0.y + dy * 0.3 + ny * bend1)
            c2 = CGPoint(x: p0.x + dx * 0.7 + nx * bend2, y: p0.y + dy * 0.7 + ny * bend2)
        }

        var points: [CGPoint] = []
        points.reserveCapacity(steps)
        for index in 1...steps {
            let t = easeInOut(Double(index) / Double(steps))
            let point: CGPoint
            switch pattern {
            case .straight:
                point = CGPoint(x: p0.x + dx * CGFloat(t), y: p0.y + dy * CGFloat(t))
            case .curved:
                point = cubicBezier(p0, c1, c2, p3, t: CGFloat(t))
            }
            points.append(clamp(point, to: bounds))
        }
        points[points.count - 1] = p3
        return points
    }

    /// A uniformly random point inside `rect`.
    public static func randomPoint(in rect: CGRect, using rng: inout some RandomNumberGenerator) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return CGPoint(x: rect.midX, y: rect.midY) }
        return CGPoint(
            x: CGFloat(Double.random(in: Double(rect.minX)...Double(rect.maxX), using: &rng)),
            y: CGFloat(Double.random(in: Double(rect.minY)...Double(rect.maxY), using: &rng))
        )
    }

    /// The region movements are confined to: the window inset by `inset`, or the whole window
    /// if the inset would leave nothing.
    public static func movementBounds(window: CGRect, inset: Double) -> CGRect {
        let insetRect = window.insetBy(dx: CGFloat(inset), dy: CGFloat(inset))
        return (insetRect.isNull || insetRect.width < 1 || insetRect.height < 1) ? window : insetRect
    }

    public static func clamp(_ point: CGPoint, to bounds: CGRect?) -> CGPoint {
        guard let bounds, !bounds.isNull else { return point }
        return CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                       y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func cubicBezier(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                       y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
    }
}
