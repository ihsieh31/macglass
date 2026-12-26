import XCTest
@testable import MacGlassCore

final class FramePacerTests: XCTestCase {
    /// A link with fixed capacity and latency. Returns (fps, worst delay, final bitrate) over the last part of the run.
    private func simulate(_ pacer: FramePacer, capacity: (Double) -> Double, oneWay: Double, seconds: Double) -> (fps: Double, p95: Double) {
        var now = 0.0, linkFree = 0.0, seq: UInt32 = 0
        var acks: [(at: Double, seq: UInt32, sent: Double)] = []
        var delays: [Double] = []
        let measureFrom = seconds * 0.6
        while now < seconds {
            while let a = acks.first, a.at <= now {
                acks.removeFirst()
                pacer.didAck(seq: a.seq, now: a.at)
                if a.at > measureFrom { delays.append(a.at - a.sent) }
            }
            if pacer.canSend(now: now) {
                seq += 1
                let bytes = Int(pacer.bitrate / 60 / 8)
                pacer.didSend(seq: seq, bytes: bytes, now: now)
                linkFree = max(linkFree, now) + Double(bytes * 8) / capacity(now)
                acks.append((linkFree + oneWay * 2 + 0.006, seq, now))
            }
            now += 1.0 / 60
        }
        delays.sort()
        return (Double(delays.count) / (seconds * 0.4), delays[Int(Double(delays.count) * 0.95)])
    }

    func testKeepsSendingThroughARadioPauseWhileOnlyWatching() {
        let p = FramePacer()
        for i in 0..<60 { let t = Double(i) / 60; p.didSend(seq: UInt32(i), bytes: 50_000, now: t); p.didAck(seq: UInt32(i), now: t + 0.012) }
        // Nothing is acknowledged for 100 ms.
        func sentDuringPause() -> Int { (0..<7).filter { k in let t = 1 + Double(k) / 60; guard p.canSend(now: t) else { return false }; p.didSend(seq: UInt32(100 + k), bytes: 50_000, now: t); return true }.count }
        p.steady = true
        XCTAssertEqual(sentDuringPause(), 7)
        p.didAck(seq: 106, now: 1.11)
        p.steady = false
        XCTAssertLessThan(sentDuringPause(), 7)
    }

    func testLargerPictureStartsWithMoreBitsButRespectsASlowLink() {
        let p = FramePacer()
        p.prepare(pixels: 2360 * 1462)
        XCTAssertEqual(p.bitrate, 40_000_000, accuracy: 1)
        p.prepare(pixels: 2952 * 1828)
        XCTAssertEqual(p.bitrate, 58_300_000, accuracy: 200_000)
        for i in 0..<120 { p.didSend(seq: UInt32(i), bytes: 60_000, now: Double(i) * 0.05); p.didAck(seq: UInt32(i), now: Double(i) * 0.05 + (i < 5 ? 0.01 : 0.2)) }
        let slowed = p.bitrate
        XCTAssertLessThan(slowed, 40_000_000)
        p.prepare(pixels: 2952 * 1972)
        XCTAssertEqual(p.bitrate, slowed)
    }

    func testFastHomeNetworkKeepsSixtyFramesAndRaisesQuality() {
        let p = FramePacer()
        let r = simulate(p, capacity: { _ in 300e6 }, oneWay: 0.003, seconds: 20)
        XCTAssertGreaterThan(r.fps, 58)
        XCTAssertLessThan(r.p95, 0.030)
        XCTAssertGreaterThan(p.bitrate, 50e6)
    }

    func testSlowMobileNetworkLowersQualityInsteadOfAddingDelay() {
        let p = FramePacer()
        let r = simulate(p, capacity: { _ in 8e6 }, oneWay: 0.030, seconds: 30)
        XCTAssertGreaterThan(r.fps, 40)
        XCTAssertLessThan(r.p95, 0.160)
        // The budget is per 60 fps; at ~48 fps this is just under the 8 Mbps the link can carry.
        XCTAssertLessThan(p.bitrate * min(1, r.fps / 60), 8.5e6)
    }

    func testRecoversAfterTemporaryDrop() {
        let p = FramePacer()
        _ = simulate(p, capacity: { $0 > 5 && $0 < 10 ? 5e6 : 100e6 }, oneWay: 0.010, seconds: 40)
        XCTAssertGreaterThan(p.bitrate, 25e6)
    }

    /// An iPad's Wi-Fi radio leaves the channel for ~140 ms about twice a second (measured on the real one).
    /// Everything then arrives at once: that is a pause, not a link that is too slow.
    func testShortRadioPausesDoNotRuinThePicture() {
        let p = FramePacer()
        var now = 0.0, seq: UInt32 = 0, acks: [(at: Double, seq: UInt32)] = [], lowest = Double.infinity, frames = 0
        func afterPause(_ t: Double) -> Double { let phase = t.truncatingRemainder(dividingBy: 0.524); return phase < 0.14 ? t - phase + 0.14 : t }
        while now < 20 {
            while let a = acks.first, a.at <= now { acks.removeFirst(); p.didAck(seq: a.seq, now: a.at) }
            if p.canSend(now: now) {
                seq += 1; frames += 1
                p.didSend(seq: seq, bytes: Int(p.bitrate / 60 / 8), now: now)
                acks.append((afterPause(now + 0.012), seq))
            }
            lowest = min(lowest, p.bitrate)
            now += 1.0 / 60
        }
        XCTAssertGreaterThanOrEqual(lowest, FramePacer.Config().startBitrate)
        XCTAssertGreaterThan(Double(frames) / 20, 42)
    }

    /// The real session of 26 December: ordinary desktop work only changes the screen now and then, while the iPad's
    /// radio still leaves twice a second. The old rule took those late frames for a full link and went down to 1.5 Mbps.
    func testOccasionalChangesWithRadioPausesKeepTheQuality() {
        for rate in [5.0, 12, 20, 30] {
            let p = FramePacer()
            var now = 0.0, nextChange = 0.0, seq: UInt32 = 0, acks: [(at: Double, seq: UInt32)] = [], lowest = Double.infinity
            var random = SmallRandom(state: 7)
            func afterPause(_ t: Double) -> Double { let phase = t.truncatingRemainder(dividingBy: 0.524); return phase < 0.15 ? t - phase + 0.15 : t }
            while now < 80 {
                while let a = acks.first, a.at <= now { acks.removeFirst(); p.didAck(seq: a.seq, now: a.at) }
                if now >= nextChange, p.canSend(now: now) {
                    seq += 1
                    p.didSend(seq: seq, bytes: 9000, now: now)
                    acks.append((max(acks.last?.at ?? 0, afterPause(now + 0.011 + random.next(upTo: 0.012))), seq))
                    nextChange = now + 1 / rate * (0.4 + random.next(upTo: 1.2))
                }
                lowest = min(lowest, p.bitrate)
                now += 1.0 / 60
            }
            XCTAssertGreaterThanOrEqual(lowest, FramePacer.Config().startBitrate, "\(rate) changes per second")
        }
    }

    /// Text on a still screen must become sharp again even though it hardly uses the link.
    func testQualityComesBackWithoutMuchMovement() {
        let p = FramePacer()
        _ = simulate(p, capacity: { _ in 4e6 }, oneWay: 0.010, seconds: 15)
        XCTAssertLessThan(p.bitrate, 8e6)
        p.reset()
        var now = 100.0
        for i in 100_000...100_250 {
            p.didSend(seq: UInt32(i), bytes: 4000, now: now)
            p.didAck(seq: UInt32(i), now: now + 0.015)
            now += 0.1
        }
        XCTAssertGreaterThan(p.bitrate, 25e6)
    }

    /// Compressing takes about 16 ms and delivery about 20 ms, so sixty frames a second need more than two under way.
    func testEnoughFramesUnderWayOnAGoodLink() {
        let p = FramePacer()
        p.didSend(seq: 1, bytes: 1000, now: 0)
        p.didAck(seq: 1, now: 0.011)
        XCTAssertGreaterThanOrEqual(p.maxInflight, 4)
    }

    func testStaticScreenDoesNotInflateBitrate() {
        let p = FramePacer()
        var now = 0.0
        for i in 1...600 {
            p.didSend(seq: UInt32(i), bytes: 200, now: now)
            p.didAck(seq: UInt32(i), now: now + 0.01)
            now += 1.0 / 60
        }
        XCTAssertEqual(p.bitrate, FramePacer.Config().startBitrate, accuracy: 1)
    }

    func testCumulativeAckAndUnknownAck() {
        let p = FramePacer()
        let limit = p.maxInflight
        for i in 1...limit { p.didSend(seq: UInt32(i), bytes: 1000, now: 0) }
        XCTAssertFalse(p.canSend(now: 0.001))
        p.didAck(seq: 99, now: 0.01)
        XCTAssertEqual(p.inflightCount, limit)
        p.didAck(seq: UInt32(limit), now: 0.01)
        XCTAssertEqual(p.inflightCount, 0)
        XCTAssertTrue(p.canSend(now: 0.011))
    }
}

/// Small repeatable random numbers, so a failure can be reproduced.
private struct SmallRandom {
    var state: UInt64
    mutating func next(upTo limit: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 40) / Double(1 << 24) * limit
    }
}
