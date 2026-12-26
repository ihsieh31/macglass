import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
if arguments.contains("--check-permissions") { exit(Permissions.missing().isEmpty ? 0 : 1) }

func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

let demo = arguments.contains("--demo")
let port = value(after: "--port").flatMap(UInt16.init) ?? (demo ? 8787 : 443)
let webRoot = value(after: "--web").map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!.appendingPathComponent("Web")

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if arguments.contains("--rehearse") {
    Task { @MainActor in await Rehearsal.run(); Log.flush(); exit(0) }
    app.run()
}
if arguments.contains("--check-sound") {
    Task { @MainActor in await Rehearsal.checkSound(); Log.flush(); exit(0) }
    app.run()
}
let controller = MainActor.assumeIsolated { AppController(demo: demo, webRoot: webRoot) }
MainActor.assumeIsolated {
    if !demo { Permissions.requestIfNeeded() }
    controller.start(port: port, secure: !demo || arguments.contains("--tls"))
}
app.run()
