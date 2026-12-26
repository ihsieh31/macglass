import AppKit
import CoreGraphics
import Foundation
import MacGlassCore

/// Plays the iPad's mouse and keyboard as real Mac input events.
final class InputInjector: @unchecked Sendable {
    let queue = DispatchQueue(label: "input", qos: .userInteractive)
    /// Demo mode records instead of posting, so tests never touch the real desktop.
    var dryRun = false
    var onDryRun: ((String) -> Void)?

    private let source = CGEventSource(stateID: .hidSystemState)
    private let keys = KeyTranslator()
    private let scroll = ScrollSynthesizer()
    private var clicks = ClickCounter(interval: NSEvent.doubleClickInterval)
    private var bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var position = CGPoint.zero
    /// Like `position`, but not stopped by the edges of the display.
    private var wanted = CGPoint.zero
    private var pushTimer: DispatchSourceTimer?
    private var pressed: [Int: Int] = [:]
    private var scrollTimer: DispatchSourceTimer?
    private var remainder = CGPoint.zero

    func setBounds(_ rect: CGRect) { queue.async { self.bounds = rect } }
    func setSubstitution(_ on: Bool) { queue.async { self.keys.substitutesReservedShortcuts = on } }

    // MARK: Mouse (x and y are 0...1 across the shown desktop)

    func move(x: Double, y: Double, mods: Modifiers) {
        queue.async {
            let old = self.wanted
            self.place(x, y)
            guard old != self.wanted else { return }
            self.post(self.keys.reconcile(mods))
            let button = self.pressed.keys.min()
            let type: CGEventType = button == nil ? .mouseMoved : button == 0 ? .leftMouseDragged : button == 2 ? .rightMouseDragged : .otherMouseDragged
            self.mouse(type, button: button ?? 0, clicks: button.flatMap { self.pressed[$0] } ?? 0, from: old)
            self.pushAgainstBottom()
        }
    }

    func button(_ button: Int, down: Bool, x: Double, y: Double, mods: Modifiers) {
        queue.async {
            let old = self.wanted
            self.place(x, y)
            self.post(self.keys.reconcile(mods))
            self.emit(self.scroll.cancel())
            // Some targets only react to a click when the pointer has visibly arrived first.
            if down, old != self.wanted { self.mouse(.mouseMoved, button: 0, clicks: 0, from: old) }
            if down {
                self.pressed[button] = self.clicks.press(button: button, x: self.position.x, y: self.position.y, at: monotonicNow())
                self.mouse(button == 0 ? .leftMouseDown : button == 2 ? .rightMouseDown : .otherMouseDown, button: button, clicks: self.pressed[button]!, from: self.wanted)
            } else if let count = self.pressed.removeValue(forKey: button) {
                self.mouse(button == 0 ? .leftMouseUp : button == 2 ? .rightMouseUp : .otherMouseUp, button: button, clicks: count, from: self.wanted)
            }
        }
    }

    /// In a full-screen app the Mac only brings up its Dock when the mouse keeps pushing against the bottom edge. On the
    /// iPad the pointer would have to go on to the iPad's own edge for that, and bring up the iPad's Dock instead. So the
    /// pushing is done here, for a moment, as soon as the edge of the picture is reached.
    private func pushAgainstBottom() {
        guard PointerPlace.isAtBottom(position, of: bounds), pressed.isEmpty else { pushTimer?.cancel(); pushTimer = nil; return }
        guard pushTimer == nil else { return }
        var left = 24
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.016, repeating: 0.016, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self, left > 0, self.pressed.isEmpty else { self?.pushTimer?.cancel(); return }
            left -= 1
            self.mouse(.mouseMoved, button: 0, clicks: 0, from: CGPoint(x: self.wanted.x, y: self.wanted.y - 8))
        }
        t.resume()
        pushTimer = t
    }

    private func place(_ x: Double, _ y: Double) {
        wanted = PointerPlace.wanted(x: x, y: y, in: bounds)
        position = PointerPlace.limited(wanted, to: bounds)
    }

    private func mouse(_ type: CGEventType, button: Int, clicks: Int, from old: CGPoint) {
        // Browser order is left, middle, right; macOS order is left, right, middle.
        let native = button == 2 ? 1 : button == 1 ? 2 : button
        if dryRun { onDryRun?("mouse \(type.rawValue) b\(native) n\(clicks) @\(Int(position.x)),\(Int(position.y)) d\(Int((wanted.x - old.x).rounded())),\(Int((wanted.y - old.y).rounded()))"); return }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: CGMouseButton(rawValue: UInt32(native)) ?? .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64((wanted.x - old.x).rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64((wanted.y - old.y).rounded()))
        e.flags = Self.flags(keys.flags)
        e.post(tap: .cghidEventTap)
    }

    // MARK: Scrolling

    func wheel(dx: Double, dy: Double, mods: Modifiers) {
        queue.async {
            self.post(self.keys.reconcile(mods))
            self.emit(self.scroll.feed(dx: dx, dy: dy, at: monotonicNow()))
            self.startScrollTimer()
        }
    }

    private func startScrollTimer() {
        guard scrollTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .microseconds(500))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.emit(self.scroll.tick(at: monotonicNow()))
            if !self.scroll.isActive { self.scrollTimer?.cancel(); self.scrollTimer = nil; self.remainder = .zero }
        }
        t.resume()
        scrollTimer = t
    }

    private func emit(_ steps: [ScrollStep]) {
        for s in steps {
            // Web pages count downward scrolling as positive, macOS as negative.
            let x = -s.dx + remainder.x, y = -s.dy + remainder.y
            let whole = CGPoint(x: x.rounded(.towardZero), y: y.rounded(.towardZero))
            remainder = CGPoint(x: x - whole.x, y: y - whole.y)
            if whole == .zero, s.momentum == .changed { continue }
            if dryRun { onDryRun?("scroll \(Int(whole.x)),\(Int(whole.y)) p\(s.phase.rawValue) m\(s.momentum.rawValue)"); continue }
            guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(whole.y), wheel2: Int32(whole.x), wheel3: 0) else { continue }
            e.location = position
            e.flags = Self.flags(keys.flags)
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -s.dy / 10)
            e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -s.dx / 10)
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(whole.y))
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(whole.x))
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(s.phase.rawValue))
            e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(s.momentum.rawValue))
            e.post(tap: .cghidEventTap)
        }
    }

    // MARK: Keyboard

    func key(code: String, down: Bool, repeating: Bool, mods: Modifiers) {
        queue.async { self.post(self.keys.handle(code: code, down: down, repeating: repeating, reported: mods)) }
    }

    func chord(_ key: UInt16, _ mods: Modifiers) { queue.async { self.post(self.keys.chord(key, mods)) } }

    /// Lets go of everything, so nothing stays pressed after a lost connection.
    func releaseAll() {
        queue.async {
            self.post(self.keys.releaseAll())
            self.emit(self.scroll.cancel())
            for (button, count) in self.pressed {
                self.mouse(button == 0 ? .leftMouseUp : button == 2 ? .rightMouseUp : .otherMouseUp, button: button, clicks: count, from: self.wanted)
            }
            self.pressed = [:]
        }
    }

    private func post(_ ops: [KeyOp]) {
        for op in ops {
            if dryRun { onDryRun?("key \(op)"); continue }
            switch op {
            case .key(let code, let down, let repeating, let flags):
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                e.flags = Self.flags(flags).union(Self.inherentFlags(code))
                e.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
                e.post(tap: .cghidEventTap)
            case .modifier(let code, let down, let flags):
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                e.type = .flagsChanged
                e.flags = Self.flags(flags)
                e.post(tap: .cghidEventTap)
            }
        }
    }

    private static func flags(_ m: Modifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.command) { f.insert(.maskCommand) }
        return f
    }

    /// Arrow and function keys carry these on real keyboards; system shortcuts such as ⌃↑ need them.
    private static func inherentFlags(_ code: UInt16) -> CGEventFlags {
        switch code {
        case 123...126: return [.maskNumericPad, .maskSecondaryFn]
        case 96...101, 103, 105...107, 109, 111, 113, 115...122: return .maskSecondaryFn
        case 65...92: return .maskNumericPad
        default: return []
        }
    }
}
