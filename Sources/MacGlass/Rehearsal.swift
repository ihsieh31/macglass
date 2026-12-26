import AppKit
import AVFoundation
import CoreVideo
import Foundation
import MacGlassCore

/// Runs one complete session without an iPad and logs how each step went, then puts everything back.
/// It only follows this fixed script: no network, no clicks, no typing.
@MainActor
enum Rehearsal {
    static func run() async {
        func say(_ s: String) { Log.info("rehearsal: \(s)") }
        // Leaving the process undoes every display change, so a hang can never strand the Mac in the dark.
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { Log.info("rehearsal: took too long, leaving"); usleep(200_000); exit(2) }

        guard Permissions.missing().isEmpty else { say("missing permissions \(Permissions.missing())"); return }
        let display = DisplayController(), power = PowerController(), input = InputInjector(), source = ScreenSource()
        let before = DisplayController.online(), main = CGMainDisplayID(), sizeBefore = CGDisplayBounds(main).size
        let wasAsleep = CGDisplayIsAsleep(main) != 0, locked = PowerController.isLocked
        let windows = DisplayController.windowFrames(), brightness = DisplayController.brightness(main)
        say("start: displays \(before) main \(main) \(sizeBefore) asleep \(wasAsleep) locked \(locked) windows \(windows.count) brightness \(brightness)")

        let t0 = monotonicNow()
        func since() -> String { String(format: "%.2f s", monotonicNow() - t0) }
        power.begin()
        let geometry = DisplayGeometry(viewportWidth: 1180, viewportHeight: 820, scale: 2, density: 1)
        let shown = await display.activate(geometry)
        say("display ready after \(since()): mode \(shown.mode.rawValue) \(shown.bounds) scale \(CGDisplayCopyDisplayMode(shown.id).map { $0.pixelWidth / max(1, $0.width) } ?? 0) online \(DisplayController.online()) asleep \(CGDisplayIsAsleep(shown.id) != 0)")

        display.fitWindows()

        let queue = DispatchQueue(label: "rehearsal")
        var frames = 0, last: CVPixelBuffer?, firstAt: Double?
        source.onFrame = { b in frames += 1; last = b; if firstAt == nil { firstAt = monotonicNow() } }
        var sounds = 0
        source.onAudio = { _ in sounds += 1 }
        source.onStop = { Log.info("rehearsal: capture stopped by itself: \($0.map { "\($0)" } ?? "")") }
        do {
            try await source.start(display: shown.id, width: geometry.pixels.w, height: geometry.pixels.h, queue: queue)
            say("capture started after \(since())")
        } catch { say("capture failed: \(error)") }

        input.setBounds(shown.bounds)
        for i in 0...60 {
            input.move(x: 0.3 + Double(i) / 150, y: 0.5, mods: [])
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .milliseconds(1500))
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let wanted = CGPoint(x: shown.bounds.minX + 0.7 * shown.bounds.width, y: shown.bounds.midY)
        say("pointer at \(pointer), expected \(wanted)")
        queue.sync {
            say("frames \(frames), first after \(firstAt.map { String(format: "%.2f s", $0 - t0) } ?? "never")")
            if let last {
                say("picture \(CVPixelBufferGetWidth(last))x\(CVPixelBufferGetHeight(last)) brightness \(brightnessRange(last))")
                // Only the lock screen is ever kept as a picture, never the desktop.
                if PowerController.isLocked { save(last) }
            }
        }

        let sample = queue.sync { () -> (CVPixelBuffer?, Int) in (last, sounds) }
        say("sound packets \(sample.1)")
        if let picture = sample.0 {
            for codec in [VideoEncoder.Codec.hevc, .h264] { say("\(codec): \(await compress(picture, codec))") }
        }

        await source.stop()
        await display.deactivate()
        let after = DisplayController.windowFrames()
        func differs(_ a: CGRect, _ b: CGRect) -> Bool {
            max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height)) > 2
        }
        let moved = zip(windows, after).filter { differs($0, $1) }.count
        say("restored after \(since()): displays \(DisplayController.online()) main \(CGMainDisplayID()) \(CGDisplayBounds(CGMainDisplayID()).size) windows \(after.count) moved \(moved) brightness \(DisplayController.brightness(CGMainDisplayID()))")
        power.end(wasAsleep ? .displaySleep : .stayOn)
        try? await Task.sleep(for: .seconds(2))
        say("end: asleep \(CGDisplayIsAsleep(CGMainDisplayID()) != 0) locked \(PowerController.isLocked)")
    }

    /// Checks that the iPad still gets the Mac's sound while the Mac's speakers are silent. Waits until nothing is audible first.
    static func checkSound() async {
        func say(_ s: String) { Log.info("sound check: \(s)") }
        let speakers = SpeakerSilencer(), source = ScreenSource(), queue = DispatchQueue(label: "sound check")
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) { speakers.end(); Log.info("sound check: took too long, leaving"); usleep(200_000); exit(2) }
        var peak: Float = 0
        source.onAudio = { sample in
            try? sample.withAudioBufferList { list, _ in
                for b in list { for v in UnsafeBufferPointer(start: b.mData?.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4) { peak = max(peak, abs(v)) } }
            }
        }
        func listen(_ seconds: Double) async -> Float {
            queue.sync { peak = 0 }
            try? await Task.sleep(for: .seconds(seconds))
            return queue.sync { peak }
        }
        do { try await source.start(display: CGMainDisplayID(), width: 320, height: 208, queue: queue) } catch { return say("capture failed: \(error)") }
        var tries = 0
        while await listen(1) > 0.0001 { tries += 1; if tries > 30 { await source.stop(); return say("the Mac is playing something, not testing now") } }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macglass-tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        tone.frameLength = 48000
        for c in 0..<2 { for i in 0..<48000 { tone.floatChannelData![c][i] = Float(sin(Double(i) * 2 * .pi * 440 / 48000) * 0.05) } }
        do { let out = try AVAudioFile(forWriting: file, settings: format.settings); try out.write(from: tone) } catch { say("no test tone: \(error)") }

        speakers.begin()
        let muted = SpeakerSilencer.currentOutput().flatMap(SpeakerSilencer.isMuted)
        async let heard = listen(1.6)
        await Task.detached { _ = Shell.run("/usr/bin/afplay", [file.path], timeout: 5) }.value
        let loudest = await heard
        speakers.end()
        let after = SpeakerSilencer.currentOutput().flatMap(SpeakerSilencer.isMuted)
        await source.stop()
        try? FileManager.default.removeItem(at: file)
        say("speakers muted \(muted.map(String.init) ?? "?"), the iPad would get \(String(format: "%.3f", loudest)) of 0.050, muted afterwards \(after.map(String.init) ?? "?")")
    }

    /// Runs a real captured picture through the same encoder a session uses.
    private static func compress(_ picture: CVPixelBuffer, _ codec: VideoEncoder.Codec) async -> String {
        guard let encoder = VideoEncoder(codec: codec, width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture), bitrate: 25e6) else { return "no encoder" }
        let started = monotonicNow()
        let result: String = await withCheckedContinuation { done in
            encoder.encode(picture, forceKey: true) { output in
                guard let output else { return done.resume(returning: "failed") }
                let ms = Int((monotonicNow() - started) * 1000)
                done.resume(returning: "\(output.data.count) bytes in \(ms) ms, key \(output.isKey), setup \(output.setup?.codec ?? "none")")
            }
        }
        withExtendedLifetime(encoder) {}
        return result
    }

    private nonisolated static func brightnessRange(_ b: CVPixelBuffer) -> String {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(b, 0)?.assumingMemoryBound(to: UInt8.self) else { return "?" }
        let row = CVPixelBufferGetBytesPerRowOfPlane(b, 0), w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        var low = 255, high = 0, sum = 0, n = 0
        for y in stride(from: 0, to: h, by: 16) { for x in stride(from: 0, to: w, by: 16) { let v = Int(base[y * row + x]); low = min(low, v); high = max(high, v); sum += v; n += 1 } }
        return "min \(low) mean \(sum / max(1, n)) max \(high)"
    }

    private nonisolated static func save(_ b: CVPixelBuffer) {
        let rep = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: b))
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: Paths.support.appendingPathComponent("lock-screen-test.png"))
    }
}
