import AppKit
import CPrivate
import CoreGraphics
import Foundation
import MacGlassCore

/// Gives the Mac an iPad-shaped desktop while connected and keeps the real screen black.
@MainActor
final class DisplayController {
    enum Mode: String { case virtualOnly, virtualWithDarkScreen, darkScreenOnly }
    struct Active { var id: CGDirectDisplayID; var bounds: CGRect; var mode: Mode }

    private var virtual: MGVirtualDisplay?
    private var disabled: [CGDirectDisplayID] = []
    private var darkened: [CGDirectDisplayID: Float] = [:]
    private var windows: [SavedWindow] = []
    /// Windows that were made smaller for the iPad, and the frame they ended up with.
    private var fitted: [Int: CGRect] = [:]
    private(set) var active: Active?

    private static let brightnessFile = Paths.support.appendingPathComponent("brightness-to-restore.json")

    static func online() -> [CGDirectDisplayID] {
        var n: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetOnlineDisplayList(16, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    static func windowFrames() -> [CGRect] { SavedWindow.captureAll().map(\.frame) }
    static func brightness(_ id: CGDirectDisplayID) -> Float { MGGetBrightness(id) }

    /// If an earlier run died while the screen was dark, bring the brightness back.
    func recoverFromCrash() {
        guard let d = try? Data(contentsOf: Self.brightnessFile), let saved = try? JSONDecoder().decode([UInt32: Float].self, from: d) else { return }
        for (id, value) in saved { MGSetBrightness(id, value) }
        try? FileManager.default.removeItem(at: Self.brightnessFile)
        Log.info("restored brightness after an unclean exit")
    }

    func activate(_ geometry: DisplayGeometry) async -> Active {
        if active != nil { return await resize(geometry) }
        windows = SavedWindow.captureAll()
        let physical = Self.online()

        if let display = await makeVirtual(geometry) {
            virtual = display
            let id = display.displayID
            if physical.isEmpty { return finish(id, .virtualOnly) }
            if MGSetDisplaysEnabled(physical, UInt32(physical.count), false),
               await wait(2, until: { Set(Self.online()).isDisjoint(with: physical) }) {
                disabled = physical
                return finish(id, .virtualOnly)
            }
            Log.info("could not switch the built-in screen off, darkening it instead")
            _ = MGSetDisplaysEnabled(physical, UInt32(physical.count), true)
            makeMain(id)
            darken(physical)
            return finish(id, .virtualWithDarkScreen)
        }
        Log.info("virtual display unavailable, using the built-in screen")
        darken(physical)
        return finish(CGMainDisplayID(), .darkScreenOnly)
    }

    func resize(_ geometry: DisplayGeometry) async -> Active {
        guard let current = active, current.mode != .darkScreenOnly, let virtual else { return active ?? finish(CGMainDisplayID(), .darkScreenOnly) }
        if virtual.setPointsWide(UInt32(geometry.points.w), high: UInt32(geometry.points.h), refreshRate: 60) {
            _ = await wait(2) { CGDisplayBounds(current.id).size == CGSize(width: geometry.points.w, height: geometry.points.h) }
        }
        return finish(current.id, current.mode)
    }

    func deactivate() async {
        guard active != nil else { return }
        active = nil
        if !disabled.isEmpty {
            let back = disabled
            for attempt in 1...3 {
                _ = MGSetDisplaysEnabled(back, UInt32(back.count), true)
                if await wait(2, until: { Set(back).isSubset(of: Self.online()) }) { break }
                Log.info("built-in screen not back yet (attempt \(attempt))")
            }
            disabled = []
        }
        virtual = nil
        CGDisplayRestoreColorSyncSettings()
        for (id, value) in darkened { MGSetBrightness(id, value) }
        darkened = [:]
        try? FileManager.default.removeItem(at: Self.brightnessFile)
        try? await Task.sleep(for: .milliseconds(600))
        SavedWindow.restore(windows)
        windows = []
        fitted = [:]
        Log.info("display restored: \(CGDisplayBounds(CGMainDisplayID()).size)")
    }

    /// Windows sized for the Mac's own larger screen would hang over the iPad's edge, so those are made to fit.
    /// `deactivate` gives every window its old place and size back.
    func fitWindows() {
        guard let active, active.mode != .darkScreenOnly else { return }
        let area = Self.usableArea(of: active.id)
        var changed = 0
        for (i, w) in windows.enumerated() {
            guard let now = SavedWindow.frame(of: w.element), !SavedWindow.isHiddenOrFullScreen(w.element) else { continue }
            // After turning the iPad, start again from the original size unless the window was changed by hand.
            let base = fitted[i].map { $0.isClose(to: now) } == true ? w.frame : now
            let wanted = WindowFit.fit(base, into: area)
            guard !wanted.isClose(to: now) else { continue }
            SavedWindow.set(w.element, to: wanted)
            fitted[i] = SavedWindow.frame(of: w.element)
            changed += 1
        }
        Log.info("windows \(windows.count), fitted \(changed) into \(area)")
    }

    /// The desktop without menu bar and Dock, measured from the top left like window positions are.
    private static func usableArea(of id: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(id), number = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[number] as? NSNumber)?.uint32Value == id }),
              screen.frame.size == bounds.size else { return CGRect(x: bounds.minX, y: bounds.minY + 32, width: bounds.width, height: bounds.height - 32) }
        let v = screen.visibleFrame, f = screen.frame
        return CGRect(x: bounds.minX + v.minX - f.minX, y: bounds.minY + f.maxY - v.maxY, width: v.width, height: v.height)
    }

    private func makeVirtual(_ g: DisplayGeometry) async -> MGVirtualDisplay? {
        // An 11-inch iPad shows 132 points per inch; using that makes macOS pick natural text sizes.
        let mm = CGSize(width: Double(g.points.w) / 132 * 25.4, height: Double(g.points.h) / 132 * 25.4)
        guard let d = MGVirtualDisplay(name: "iPad", maxPixelsWide: 5120, maxPixelsHigh: 5120, millimeters: mm),
              d.setPointsWide(UInt32(g.points.w), high: UInt32(g.points.h), refreshRate: 60) else { return nil }
        let id = d.displayID
        guard id != 0, await wait(3, until: { Self.online().contains(id) && CGDisplayBounds(id).width == Double(g.points.w) }) else {
            Log.info("virtual display did not come up as requested: \(CGDisplayBounds(id))")
            return nil
        }
        return d
    }

    private func finish(_ id: CGDirectDisplayID, _ mode: Mode) -> Active {
        let a = Active(id: id, bounds: CGDisplayBounds(id), mode: mode)
        active = a
        Log.info("remote display \(id) \(a.bounds.size) mode \(mode.rawValue)")
        return a
    }

    private func makeMain(_ id: CGDirectDisplayID) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayOrigin(config, id, 0, 0)
        CGCompleteDisplayConfiguration(config, .forAppOnly)
    }

    private func darken(_ ids: [CGDirectDisplayID]) {
        for id in ids {
            let value = MGGetBrightness(id)
            if value >= 0 { darkened[id] = value }
        }
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(darkened).write(to: Self.brightnessFile, options: .atomic)
        for id in ids {
            MGSetBrightness(id, 0)
            // Black colour table: hides the picture even if the backlight stays on. Undone when we exit.
            CGSetDisplayTransferByFormula(id, 0, 0, 1, 0, 0, 1, 0, 0, 1)
        }
    }

    private func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = monotonicNow() + seconds
        while !condition() {
            if monotonicNow() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }
}

/// Remembers where windows were, because macOS pushes them around when displays change.
private struct SavedWindow {
    let element: AXUIElement
    let frame: CGRect

    static func captureAll() -> [SavedWindow] {
        guard AXIsProcessTrusted() else { return [] }
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.flatMap { app -> [SavedWindow] in
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.15)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success, let list = value as? [AXUIElement] else { return [] }
            return list.compactMap { w in frame(of: w).map { SavedWindow(element: w, frame: $0) } }
        }
    }

    static func restore(_ saved: [SavedWindow]) {
        for w in saved {
            guard let now = frame(of: w.element), now != w.frame else { continue }
            set(w.element, to: w.frame)
        }
    }

    static func set(_ w: AXUIElement, to frame: CGRect) {
        var origin = frame.origin, size = frame.size
        // Position first, so the size is not limited by the wrong screen edge; then once more to settle.
        for _ in 0..<2 {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        }
    }

    static func isHiddenOrFullScreen(_ w: AXUIElement) -> Bool {
        [kAXMinimizedAttribute, "AXFullScreen"].contains { name in
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(w, name as CFString, &v) == .success && (v as? Bool) == true
        }
    }

    static func frame(of w: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(w, 0.15)
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
