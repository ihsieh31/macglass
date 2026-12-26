import Foundation

/// Seconds on a clock that never jumps.
func monotonicNow() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

enum Paths {
    static let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacGlass")
    static let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MacGlass.log")
}

enum Log {
    private static let queue = DispatchQueue(label: "log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private static var handle: FileHandle? = {
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: Paths.log.path)[.size] as? Int, size > 5_000_000 { try? fm.removeItem(at: Paths.log) }
        if !fm.fileExists(atPath: Paths.log.path) { fm.createFile(atPath: Paths.log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let h = try? FileHandle(forWritingTo: Paths.log)
        _ = try? h?.seekToEnd()
        return h
    }()

    /// Call before leaving, so the last lines are not lost.
    static func flush() { queue.sync {} }

    static func info(_ message: String) {
        queue.async {
            let line = "\(formatter.string(from: Date())) \(message)\n"
            try? handle?.write(contentsOf: Data(line.utf8))
            if isatty(STDOUT_FILENO) != 0 || ProcessInfo.processInfo.environment["MACGLASS_STDOUT"] != nil { print(line, terminator: ""); fflush(stdout) }
        }
    }
}

enum Shell {
    /// Runs a tool and returns its output, or nil when it fails or takes longer than `timeout`.
    static func run(_ path: String, _ arguments: [String], timeout: Double = 20, input: Data? = nil) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        // Without this Tailscale's program tries to open its window when started from the background.
        p.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        let out = Pipe(), inn = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = input == nil ? FileHandle.nullDevice : inn
        guard (try? p.run()) != nil else { return nil }
        if let input { inn.fileHandleForWriting.write(input); try? inn.fileHandleForWriting.close() }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return p.terminationStatus == 0 ? data : nil
    }
}

struct Settings: Codable {
    var endAction = "displaySleep"
    var density = 1.0
    var audio = true
    var substitutesShortcuts = true

    private static let file = Paths.support.appendingPathComponent("settings.json")

    static func load() -> Settings {
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Settings() }
        return s
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}
