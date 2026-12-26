import AVFoundation
import Foundation

/// Sends the Mac's sound in 20 ms packets: as Opus, or as plain 16-bit samples to an iPad that cannot unpack Opus.
final class AudioStreamer: @unchecked Sendable {
    private static let packetFrames: AVAudioFrameCount = 960
    private let queue = DispatchQueue(label: "audio", qos: .userInteractive)
    private var socket: ClientConnection?
    private var converter: AVAudioConverter?
    private var fifo: [[Float]] = [[], []]
    private var quietPackets = 0
    private var plain = false
    /// Loudest sample and number of packets since the last report.
    private var peak: Float = 0, packets = 0

    private static let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
    private static let output: AVAudioFormat = {
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                            mFramesPerPacket: packetFrames, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &d)!
    }()

    func attach(_ connection: ClientConnection, plain: Bool) {
        queue.async {
            self.socket = connection
            self.plain = plain
            self.converter = AVAudioConverter(from: Self.input, to: Self.output)
            self.converter?.bitRate = 128_000
            self.fifo = [[], []]
        }
    }

    func detach(_ connection: ClientConnection) { queue.async { if self.socket === connection { self.socket = nil } } }

    func report() {
        queue.async {
            guard self.socket != nil else { return }
            Log.info("sound: \(self.packets) packets as \(self.plain ? "samples" : "opus"), loudest \(String(format: "%.3f", self.peak))")
            self.packets = 0; self.peak = 0
        }
    }

    func push(_ sample: CMSampleBuffer) {
        try? sample.withAudioBufferList { list, _ in
            guard list.count >= 1 else { return }
            var channels: [[Float]] = []
            for i in 0..<2 {
                let b = list[min(i, list.count - 1)]
                channels.append(Array(UnsafeBufferPointer(start: b.mData?.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4)))
            }
            queue.async { self.append(channels) }
        }
    }

    private func append(_ channels: [[Float]]) {
        guard let socket, let converter else { return }
        for i in 0..<2 { fifo[i] += channels[i] }
        let n = Int(Self.packetFrames)
        while fifo[0].count >= n {
            guard let pcm = AVAudioPCMBuffer(pcmFormat: Self.input, frameCapacity: Self.packetFrames) else { return }
            pcm.frameLength = Self.packetFrames
            var silent = true
            for i in 0..<2 {
                fifo[i].withUnsafeBufferPointer { pcm.floatChannelData![i].update(from: $0.baseAddress!, count: n) }
                let loudest = fifo[i][0..<n].reduce(Float(0)) { max($0, abs($1)) }
                peak = max(peak, loudest)
                silent = silent && loudest <= 1e-5
                fifo[i].removeFirst(n)
            }
            // Do not spend data on silence, but send enough of it for sounds to fade out cleanly.
            quietPackets = silent ? quietPackets + 1 : 0
            if quietPackets > 25 { continue }
            packets += 1
            if plain {
                var bytes = Data(capacity: n * 4)
                for k in 0..<n { for c in 0..<2 { bytes.append(le: Int16(max(-1, min(1, pcm.floatChannelData![c][k])) * 32767)) } }
                socket.send(.binary, bytes)
                continue
            }
            let packet = AVAudioCompressedBuffer(format: Self.output, packetCapacity: 1, maximumPacketSize: 1500)
            var fed = false
            var error: NSError?
            converter.convert(to: packet, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return pcm
            }
            if packet.byteLength > 0 { socket.send(.binary, Data(bytes: packet.data, count: Int(packet.byteLength))) }
        }
    }
}
