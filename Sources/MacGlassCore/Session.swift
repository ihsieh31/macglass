import CoreGraphics
import Foundation

public struct DisplayGeometry: Equatable {
    /// Size of the Mac desktop in points.
    public var points: (w: Int, h: Int)
    /// Size of the picture that is sent: the iPad's own pixels for a 1:1 image, or every pixel the Mac draws if those are more.
    public var pixels: (w: Int, h: Int)

    public static func == (a: Self, b: Self) -> Bool { a.points == b.points && a.pixels == b.pixels }

    /// `density` 1 keeps text at iPad size; above 1 fits more on the desktop.
    public init(viewportWidth: Double, viewportHeight: Double, scale: Double, density: Double) {
        let w = min(max(viewportWidth, 480), 2560), h = min(max(viewportHeight, 360), 1600)
        let s = min(max(scale, 1), 3), d = min(max(density, 0.8), 1.6)
        func even(_ v: Double) -> Int { Int((v / 2).rounded()) * 2 }
        points = (even(w * d), even(h * d))
        pixels = (even(w * s), even(h * s))
        if points.w * 2 > pixels.w { pixels = (points.w * 2, points.h * 2) }
        // Keeps the picture within what every decoder accepts.
        let longest = Double(max(pixels.w, pixels.h))
        if longest > 4096 { pixels = (even(Double(pixels.w) * 4096 / longest), even(Double(pixels.h) * 4096 / longest)) }
    }
}

public enum WindowFit {
    /// Keeps the window as it is where possible; otherwise moves it inside and shrinks only what does not fit.
    public static func fit(_ window: CGRect, into area: CGRect) -> CGRect {
        let w = min(window.width, area.width), h = min(window.height, area.height)
        return CGRect(x: min(max(window.minX, area.minX), area.maxX - w), y: min(max(window.minY, area.minY), area.maxY - h), width: w, height: h)
    }
}

extension CGRect {
    public func isClose(to o: CGRect) -> Bool {
        max(abs(minX - o.minX), abs(minY - o.minY), abs(width - o.width), abs(height - o.height)) <= 2
    }
}

public enum EndAction: String, Codable, CaseIterable { case displaySleep, systemSleep, stayOn }

/// Decides when the Mac switches to remote mode and back.
public struct SessionLifecycle {
    public enum Effect: Equatable { case activate, deactivate(EndAction) }
    public enum State: Equatable { case idle, active, grace(until: Double) }

    public private(set) var state = State.idle
    public var graceSeconds = 20.0
    public var endAction = EndAction.displaySleep

    public init() {}

    public mutating func clientConnected() -> [Effect] {
        defer { state = .active }
        return state == .idle ? [.activate] : []
    }

    /// The connection vanished without a goodbye: wait a little in case it was only a network hiccup.
    public mutating func clientLost(now: Double) -> [Effect] {
        guard state == .active else { return [] }
        state = .grace(until: now + graceSeconds)
        return []
    }

    public mutating func userEnded() -> [Effect] {
        guard state != .idle else { return [] }
        state = .idle
        return [.deactivate(endAction)]
    }

    public mutating func tick(now: Double) -> [Effect] {
        guard case .grace(let until) = state, now >= until else { return [] }
        state = .idle
        return [.deactivate(endAction)]
    }
}

/// Only your own iPhone and iPad may connect, identified by Tailscale itself.
public enum AccessPolicy {
    public struct Peer: Equatable {
        public var name: String
        public var login: String
        public var os: String
        public var tagged: Bool
        public init(name: String, login: String, os: String, tagged: Bool) {
            self.name = name; self.login = login; self.os = os; self.tagged = tagged
        }
    }

    public static func peer(fromWhois json: Data) -> Peer? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let node = root["Node"] as? [String: Any],
              let login = (root["UserProfile"] as? [String: Any])?["LoginName"] as? String else { return nil }
        return Peer(name: (node["ComputedName"] as? String) ?? (node["Name"] as? String) ?? "?", login: login,
                    os: ((node["Hostinfo"] as? [String: Any])?["OS"] as? String) ?? "",
                    tagged: !((node["Tags"] as? [String]) ?? []).isEmpty)
    }

    public static func allows(_ peer: Peer, owner: String) -> Bool {
        !peer.tagged && !owner.isEmpty && peer.login == owner && peer.os == "iOS"
    }

    public static func isTailnetAddress(_ address: String) -> Bool {
        let a = address.split(separator: "%").first.map(String.init) ?? address
        if a.lowercased().hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = a.replacingOccurrences(of: "::ffff:", with: "").split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }
}
