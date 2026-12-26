import CoreVideo
import Foundation
import MacGlassCore

/// Newest frame in, encoded frame out, never more in flight than the network can swallow.
///
/// Wire format, little endian:
///   setup: u8 1, u8 codec, u16 width, u16 height, u8 nameLength, name, configuration record
///   frame: u8 2, u8 flags (1 = key frame), u16 time of capture in ms, u32 sequence, encoded data
///   ack from the iPad: u32 sequence
final class VideoStreamer: @unchecked Sendable {
    struct Stats { var fps = 0; var megabits = 0.0; var latency = 0.0; var bitrate = 0.0 }

    let queue = DispatchQueue(label: "video", qos: .userInteractive)
    private let pacer = FramePacer()
    /// Replacing the encoder starts a new generation; late frames from older ones are ignored.
    private var encoder: VideoEncoder? { didSet { generation += 1; encoding = 0 } }
    private var generation = 0
    private var socket: ClientConnection?
    private var codec = VideoEncoder.Codec.hevc
    private var size = (w: 0, h: 0)

    private var pending: CVPixelBuffer? { didSet { pendingAt = monotonicNow() } }
    private var pendingAt = 0.0
    private var latest: CVPixelBuffer?
    private var latestAt = 0.0
    private var sharpenLeft = 0
    private var encoding = 0
    private var needsKey = true
    private var sequence: UInt32 = 0
    private var captured: [UInt32: Double] = [:]
    private var ticker: DispatchSourceTimer?

    private var sentFrames: [(at: Double, bytes: Int)] = []
    private var latency = 0.0
    /// Seconds spent in each stage since the last report.
    private var arrived = 0
    private var encodeTimes: [Double] = [], deliveryTimes: [Double] = [], sentAt: [UInt32: Double] = [:]

    init() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.03, leeway: .milliseconds(3))
        t.setEventHandler { [weak self] in self?.idleTick() }
        t.resume()
        ticker = t
    }

    func attach(_ connection: ClientConnection, codec: VideoEncoder.Codec) {
        queue.async {
            self.socket = connection
            self.codec = codec
            self.encoder = nil
            self.pacer.reset()
            self.pacer.steady = false
            self.captured = [:]
            self.sentAt = [:]
            self.needsKey = true
            // Show something immediately even if the screen is not changing.
            if let latest = self.latest { self.pending = latest }
            self.pump()
        }
    }

    func detach(_ connection: ClientConnection) {
        queue.async { if self.socket === connection { self.socket = nil; self.encoder = nil } }
    }

    func setSize(width: Int, height: Int) {
        queue.async {
            self.size = (width, height)
            self.pacer.prepare(pixels: width * height)
            self.encoder = nil
            self.latest = nil
            self.pending = nil
            self.needsKey = true
        }
    }

    func setWatching(_ on: Bool) { queue.async { self.pacer.steady = on } }

    func requestKeyFrame() {
        queue.async {
            self.needsKey = true
            if self.pending == nil { self.pending = self.latest }
            self.pump()
        }
    }

    /// Must be called on `queue`.
    func push(_ buffer: CVPixelBuffer) {
        latest = buffer
        latestAt = monotonicNow()
        sharpenLeft = 3
        arrived += 1
        pending = buffer
        pump()
    }

    func ack(_ sequence: UInt32) {
        queue.async {
            let now = monotonicNow()
            self.pacer.didAck(seq: sequence, now: now)
            if let at = self.captured[sequence] { self.latency += ((now - at) - self.latency) * 0.1 }
            if let at = self.sentAt[sequence] { self.deliveryTimes.append(now - at) }
            self.captured = self.captured.filter { $0.key > sequence }
            self.sentAt = self.sentAt.filter { $0.key > sequence }
            self.pump()
        }
    }

    func stats(_ reply: @escaping (Stats) -> Void) {
        queue.async {
            let now = monotonicNow()
            self.sentFrames.removeAll { now - $0.at > 1 }
            reply(Stats(fps: self.sentFrames.count, megabits: Double(self.sentFrames.reduce(0) { $0 + $1.bytes }) * 8 / 1e6,
                        latency: self.latency * 1000, bitrate: self.pacer.bitrate / 1e6))
        }
    }

    /// Where the delay comes from: compressing on the Mac, or travelling to the iPad and being unpacked there.
    func report() {
        queue.async {
            guard !self.deliveryTimes.isEmpty else { return }
            func line(_ v: [Double]) -> String {
                let s = v.sorted()
                func at(_ p: Double) -> Int { Int(s[min(s.count - 1, Int(Double(s.count) * p))] * 1000) }
                return s.isEmpty ? "-" : "\(at(0.5))/\(at(0.95))/\(at(1)) ms"
            }
            Log.info("video: \(self.deliveryTimes.count) of \(self.arrived) frames, encode \(line(self.encodeTimes)), delivery \(line(self.deliveryTimes)) (middle/95%/worst), budget \(Int(self.pacer.bitrate / 1e6)) Mbps, base \(Int(self.pacer.baseDelay * 1000)) ms, queue \(Int(self.pacer.queueDelay * 1000)) ms")
            self.encodeTimes = []; self.deliveryTimes = []; self.arrived = 0
        }
    }

    /// Once the picture stands still, send it again so leftover compression blur disappears.
    private func idleTick() {
        guard socket != nil, pending == nil, sharpenLeft > 0, let latest else { return pump() }
        let wait = sharpenLeft == 3 ? 0.10 : 0.25
        guard monotonicNow() - latestAt > wait else { return }
        sharpenLeft -= 1
        pending = latest
        pump()
    }

    private func pump() {
        guard let frame = pending, socket != nil, encoding < 2 else { return }
        let now = monotonicNow()
        guard pacer.inflightCount + encoding < pacer.maxInflight, pacer.canSend(now: now) else { return }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        if encoder == nil || encoder?.width != w || encoder?.height != h {
            encoder = VideoEncoder(codec: codec, width: w, height: h, bitrate: pacer.bitrate)
            needsKey = true
        }
        guard let encoder else { Log.info("no hardware encoder for \(w)x\(h)"); pending = nil; return }
        encoder.setBitrate(pacer.bitrate)
        let taken = pendingAt
        pending = nil
        let key = needsKey
        needsKey = false
        encoding += 1
        let mine = generation
        encoder.encode(frame, forceKey: key) { [weak self] output in
            self?.queue.async {
                guard let self, self.generation == mine, let encoder = self.encoder, let socket = self.socket else { return }
                self.encoding -= 1
                self.encodeTimes.append(monotonicNow() - now)
                if let output { self.transmit(output, taken: taken, capturedAt: now, encoder: encoder, to: socket) } else { self.needsKey = true }
                self.pump()
            }
        }
    }

    private func transmit(_ output: VideoEncoder.Output, taken: Double, capturedAt: Double, encoder: VideoEncoder, to socket: ClientConnection) {
        if let setup = output.setup {
            var m = Data([1, encoder.codec.rawValue])
            m.append(le: UInt16(encoder.width)); m.append(le: UInt16(encoder.height))
            m.append(UInt8(setup.codec.utf8.count)); m.append(contentsOf: setup.codec.utf8)
            m.append(setup.record)
            socket.send(.binary, m)
        }
        sequence &+= 1
        var m = Data(capacity: output.data.count + 8)
        m.append(contentsOf: [2, output.isKey ? 1 : 0])
        m.append(le: UInt16(truncatingIfNeeded: Int(taken * 1000)))
        m.append(le: sequence)
        m.append(output.data)
        socket.send(.binary, m)
        let now = monotonicNow()
        pacer.didSend(seq: sequence, bytes: m.count, now: now)
        captured[sequence] = capturedAt
        sentAt[sequence] = now
        sentFrames.append((now, m.count))
    }
}

extension Data {
    mutating func append<T: FixedWidthInteger>(le value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
