import Foundation

/// Decides when the next frame may be encoded and how many bits it may use.
///
/// The rule is "never queue": a frame is only encoded when earlier ones have really arrived on the
/// iPad, so a slow network lowers the frame rate and quality but does not build up delay.
public final class FramePacer {
    public struct Config {
        public var minBitrate = 1_500_000.0
        public var maxBitrate = 100_000_000.0
        public var startBitrate = 40_000_000.0
        public var frameInterval = 1.0 / 60.0
        public init() {}
    }

    private struct Sent { let seq: UInt32; let bytes: Int; let at: Double }

    public private(set) var bitrate: Double
    /// Fastest recent round trip including decode; everything above it is queueing.
    public private(set) var baseDelay = 0.02
    /// How late two thirds of the recent frames were at least. Not the average, because an iPad's radio leaves the
    /// channel for ~140 ms about twice a second: that delays some frames badly, while a full link delays nearly all.
    public private(set) var queueDelay = 0.0
    public private(set) var lastDelay = 0.0
    /// Somebody is only watching: keep sending through short pauses, because the iPad holds pictures back to bridge them.
    public var steady = false

    private let config: Config
    /// Rate that is taken for granted until the link proves otherwise.
    private var start: Double
    private var inflight: [Sent] = []
    private var delayWindow: [(at: Double, delay: Double)] = []
    private var lateness: [(at: Double, excess: Double)] = []
    private var bytesWindow: [(at: Double, bytes: Int)] = []
    private var lastDecrease = -Double.infinity
    private var lastIncrease = -Double.infinity
    private var calmSince: Double?
    /// The rate at which the link was last found to be full.
    private var ceiling = Double.infinity

    public init(config: Config = Config()) {
        self.config = config
        start = config.startBitrate
        bitrate = config.startBitrate
    }

    /// A larger picture needs more bits for the same quality. A rate already lowered by a slow link stays as it is.
    public func prepare(pixels: Int) {
        let next = config.startBitrate * min(1.6, max(1, Double(pixels) / 3_700_000))
        if bitrate >= start { bitrate = max(bitrate, next) }
        start = next
    }

    public var inflightCount: Int { inflight.count }

    private var congested: Bool { lateness.count >= 8 && queueDelay > 0.030 }

    /// On a good link a few extra frames under way carry the picture through short pauses; on a full one they would only add delay.
    public var maxInflight: Int {
        let ahead = queueDelay < 0.012 ? baseDelay + (steady ? 0.14 : 0.05) : baseDelay
        return min(12, max(2, Int((ahead / config.frameInterval).rounded(.up)) + 1))
    }

    public func canSend(now: Double) -> Bool {
        if inflight.count >= maxInflight { return false }
        // One frame stuck far beyond the normal delay means nothing is getting through right now.
        if let oldest = inflight.first, inflight.count > 1, now - oldest.at > baseDelay + (steady ? 0.17 : 0.08) { return false }
        return true
    }

    public func didSend(seq: UInt32, bytes: Int, now: Double) {
        inflight.append(Sent(seq: seq, bytes: bytes, at: now))
        bytesWindow.append((now, bytes))
        bytesWindow.removeAll { now - $0.at > 1 }
    }

    /// Acks are cumulative: acknowledging a frame also clears every older one.
    public func didAck(seq: UInt32, now: Double) {
        guard let index = inflight.lastIndex(where: { $0.seq == seq }) else { return }
        let sent = inflight[index]
        inflight.removeFirst(index + 1)

        let delay = max(0, now - sent.at)
        lastDelay = delay
        delayWindow.append((now, delay))
        delayWindow.removeAll { now - $0.at > 20 }
        baseDelay = max(0.002, delayWindow.map(\.delay).min() ?? delay)
        // A large frame legitimately needs longer on the wire, so its own transfer time is not queueing.
        let transfer = Double(sent.bytes * 8) / bitrate
        lateness.append((now, max(0, delay - baseDelay - min(transfer, 0.1))))
        lateness.removeAll { now - $0.at > 4 }
        if lateness.count > 24 { lateness.removeFirst() }
        queueDelay = lateness.map(\.excess).sorted()[lateness.count / 3]
        adapt(now: now)
    }

    public func reset() {
        inflight = []
        delayWindow = []
        lateness = []
        queueDelay = 0
        calmSince = nil
    }

    private func adapt(now: Double) {
        if congested {
            calmSince = nil
            if now - lastDecrease > 0.3 {
                ceiling = bitrate
                bitrate = max(config.minBitrate, bitrate * (queueDelay > 0.08 ? 0.6 : 0.78))
                lastDecrease = now
                // Judge the new rate only by frames that were sent with it.
                lateness = []
            }
        } else if queueDelay < 0.012 {
            let calm = calmSince ?? now
            calmSince = calm
            guard now - calm > 0.8, now - lastIncrease > 0.4 else { return }
            // Going beyond the usual budget needs proof that the link carries it. Getting back to it does not:
            // a still screen never uses its budget, and would otherwise stay blurred for good.
            // Close to where the link was full a moment ago, feel the way instead of running into it again.
            if now - lastDecrease > 30 { ceiling = .infinity }
            let near = bitrate > ceiling * 0.7
            let used = Double(bytesWindow.reduce(0) { $0 + $1.bytes } * 8)
            if used > bitrate * 0.45 {
                // Beyond this the picture gains nothing visible, but every frame needs longer on its way.
                bitrate = min(config.maxBitrate, max(60_000_000, start * 1.25), bitrate * (near ? 1.02 : 1.10))
            } else if bitrate < start {
                bitrate = min(start, bitrate * (near ? 1.02 : 1.07))
            } else { return }
            lastIncrease = now
        } else {
            calmSince = nil
            // A small queue that never empties would soon be mistaken for the link's normal delay, so let it drain.
            if lateness.count >= 24, now - lastDecrease > 1.2 {
                ceiling = bitrate
                bitrate = max(config.minBitrate, bitrate * 0.93)
                lastDecrease = now
            }
        }
    }
}
