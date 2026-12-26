import Foundation
import Network

/// A port on the home network that does nothing but exist. While the Mac sleeps, a HomePod or Apple TV
/// answers for it, and wakes the Mac as soon as the iPad knocks. No data is ever read or sent here.
final class Doorbell {
    static let port: UInt16 = 47831
    private var listener: NWListener?

    func start() {
        guard let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        l.service = NWListener.Service(name: "MacGlass", type: "_macglass._tcp")
        l.newConnectionHandler = { $0.cancel() }
        l.stateUpdateHandler = { state in
            if case .failed(let e) = state { Log.info("doorbell failed: \(e)") }
            if case .ready = state { Log.info("doorbell ready") }
        }
        l.start(queue: .global())
        listener = l
    }

    /// Names and addresses the iPad can knock on.
    static func hosts() -> [String] {
        var out: [String] = []
        if let d = Shell.run("/usr/sbin/scutil", ["--get", "LocalHostName"]), let n = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            out.append(n.lowercased() + ".local")
        }
        for i in ["en0", "en1"] {
            if let d = Shell.run("/usr/sbin/ipconfig", ["getifaddr", i]), let a = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { out.append(a) }
        }
        return out
    }
}
