import XCTest
@testable import MacGlassCore

final class InputTests: XCTestCase {
    func testPlainTypingAndRepeat() {
        let t = KeyTranslator()
        XCTAssertEqual(t.handle(code: "KeyA", down: true, repeating: false, reported: []), [.key(0, down: true, repeating: false, flags: [])])
        XCTAssertEqual(t.handle(code: "KeyA", down: true, repeating: true, reported: []), [.key(0, down: true, repeating: true, flags: [])])
        XCTAssertEqual(t.handle(code: "KeyA", down: false, repeating: false, reported: []), [.key(0, down: false, repeating: false, flags: [])])
        XCTAssertEqual(t.handle(code: "KeyA", down: false, repeating: false, reported: []), [])
        XCTAssertEqual(t.handle(code: "Mystery", down: true, repeating: false, reported: []), [])
    }

    func testCommandShortcutNeverLeavesAKeyStuck() {
        let t = KeyTranslator()
        _ = t.handle(code: "MetaLeft", down: true, repeating: false, reported: .command)
        XCTAssertEqual(t.handle(code: "KeyC", down: true, repeating: false, reported: .command),
                       [.key(8, down: true, repeating: false, flags: .command), .key(8, down: false, repeating: false, flags: .command)])
        XCTAssertEqual(t.handle(code: "MetaLeft", down: false, repeating: false, reported: []), [.modifier(55, down: false, flags: [])])
        XCTAssertEqual(t.releaseAll(), [])
    }

    func testLostCommandReleaseIsRepairedByTheNextEvent() {
        let t = KeyTranslator()
        _ = t.handle(code: "MetaLeft", down: true, repeating: false, reported: .command)
        // iPadOS took ⌘Tab and the release never arrived; the user now types normally.
        XCTAssertEqual(t.handle(code: "KeyA", down: true, repeating: false, reported: []),
                       [.modifier(55, down: false, flags: []), .key(0, down: true, repeating: false, flags: [])])
    }

    func testMissingModifierPressIsAdded() {
        let t = KeyTranslator()
        XCTAssertEqual(t.handle(code: "KeyA", down: true, repeating: false, reported: .shift),
                       [.modifier(56, down: true, flags: .shift), .key(0, down: true, repeating: false, flags: .shift)])
    }

    func testOptionTabCyclesAppsLikeCommandTab() {
        let t = KeyTranslator()
        _ = t.handle(code: "AltLeft", down: true, repeating: false, reported: .option)
        XCTAssertEqual(t.handle(code: "Tab", down: true, repeating: false, reported: .option), [
            .modifier(58, down: false, flags: []), .modifier(55, down: true, flags: .command),
            .key(48, down: true, repeating: false, flags: .command), .key(48, down: false, repeating: false, flags: .command)])
        XCTAssertEqual(t.handle(code: "Tab", down: false, repeating: false, reported: .option), [])
        // The switcher must stay open for a second Tab while ⌥ is still held.
        XCTAssertEqual(t.handle(code: "Tab", down: true, repeating: false, reported: .option),
                       [.key(48, down: true, repeating: false, flags: .command), .key(48, down: false, repeating: false, flags: .command)])
        XCTAssertEqual(t.handle(code: "AltLeft", down: false, repeating: false, reported: []), [.modifier(55, down: false, flags: [])])
        XCTAssertEqual(t.flags, [])
    }

    func testOptionKeepsWorkingForOtherKeysAndWhenDisabled() {
        let t = KeyTranslator()
        _ = t.handle(code: "AltLeft", down: true, repeating: false, reported: .option)
        XCTAssertEqual(t.handle(code: "ArrowLeft", down: true, repeating: false, reported: .option), [.key(123, down: true, repeating: false, flags: .option)])
        let off = KeyTranslator()
        off.substitutesReservedShortcuts = false
        _ = off.handle(code: "AltLeft", down: true, repeating: false, reported: .option)
        XCTAssertEqual(off.handle(code: "Space", down: true, repeating: false, reported: .option), [.key(49, down: true, repeating: false, flags: .option)])
    }

    func testReleaseAllAfterDisconnect() {
        let t = KeyTranslator()
        _ = t.handle(code: "ShiftLeft", down: true, repeating: false, reported: .shift)
        _ = t.handle(code: "KeyA", down: true, repeating: false, reported: .shift)
        XCTAssertEqual(t.releaseAll(), [.key(0, down: false, repeating: false, flags: .shift), .modifier(56, down: false, flags: [])])
    }

    func testChordIsSelfContained() {
        let t = KeyTranslator()
        let ops = t.chord(12, [.command, .control])
        XCTAssertEqual(ops.first, .modifier(59, down: true, flags: .control))
        XCTAssertEqual(ops.last, .modifier(59, down: false, flags: []))
        XCTAssertEqual(t.flags, [])
    }

    func testClickCounting() {
        var c = ClickCounter(interval: 0.5)
        XCTAssertEqual(c.press(button: 0, x: 10, y: 10, at: 0), 1)
        XCTAssertEqual(c.press(button: 0, x: 11, y: 10, at: 0.2), 2)
        XCTAssertEqual(c.press(button: 0, x: 11, y: 10, at: 0.4), 3)
        XCTAssertEqual(c.press(button: 0, x: 60, y: 10, at: 0.5), 1)
        XCTAssertEqual(c.press(button: 2, x: 60, y: 10, at: 0.6), 1)
        XCTAssertEqual(c.press(button: 2, x: 60, y: 10, at: 1.3), 1)
    }

    private func run(_ s: ScrollSynthesizer, from start: Double, seconds: Double) -> [ScrollStep] {
        stride(from: start, to: start + seconds, by: 1.0 / 60).flatMap { s.tick(at: $0) }
    }

    func testFlickGetsGesturePhasesThenSmoothMomentum() {
        let s = ScrollSynthesizer()
        var steps: [ScrollStep] = []
        for i in 0..<8 { steps += s.feed(dx: 0, dy: 20, at: Double(i) / 60) }
        steps += run(s, from: 8.0 / 60, seconds: 4)
        XCTAssertEqual(steps.first?.phase, .began)
        XCTAssertEqual(steps.filter { $0.phase == .ended }.count, 1)
        let glide = steps.filter { $0.momentum != .none }
        XCTAssertEqual(glide.first?.momentum, .began)
        XCTAssertEqual(glide.last?.momentum, .ended)
        XCTAssertTrue(zip(glide, glide.dropFirst()).allSatisfy { $0.dy >= $1.dy }, "momentum must only slow down")
        // 20 pt per frame is 1200 pt/s; with this friction it glides about speed × time constant.
        XCTAssertEqual(glide.reduce(0) { $0 + $1.dy }, 1200 * 0.325, accuracy: 25)
        XCTAssertFalse(s.isActive)
    }

    func testSlowScrollStopsWhereTheFingerStops() {
        let s = ScrollSynthesizer()
        for i in 0..<20 { _ = s.feed(dx: 0, dy: 1, at: Double(i) / 60) }
        XCTAssertEqual(run(s, from: 20.0 / 60, seconds: 1).map(\.momentum), [.none])
    }

    func testSlowingDownBeforeLettingGoNeverSpeedsUpAgain() {
        let s = ScrollSynthesizer()
        for (i, d) in [2.0, 8, 20, 12, 6, 3, 1].enumerated() { _ = s.feed(dx: 0, dy: d, at: Double(i) / 60) }
        XCTAssertTrue(run(s, from: 7.0 / 60, seconds: 1).allSatisfy { $0.momentum == .none })
    }

    func testMomentumSentByTheIPadIsNotDoubled() {
        let s = ScrollSynthesizer()
        var speed = 30.0, t = 0.0
        while speed > 0.3 { _ = s.feed(dx: 0, dy: speed, at: t); speed *= 0.93; t += 1.0 / 60 }
        XCTAssertTrue(run(s, from: t, seconds: 1).allSatisfy { $0.momentum == .none })
    }

    func testClickStopsMomentum() {
        let s = ScrollSynthesizer()
        for i in 0..<8 { _ = s.feed(dx: 0, dy: 20, at: Double(i) / 60) }
        _ = run(s, from: 8.0 / 60, seconds: 0.2)
        XCTAssertEqual(s.cancel(), [ScrollStep(dx: 0, dy: 0, phase: .none, momentum: .ended)])
        XCTAssertFalse(s.isActive)
    }
}

final class PointerPlaceTests: XCTestCase {
    private let desktop = CGRect(x: 0, y: 0, width: 1476, height: 960)

    func testTheEdgeIsReachedBeforeTheIPadsOwnEdge() {
        // The last row of the picture, and the margin below it, both count as the Mac's bottom edge.
        for y in [0.9985, 1.0, 1.02] {
            let p = PointerPlace.limited(PointerPlace.wanted(x: 0.5, y: y, in: desktop), to: desktop)
            XCTAssertTrue(PointerPlace.isAtBottom(p, of: desktop), "\(y)")
            XCTAssertLessThan(p.y, desktop.maxY)
        }
        XCTAssertFalse(PointerPlace.isAtBottom(PointerPlace.limited(PointerPlace.wanted(x: 0.5, y: 0.99, in: desktop), to: desktop), of: desktop))
    }

    func testPositionsInsideAreExactAndPushingKeepsMoving() {
        XCTAssertEqual(PointerPlace.limited(PointerPlace.wanted(x: 0.25, y: 0.5, in: desktop), to: desktop), CGPoint(x: 369, y: 480))
        XCTAssertGreaterThan(PointerPlace.wanted(x: 0.5, y: 1.02, in: desktop).y, PointerPlace.wanted(x: 0.5, y: 1.0, in: desktop).y)
        XCTAssertEqual(PointerPlace.limited(CGPoint(x: -5, y: -5), to: desktop), .zero)
    }
}
