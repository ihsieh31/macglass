import CoreGraphics
import CPrivate
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import MacGlassCore

final class PowerController {
    private var display: IOPMAssertionID = 0
    private var system: IOPMAssertionID = 0
    private var activity: IOPMAssertionID = 0
    private var standby: IOPMAssertionID = 0
    private var timer: DispatchSourceTimer?

    static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var onPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? == kIOPSACPowerValue
    }

    /// Lights the screen up and keeps the Mac awake for as long as someone is connected.
    func begin() {
        poke()
        create(kIOPMAssertPreventUserIdleDisplaySleep, &display, "Remote session")
        create(kIOPMAssertPreventUserIdleSystemSleep, &system, "Remote session")
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + 20, repeating: 20)
        t.setEventHandler { [weak self] in self?.poke() }
        t.resume()
        timer = t
    }

    private func poke() { IOPMAssertionDeclareUserActivity("MacGlass remote session" as CFString, kIOPMUserActiveLocal, &activity) }

    func end(_ action: EndAction) {
        timer?.cancel(); timer = nil
        release(&display); release(&system); release(&activity)
        switch action {
        case .displaySleep: _ = Shell.run("/usr/bin/pmset", ["displaysleepnow"])
        case .systemSleep: release(&standby); _ = Shell.run("/usr/bin/pmset", ["sleepnow"])
        case .stayOn: break
        }
        Log.info("session ended with \(action.rawValue)")
    }

    /// With "turn screen off" chosen, stay reachable while plugged in so that connecting is instant.
    func updateStandby(_ action: EndAction) {
        let want = action != .systemSleep && Self.onPower
        if want, standby == 0 { create(kIOPMAssertPreventUserIdleSystemSleep, &standby, "Reachable from iPad") }
        if !want { release(&standby) }
    }

    private func create(_ type: String, _ id: inout IOPMAssertionID, _ name: String) {
        guard id == 0 else { return }
        IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "MacGlass: \(name)" as CFString, &id)
    }

    private func release(_ id: inout IOPMAssertionID) {
        if id != 0 { IOPMAssertionRelease(id); id = 0 }
    }
}
