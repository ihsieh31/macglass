import AppKit
import CPrivate
import Foundation
import MacGlassCore

@MainActor
final class AppController {
    private let demo: Bool
    private let server: Server
    private nonisolated let video = VideoStreamer()
    private nonisolated let audio = AudioStreamer()
    private nonisolated let input = InputInjector()
    private let display = DisplayController()
    private let power = PowerController()
    private let speakers = SpeakerSilencer()
    private let clipboard = ClipboardBridge()
    private let tailscale = Tailscale()
    private let doorbell = Doorbell()
    private var settings = Settings.load()
    private var lifecycle = SessionLifecycle()

    private var control: ClientConnection?
    private var token = ""
    private var viewport = (w: 1180.0, h: 788.0, s: 2.0)
    private var source: FrameSource?
    private var lastHeard = 0.0
    private var lastLocked: Bool?
    private var lastReport = 0.0
    /// The page this app ships with, and when an iPad last turned up with an older one.
    private let webVersion: String
    private var outdatedSince = -Double.infinity
    private var ticker: Timer?
    /// Switching displays takes seconds; steps run strictly one after another.
    private var work: Task<Void, Never>?
    private var wakeHosts: [String] = []

    init(demo: Bool, webRoot: URL) {
        self.demo = demo
        server = Server(webRoot: webRoot)
        let worker = (try? String(contentsOf: webRoot.appendingPathComponent("sw.js"), encoding: .utf8)) ?? ""
        webVersion = worker.firstMatch(of: #/const VERSION = '(\w+)'/#).map { String($0.1) } ?? ""
        lifecycle.endAction = EndAction(rawValue: settings.endAction) ?? .displaySleep
        input.setSubstitution(settings.substitutesShortcuts)
        input.dryRun = demo
        input.onDryRun = { Log.info("input: \($0)") }
    }

    // MARK: Start

    /// `secure` with the demo tests the real HTTPS path, still with a fake desktop and no real input.
    func start(port: UInt16, secure: Bool = true) {
        let server = server
        server.statusJSON = { ["app": "MacGlass", "ready": true] }
        server.onSocket = { [weak self] c, r in
            // Sockets are wired up on the network queue so that no early message is missed.
            self?.wire(c, r)
        }
        clipboard.onChange = { [weak self] text in self?.control?.send(json: ["t": "clip", "text": text]) }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }

        if demo, !secure {
            server.allowedOrigins = ["http://localhost:\(port)", "http://127.0.0.1:\(port)"]
            server.start(.localDemo(port: port)) { ok in if !ok { exit(1) } }
            return
        }
        if !demo {
            display.recoverFromCrash()
            speakers.recoverFromCrash()
            power.updateStandby(lifecycle.endAction)
            doorbell.start()
        }
        let demo = demo
        let tailscale = tailscale
        let started: @MainActor @Sendable ([String]) -> Void = { [weak self] hosts in
            self?.wakeHosts = hosts
            self?.scheduleCertificateRefresh()
        }
        Task.detached {
            while true {
                if let id = Tailscale.identity(), let certificate = Tailscale.certificate(domain: id.domain) {
                    server.allowedOrigins = [port == 443 ? "https://\(id.domain)" : "https://\(id.domain):\(port)"]
                    server.authorize = { address in
                        if demo { return "demo" }
                        let r = tailscale.check(address: address, owner: id.owner)
                        return r.allowed ? r.name : nil
                    }
                    let hosts = Doorbell.hosts()
                    let ok = await withCheckedContinuation { done in
                        var answered = false
                        server.start(.tailnet(certificate: certificate, port: port)) { ok in if !answered { answered = true; done.resume(returning: ok) } }
                    }
                    if ok {
                        Log.info("ready at https://\(id.domain)")
                        await started(hosts)
                        return
                    }
                    server.stop()
                } else {
                    Log.info("Tailscale is not ready, trying again")
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// The simplest reliable renewal: launchd starts us again and the certificate is loaded fresh.
    private func scheduleCertificateRefresh() {
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lifecycle.state == .idle else { return }
                Log.info("daily restart to refresh the certificate")
                Log.flush()
                exit(0)
            }
        }
    }

    // MARK: Sockets

    private nonisolated func wire(_ c: ClientConnection, _ r: HTTPRequest) {
        switch r.path {
        case "/ws/control":
            c.onMessage = { [weak self] m in
                guard case .text(let text) = m, let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let t = o["t"] as? String else { return }
                self?.receive(t, o, c)
            }
            c.onClose = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.controlClosed(c) } } }
        case "/ws/video":
            let token = r.query["s"] ?? "", codec: VideoEncoder.Codec = r.query["codec"] == "h264" ? .h264 : .hevc
            c.onMessage = { [weak self] m in
                guard case .binary(let d) = m, d.count == 4 else { return }
                self?.video.ack([UInt8](d).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            }
            c.onClose = { [weak self] in self?.video.detach(c) }
            DispatchQueue.main.async { MainActor.assumeIsolated { if token == self.token, !token.isEmpty { self.video.attach(c, codec: codec) } else { c.close() } } }
        case "/ws/audio":
            let token = r.query["s"] ?? "", plain = r.query["codec"] == "pcm"
            c.onClose = { [weak self] in self?.audio.detach(c) }
            DispatchQueue.main.async { MainActor.assumeIsolated { if token == self.token, !token.isEmpty { self.audio.attach(c, plain: plain) } else { c.close() } } }
        default:
            c.close()
        }
    }

    /// Mouse and keyboard go straight to the input queue; everything else is handled on the main thread.
    private nonisolated func receive(_ t: String, _ o: [String: Any], _ c: ClientConnection) {
        func n(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        let mods = Modifiers(rawValue: UInt8(clamping: Int(n("f"))))
        switch t {
        case "m", "d", "u", "w", "k", "rel":
            guard c.isActiveController else { return }
            switch t {
            case "m": input.move(x: n("x"), y: n("y"), mods: mods)
            case "d", "u": input.button(Int(n("b")), down: t == "d", x: n("x"), y: n("y"), mods: mods)
            case "w": input.wheel(dx: n("dx"), dy: n("dy"), mods: mods)
            case "k": input.key(code: o["c"] as? String ?? "", down: n("d") == 1, repeating: n("r") == 1, mods: mods)
            default: input.releaseAll()
            }
        case "ping":
            c.send(json: ["t": "pong", "at": n("at")])
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.control === c { self.lastHeard = monotonicNow() } } }
        default:
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(t, o, c) } }
        }
    }

    private func handle(_ t: String, _ o: [String: Any], _ c: ClientConnection) {
        func n(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        if t == "hello" { return hello(o, c) }
        guard control === c else { return }
        switch t {
        case "size":
            viewport = (n("w") ?? viewport.w, n("h") ?? viewport.h, n("s") ?? viewport.s)
            reconfigure()
        case "key": video.requestKeyFrame()
        case "watch": video.setWatching((o["v"] as? NSNumber)?.boolValue ?? false)
        case "act": action(o["n"] as? String ?? "")
        case "clip": if let text = o["text"] as? String, !demo { clipboard.set(text) }
        case "set": change(o["k"] as? String ?? "", o["v"])
        case "probe": Log.info("iPad: \(String(describing: o["d"] ?? "").prefix(600))")
        case "bye":
            run(lifecycle.userEnded())
            c.send(json: ["t": "ended", "action": lifecycle.endAction.rawValue])
        default: break
        }
    }

    private func hello(_ o: [String: Any], _ c: ClientConnection) {
        let missing = demo ? [] : Permissions.missing()
        guard missing.isEmpty else {
            c.send(json: ["t": "problem", "code": "permissions", "missing": missing])
            return
        }
        // An iPad opens the page it kept. Not starting yet gives it the moment it needs to switch to the new one.
        if o["v"] as? String != webVersion {
            let since = monotonicNow() - outdatedSince
            if since > 60 { outdatedSince = monotonicNow() }
            if since > 60 || since < 12 {
                Log.info("\(c.peerName) has an older page, updating it")
                c.send(json: ["t": "problem", "code": "update"])
                c.close(after: 13)
                return
            }
        }
        if let old = control, old !== c { old.isActiveController = false; old.send(json: ["t": "replaced"]); old.close(after: 2) }
        control = c
        c.isActiveController = true
        lastHeard = monotonicNow()
        lastLocked = nil
        token = UUID().uuidString
        func n(_ k: String, _ d: Double) -> Double { (o[k] as? NSNumber)?.doubleValue ?? d }
        viewport = (n("w", 1180), n("h", 788), n("s", 2))
        Log.info("connected: \(c.peerName) viewport \(viewport)")
        c.send(json: ["t": "welcome", "s": token, "name": Host.current().localizedName ?? "Mac", "settings": settingsJSON, "demo": demo,
                      "wake": ["hosts": wakeHosts, "port": Doorbell.port]])
        let effects = lifecycle.clientConnected()
        if effects.isEmpty { reconfigure() } else { run(effects) }
    }

    private func controlClosed(_ c: ClientConnection) {
        guard control === c else { return }
        control = nil
        token = ""
        input.releaseAll()
        Log.info("connection lost")
        run(lifecycle.clientLost(now: monotonicNow()))
    }

    private func tick() {
        if let c = control, monotonicNow() - lastHeard > 7 { Log.info("iPad stopped answering"); c.close() }
        run(lifecycle.tick(now: monotonicNow()))
        if !demo { power.updateStandby(lifecycle.endAction) }
        guard let c = control else { return }
        let locked = !demo && PowerController.isLocked
        if locked != lastLocked { lastLocked = locked; c.send(json: ["t": "lock", "v": locked]) }
        if monotonicNow() - lastReport > 5 { lastReport = monotonicNow(); video.report(); audio.report() }
        video.stats { s in c.send(json: ["t": "stats", "fps": s.fps, "mbps": s.megabits, "ms": s.latency, "budget": s.bitrate]) }
    }

    // MARK: Turning remote mode on and off

    private var geometry: DisplayGeometry {
        DisplayGeometry(viewportWidth: viewport.w, viewportHeight: viewport.h, scale: viewport.s, density: settings.density)
    }

    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { await previous?.value; await step() }
    }

    private func run(_ effects: [SessionLifecycle.Effect]) {
        for effect in effects {
            switch effect {
            case .activate:
                enqueue { [self] in
                    if !demo { speakers.begin(); power.begin(); clipboard.start() }
                    await show()
                }
            case .deactivate(let action):
                input.releaseAll()
                enqueue { [self] in
                    await source?.stop()
                    source = nil
                    clipboard.stop()
                    guard !demo else { return }
                    await display.deactivate()
                    speakers.end()
                    // Someone may have reconnected while the screen was being restored.
                    if lifecycle.state == .idle { power.end(action) }
                }
            }
        }
    }

    private func reconfigure() { enqueue { [self] in if lifecycle.state == .active { await show() } } }

    private var shown: (DisplayGeometry, CGDirectDisplayID)?

    private func show() async {
        let g = geometry
        let target: DisplayController.Active
        if demo {
            target = .init(id: 0, bounds: CGRect(x: 0, y: 0, width: g.points.w, height: g.points.h), mode: .virtualOnly)
        } else {
            target = await display.activate(g)
        }
        input.setBounds(target.bounds)
        defer { if !demo { display.fitWindows() } }
        // Without the virtual display the Mac keeps its own shape, so scale it into the iPad's pixels.
        var pixels = g.pixels
        if target.mode == .darkScreenOnly {
            let k = min(Double(pixels.w) / target.bounds.width, Double(pixels.h) / target.bounds.height)
            pixels = (Int(target.bounds.width * k / 2) * 2, Int(target.bounds.height * k / 2) * 2)
        }
        if source == nil || shown?.0 != g || shown?.1 != target.id {
            await source?.stop()
            source = nil
            video.setSize(width: pixels.w, height: pixels.h)
            await startCapture(target.id, pixels)
            shown = (g, target.id)
        } else {
            video.requestKeyFrame()
        }
        control?.send(json: ["t": "display", "w": target.bounds.width, "h": target.bounds.height, "pw": pixels.w, "ph": pixels.h, "mode": target.mode.rawValue])
    }

    private func startCapture(_ id: CGDirectDisplayID, _ pixels: (w: Int, h: Int)) async {
        let s: FrameSource = demo ? DemoSource() : ScreenSource()
        s.onFrame = { [video] in video.push($0) }
        s.onAudio = { [audio] in audio.push($0) }
        s.onStop = { [weak self] error in
            Log.info("capture stopped: \(error.map { "\($0)" } ?? "")")
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureStopped() } }
        }
        do {
            try await s.start(display: id, width: pixels.w, height: pixels.h, queue: video.queue)
            source = s
        } catch {
            Log.info("capture failed to start: \(error)")
            control?.send(json: ["t": "problem", "code": "capture"])
        }
    }

    private func captureStopped() {
        source = nil
        guard lifecycle.state == .active else { return }
        enqueue { [self] in
            try? await Task.sleep(for: .milliseconds(400))
            if lifecycle.state == .active, source == nil { await show() }
        }
    }

    // MARK: Settings and buttons

    private var settingsJSON: [String: Any] {
        ["endAction": settings.endAction, "density": settings.density, "audio": settings.audio, "substitutesShortcuts": settings.substitutesShortcuts]
    }

    private func change(_ key: String, _ value: Any?) {
        switch key {
        case "endAction":
            guard let a = (value as? String).flatMap(EndAction.init) else { return }
            settings.endAction = a.rawValue
            lifecycle.endAction = a
        case "density":
            guard let d = (value as? NSNumber)?.doubleValue else { return }
            settings.density = min(max(d, 0.8), 1.6)
            reconfigure()
        case "audio": settings.audio = (value as? NSNumber)?.boolValue ?? true
        case "substitutesShortcuts":
            settings.substitutesShortcuts = (value as? NSNumber)?.boolValue ?? true
            input.setSubstitution(settings.substitutesShortcuts)
        default: return
        }
        if !demo { settings.save() }
    }

    private func action(_ name: String) {
        switch name {
        case "missionControl": input.chord(126, .control)
        case "spotlight": input.chord(49, .command)
        case "appSwitch": input.chord(48, .command)
        case "spaceLeft": input.chord(123, .control)
        case "spaceRight": input.chord(124, .control)
        case "hide": input.chord(4, .command)
        case "inputSource": input.chord(49, .control)
        case "escape": input.chord(53, [])
        case "lock": if !demo { _ = MGLockScreen() }
        default: Log.info("unknown action \(name)")
        }
    }
}

enum Permissions {
    static func missing() -> [String] {
        var out: [String] = []
        if !CGPreflightScreenCaptureAccess() { out.append("screen") }
        if !AXIsProcessTrusted() { out.append("accessibility") }
        return out
    }

    /// Shows the system's own dialogs once, then waits and restarts, since a grant only counts for a new process.
    static func requestIfNeeded() {
        guard !missing().isEmpty else { return }
        Log.info("missing permissions: \(missing())")
        _ = CGRequestScreenCaptureAccess()
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            guard let me = Bundle.main.executablePath else { return }
            DispatchQueue.global().async {
                if Shell.run(me, ["--check-permissions"]) != nil { Log.info("permissions granted, restarting"); Log.flush(); exit(0) }
            }
        }
    }
}
