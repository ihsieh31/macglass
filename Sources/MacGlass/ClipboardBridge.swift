import AppKit

/// Shares copied text between the Mac and the iPad while connected.
@MainActor
final class ClipboardBridge {
    var onChange: ((String) -> Void)?
    private var timer: Timer?
    private var seen = NSPasteboard.general.changeCount
    private static let limit = 500_000

    func start() {
        seen = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func set(_ text: String) {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(text, forType: .string)
        seen = p.changeCount
    }

    private func poll() {
        let p = NSPasteboard.general
        guard p.changeCount != seen else { return }
        seen = p.changeCount
        // Password managers mark secrets with this type; those stay on the Mac.
        guard !(p.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")),
              let text = p.string(forType: .string), text.utf8.count <= Self.limit else { return }
        onChange?(text)
    }
}
