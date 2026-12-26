import Foundation

public struct Modifiers: OptionSet, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let control = Modifiers(rawValue: 2)
    public static let option = Modifiers(rawValue: 4)
    public static let command = Modifiers(rawValue: 8)
    public static let all: [Modifiers] = [.shift, .control, .option, .command]
}

public enum KeyMap {
    /// DOM `KeyboardEvent.code` (physical position) to macOS virtual key code.
    public static let codes: [String: UInt16] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7, "KeyC": 8, "KeyV": 9,
        "IntlBackslash": 10, "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17,
        "Digit1": 18, "Digit2": 19, "Digit3": 20, "Digit4": 21, "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25,
        "Digit7": 26, "Minus": 27, "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32,
        "BracketLeft": 33, "KeyI": 34, "KeyP": 35, "Enter": 36, "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40,
        "Semicolon": 41, "Backslash": 42, "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47,
        "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51, "Escape": 53,
        "NumpadDecimal": 65, "NumpadMultiply": 67, "NumpadAdd": 69, "NumLock": 71, "NumpadDivide": 75,
        "NumpadEnter": 76, "NumpadSubtract": 78, "NumpadEqual": 81, "Numpad0": 82, "Numpad1": 83, "Numpad2": 84,
        "Numpad3": 85, "Numpad4": 86, "Numpad5": 87, "Numpad6": 88, "Numpad7": 89, "Numpad8": 91, "Numpad9": 92,
        "IntlYen": 93, "IntlRo": 94, "NumpadComma": 95, "F5": 96, "F6": 97, "F7": 98, "F3": 99, "F8": 100, "F9": 101,
        "Lang2": 102, "F11": 103, "Lang1": 104, "F13": 105, "F16": 106, "F14": 107, "F10": 109, "ContextMenu": 110,
        "F12": 111, "F15": 113, "Home": 115, "PageUp": 116, "Delete": 117, "F4": 118, "End": 119, "F2": 120,
        "PageDown": 121, "F1": 122, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
    ]

    public static let modifiers: [String: (key: UInt16, flag: Modifiers)] = [
        "MetaLeft": (55, .command), "MetaRight": (54, .command), "ShiftLeft": (56, .shift), "ShiftRight": (60, .shift),
        "AltLeft": (58, .option), "AltRight": (61, .option), "ControlLeft": (59, .control), "ControlRight": (62, .control),
    ]

    static func leftKey(for flag: Modifiers) -> UInt16 {
        switch flag {
        case .shift: return 56
        case .control: return 59
        case .option: return 58
        default: return 55
        }
    }
}

public enum KeyOp: Equatable {
    case key(UInt16, down: Bool, repeating: Bool, flags: Modifiers)
    /// `flags` is the modifier state after this change.
    case modifier(UInt16, down: Bool, flags: Modifiers)
}

/// Turns browser key events into the exact sequence of Mac key events.
///
/// It repairs lost modifier releases, and lets ⌥Tab / ⌥Space stand in for ⌘Tab / ⌘Space because
/// iPadOS keeps the real ones for itself.
public final class KeyTranslator {
    public var substitutesReservedShortcuts = true

    private var modifierKeys: [UInt16: Modifiers] = [:]
    private var heldKeys: Set<UInt16> = []
    private var substituting = false

    public init() {}

    /// The modifiers the Mac currently believes are pressed.
    public var flags: Modifiers {
        modifierKeys.values.reduce(into: Modifiers()) { $0.formUnion($1) }
    }

    public func handle(code: String, down: Bool, repeating: Bool, reported: Modifiers) -> [KeyOp] {
        if let modifier = KeyMap.modifiers[code] {
            return handleModifier(key: modifier.key, flag: modifier.flag, down: down)
        }
        guard let key = KeyMap.codes[code] else { return [] }

        var ops = reconcile(reported)
        guard down else {
            if heldKeys.remove(key) != nil { ops.append(.key(key, down: false, repeating: false, flags: flags)) }
            return ops
        }
        if substitutesReservedShortcuts, !substituting, !repeating, key == 48 || key == 49,
           flags.contains(.option), flags.isDisjoint(with: [.command, .control]) {
            ops += beginSubstitution()
        }
        if flags.contains(.command) {
            // While ⌘ is held browsers may never report the release, so finish the key press right away.
            ops.append(.key(key, down: true, repeating: repeating, flags: flags))
            ops.append(.key(key, down: false, repeating: false, flags: flags))
            heldKeys.remove(key)
        } else {
            let isRepeat = repeating || heldKeys.contains(key)
            heldKeys.insert(key)
            ops.append(.key(key, down: true, repeating: isRepeat, flags: flags))
        }
        return ops
    }

    /// Mouse and scroll events also carry the modifier state, which fixes a release that was never delivered.
    public func reconcile(_ reported: Modifiers) -> [KeyOp] {
        var expected = reported
        if substituting {
            // The physical ⌥ is what keeps the substituted ⌘ down.
            if reported.contains(.option) { expected.remove(.option); expected.insert(.command) } else { substituting = false }
        }
        var ops: [KeyOp] = []
        for flag in Modifiers.all where flags.contains(flag) != expected.contains(flag) {
            if expected.contains(flag) {
                ops.append(press(KeyMap.leftKey(for: flag), flag))
            } else {
                for key in modifierKeys.filter({ $0.value == flag }).keys.sorted() { ops.append(release(key)) }
            }
        }
        return ops
    }

    public func releaseAll() -> [KeyOp] {
        var ops: [KeyOp] = heldKeys.sorted().map { .key($0, down: false, repeating: false, flags: flags) }
        heldKeys = []
        substituting = false
        for key in modifierKeys.keys.sorted() { ops.append(release(key)) }
        return ops
    }

    /// Presses and releases one shortcut, used by the buttons in the control panel.
    public func chord(_ key: UInt16, _ mods: Modifiers) -> [KeyOp] {
        var ops = releaseAll()
        for flag in Modifiers.all where mods.contains(flag) { ops.append(press(KeyMap.leftKey(for: flag), flag)) }
        ops.append(.key(key, down: true, repeating: false, flags: flags))
        ops.append(.key(key, down: false, repeating: false, flags: flags))
        return ops + releaseAll()
    }

    private func handleModifier(key: UInt16, flag: Modifiers, down: Bool) -> [KeyOp] {
        if substituting, flag == .option {
            if down { return [] }
            substituting = false
            return modifierKeys.filter { $0.value == .command }.keys.sorted().map { release($0) }
        }
        if down {
            return modifierKeys[key] == nil ? [press(key, flag)] : []
        }
        return modifierKeys[key] == nil ? [] : [release(key)]
    }

    private func beginSubstitution() -> [KeyOp] {
        var ops = modifierKeys.filter { $0.value == .option }.keys.sorted().map { release($0) }
        ops.append(press(55, .command))
        substituting = true
        return ops
    }

    private func press(_ key: UInt16, _ flag: Modifiers) -> KeyOp {
        modifierKeys[key] = flag
        return .modifier(key, down: true, flags: flags)
    }

    private func release(_ key: UInt16) -> KeyOp {
        modifierKeys[key] = nil
        return .modifier(key, down: false, flags: flags)
    }
}
