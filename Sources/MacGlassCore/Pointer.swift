import CoreGraphics
import Foundation

/// Where the pointer goes on the Mac for a position on the iPad (0...1 across the picture, beyond it in the margin around it).
public enum PointerPlace {
    /// The unlimited position, which keeps moving while the pointer pushes against an edge.
    public static func wanted(x: Double, y: Double, in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
    }

    /// The last points before an edge count as the edge itself, because that is where the Dock, the menu bar and hot
    /// corners react. The far edges stay just inside the display.
    public static func limited(_ p: CGPoint, to bounds: CGRect, snap: Double = 2) -> CGPoint {
        func limit(_ v: Double, _ low: Double, _ high: Double) -> Double { v < low + snap ? low : v > high - snap ? high - 0.25 : v }
        return CGPoint(x: limit(p.x, bounds.minX, bounds.maxX), y: limit(p.y, bounds.minY, bounds.maxY))
    }

    public static func isAtBottom(_ p: CGPoint, of bounds: CGRect) -> Bool { p.y >= bounds.maxY - 0.5 }
}

/// Counts consecutive clicks the way macOS does, so double and triple clicks behave natively.
public struct ClickCounter {
    public var interval: Double
    public var slop: Double
    private var last: (button: Int, x: Double, y: Double, at: Double, count: Int)?

    public init(interval: Double, slop: Double = 5) { self.interval = interval; self.slop = slop }

    public mutating func press(button: Int, x: Double, y: Double, at: Double) -> Int {
        var count = 1
        if let l = last, l.button == button, at - l.at <= interval, abs(x - l.x) <= slop, abs(y - l.y) <= slop {
            count = l.count + 1
        }
        last = (button, x, y, at, count)
        return count
    }
}

public struct ScrollStep: Equatable {
    public enum Phase: Int { case none = 0, began = 1, changed = 2, ended = 4 }
    public enum Momentum: Int { case none = 0, began = 1, changed = 2, ended = 3 }
    public var dx: Double
    public var dy: Double
    public var phase: Phase
    public var momentum: Momentum
}

/// Rebuilds a real trackpad gesture (begin, move, end, momentum) from bare wheel deltas.
///
/// Mac apps only scroll smoothly and rubber-band at the edges when those phases are present. If the
/// iPad already sends its own decaying momentum, the speed at the end is near zero and none is added.
public final class ScrollSynthesizer {
    public struct Config {
        public var gestureTimeout = 0.055
        public var momentumThreshold = 140.0
        public var stopSpeed = 10.0
        public var timeConstant = 0.325
        public init() {}
    }

    private enum State { case idle, gesture, momentum(started: Bool) }
    private var state = State.idle
    private var samples: [(at: Double, dx: Double, dy: Double)] = []
    private var velocity = (x: 0.0, y: 0.0)
    private var lastTick = 0.0
    private let config: Config

    public init(config: Config = Config()) { self.config = config }

    public var isActive: Bool { if case .idle = state { return false } else { return true } }

    public func feed(dx: Double, dy: Double, at now: Double) -> [ScrollStep] {
        var out: [ScrollStep] = []
        if case .momentum(let started) = state {
            if started { out.append(ScrollStep(dx: 0, dy: 0, phase: .none, momentum: .ended)) }
            state = .idle
        }
        if case .idle = state {
            samples = []
            state = .gesture
            out.append(ScrollStep(dx: dx, dy: dy, phase: .began, momentum: .none))
        } else {
            out.append(ScrollStep(dx: dx, dy: dy, phase: .changed, momentum: .none))
        }
        samples.append((now, dx, dy))
        samples.removeAll { now - $0.at > 0.1 }
        return out
    }

    /// Call at display rate while `isActive`.
    public func tick(at now: Double) -> [ScrollStep] {
        switch state {
        case .idle:
            return []
        case .gesture:
            guard let last = samples.last, now - last.at > config.gestureTimeout else { return [] }
            velocity = releaseVelocity()
            lastTick = now
            state = hypot(velocity.x, velocity.y) > config.momentumThreshold ? .momentum(started: false) : .idle
            return [ScrollStep(dx: 0, dy: 0, phase: .ended, momentum: .none)]
        case .momentum(let started):
            let dt = min(0.05, max(0, now - lastTick))
            lastTick = now
            let decay = exp(-dt / config.timeConstant)
            // Exact integral of the decaying speed over this step.
            let travel = config.timeConstant * (1 - decay)
            let step = (x: velocity.x * travel, y: velocity.y * travel)
            velocity = (velocity.x * decay, velocity.y * decay)
            if hypot(velocity.x, velocity.y) < config.stopSpeed {
                state = .idle
                return started ? [ScrollStep(dx: step.x, dy: step.y, phase: .none, momentum: .ended)] : []
            }
            state = .momentum(started: true)
            return [ScrollStep(dx: step.x, dy: step.y, phase: .none, momentum: started ? .changed : .began)]
        }
    }

    /// Stops at once, e.g. when the user clicks while the page is still gliding.
    public func cancel() -> [ScrollStep] {
        defer { state = .idle; samples = [] }
        switch state {
        case .idle, .momentum(started: false): return []
        case .gesture: return [ScrollStep(dx: 0, dy: 0, phase: .ended, momentum: .none)]
        case .momentum: return [ScrollStep(dx: 0, dy: 0, phase: .none, momentum: .ended)]
        }
    }

    private func releaseVelocity() -> (x: Double, y: Double) {
        guard let first = samples.first, let last = samples.last, samples.count >= 3, last.at > first.at else { return (0, 0) }
        // The first sample's movement happened before the measured time span.
        let moved = samples.dropFirst().reduce((0.0, 0.0)) { ($0.0 + $1.dx, $0.1 + $1.dy) }
        let span = last.at - first.at
        // A finger that slowed down before lifting must not be flung at its earlier speed.
        let recent = samples.suffix(3), recentSpan = max(0.001, last.at - recent.first!.at)
        let latest = recent.dropFirst().reduce((0.0, 0.0)) { ($0.0 + $1.dx, $0.1 + $1.dy) }
        func pace(_ average: Double, _ now: Double) -> Double {
            average * now <= 0 ? 0 : average.sign == .minus ? max(average, now) : min(average, now)
        }
        return (pace(moved.0 / span, latest.0 / recentSpan), pace(moved.1 / span, latest.1 / recentSpan))
    }
}
