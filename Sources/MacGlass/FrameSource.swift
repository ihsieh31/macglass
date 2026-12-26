import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

protocol FrameSource: AnyObject {
    /// Called on the queue passed to `start`.
    var onFrame: ((CVPixelBuffer) -> Void)? { get set }
    var onAudio: ((CMSampleBuffer) -> Void)? { get set }
    var onStop: ((Error?) -> Void)? { get set }
    func start(display: CGDirectDisplayID, width: Int, height: Int, queue: DispatchQueue) async throws
    func stop() async
}

final class ScreenSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate {
    enum CaptureError: Error { case displayNotFound }

    var onFrame: ((CVPixelBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onStop: ((Error?) -> Void)?
    private var stream: SCStream?

    func start(display id: CGDirectDisplayID, width: Int, height: Int, queue: DispatchQueue) async throws {
        var target: SCDisplay?
        // A freshly created display needs a moment before the capture service lists it.
        for _ in 0..<40 where target == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            target = content.displays.first { $0.displayID == id }
            if target == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        guard let target else { throw CaptureError.displayNotFound }

        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        // Slightly faster than the display, so that no refresh is ever skipped by rounding.
        c.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.sRGB
        // The iPad's own pointer is the cursor, so it must not be in the picture as well.
        c.showsCursor = false
        c.queueDepth = 5
        c.capturesAudio = true
        c.sampleRate = 48000
        c.channelCount = 2
        c.excludesCurrentProcessAudio = true

        let s = SCStream(filter: SCContentFilter(display: target, excludingWindows: []), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        let s = stream
        stream = nil
        try? await s?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid else { return }
        if type == .audio { onAudio?(sample); return }
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer else { return }
        onFrame?(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard self.stream != nil else { return }
        onStop?(error)
    }
}

/// Draws a moving fake desktop. Lets the whole pipeline be tested without any system permission.
final class DemoSource: FrameSource {
    var onFrame: ((CVPixelBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onStop: ((Error?) -> Void)?
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var frame = 0
    private var backdrop: CGImage?

    func start(display: CGDirectDisplayID, width: Int, height: Int, queue: DispatchQueue) async throws {
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width,
                                           kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        backdrop = Self.drawBackdrop(width: width, height: height)
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick(width, height) }
        t.resume()
        timer = t
    }

    func stop() async { timer?.cancel(); timer = nil }

    private func tick(_ w: Int, _ h: Int) {
        guard let pool else { return }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        if let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), let backdrop {
            c.draw(backdrop, in: CGRect(x: 0, y: 0, width: w, height: h))
            // A window that glides back and forth, to judge smoothness by eye.
            let x = (sin(Double(frame) / 60) * 0.5 + 0.5) * Double(w) * 0.5 + Double(w) * 0.1
            Self.drawWindow(c, CGRect(x: x, y: Double(h) * 0.25, width: Double(w) * 0.3, height: Double(h) * 0.4), title: "Frame \(frame)", scale: Double(w) / 1180)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        frame += 1
        onFrame?(pb)
        if let s = Self.tone(from: frame * 800, count: 800) { onAudio?(s) }
    }

    /// A steady tone, far too quiet to hear, in the same form the real capture delivers.
    private static func tone(from start: Int, count: Int) -> CMSampleBuffer? {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(count)
        for c in 0..<2 { for i in 0..<count { pcm.floatChannelData![c][i] = Float(sin(Double(start + i) * 2 * .pi * 440 / 48000) * 0.004) } }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: CMTime(value: Int64(start), timescale: 48000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return sample
    }

    private static func drawBackdrop(width: Int, height: Int) -> CGImage? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let w = Double(width), h = Double(height), s = w / 1180
        let colors = [CGColor(red: 0.04, green: 0.14, blue: 0.42, alpha: 1), CGColor(red: 0.16, green: 0.50, blue: 0.86, alpha: 1), CGColor(red: 0.98, green: 0.66, blue: 0.52, alpha: 1)] as CFArray
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.6, 1])!, start: .zero, end: CGPoint(x: w * 0.4, y: h), options: [.drawsAfterEndLocation])
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.75))
        c.fill(CGRect(x: 0, y: h - 26 * s, width: w, height: 26 * s))
        text(c, "  Finder   檔案   編輯   顯示方式   前往   視窗   輔助說明", at: CGPoint(x: 16 * s, y: h - 19 * s), size: 13 * s, color: .black)
        drawWindow(c, CGRect(x: w * 0.52, y: h * 0.18, width: w * 0.42, height: h * 0.62), title: "閱讀測試", scale: s)
        for (i, line) in ["清晰度測試：文字邊緣應該銳利，沒有色邊。", "The quick brown fox jumps over the lazy dog.", "0123456789 !@#$%^&*() {}[] <>", "永和九年，歲在癸丑，暮春之初。"].enumerated() {
            text(c, line, at: CGPoint(x: w * 0.545, y: h * 0.68 - Double(i) * 28 * s), size: 14 * s, color: .black)
        }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
        let dock = CGRect(x: w * 0.28, y: 8 * s, width: w * 0.44, height: 62 * s)
        c.addPath(CGPath(roundedRect: dock, cornerWidth: 18 * s, cornerHeight: 18 * s, transform: nil)); c.fillPath()
        for i in 0..<9 {
            c.setFillColor(NSColor(hue: CGFloat(i) / 9, saturation: 0.65, brightness: 0.95, alpha: 1).usingColorSpace(.sRGB)!.cgColor)
            c.addPath(CGPath(roundedRect: CGRect(x: dock.minX + (12 + Double(i) * 55) * s, y: 16 * s, width: 46 * s, height: 46 * s), cornerWidth: 11 * s, cornerHeight: 11 * s, transform: nil)); c.fillPath()
        }
        return c.makeImage()
    }

    private static func drawWindow(_ c: CGContext, _ r: CGRect, title: String, scale s: Double) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 30 * s, color: CGColor(gray: 0, alpha: 0.35))
        c.setFillColor(CGColor(gray: 0.98, alpha: 1))
        c.addPath(CGPath(roundedRect: r, cornerWidth: 14 * s, cornerHeight: 14 * s, transform: nil)); c.fillPath()
        c.restoreGState()
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFillColor(color.usingColorSpace(.sRGB)!.cgColor)
            c.fillEllipse(in: CGRect(x: r.minX + (14 + Double(i) * 20) * s, y: r.maxY - 26 * s, width: 12 * s, height: 12 * s))
        }
        text(c, title, at: CGPoint(x: r.minX + 90 * s, y: r.maxY - 25 * s), size: 13 * s, color: .darkGray)
    }

    private static func text(_ c: CGContext, _ string: String, at p: CGPoint, size: Double, color: NSColor) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]))
        c.textPosition = p
        CTLineDraw(line, c)
    }
}
