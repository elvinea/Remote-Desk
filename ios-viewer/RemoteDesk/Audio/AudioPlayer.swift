import AVFoundation
import Foundation

/// Plays the host's sound: 48 kHz stereo 16-bit PCM packets.
/// Keeps a small cushion (about 30–150 ms) so network jitter doesn't cause clicks,
/// and drops audio if it ever builds up, so sound stays in sync with the picture.
final class AudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!

    private static let cushionFrames: AVAudioFrameCount = 1440      // 30 ms of silence after an underrun
    private static let maxQueuedFrames = 7200                        // 150 ms: beyond this, drop

    private var queuedFrames = 0     // main queue only
    private var running = false
    private var configObserver: NSObjectProtocol?

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)

        // Headphones plugged/unplugged etc. stop the engine; start it again.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.running else { return }
            self.running = false
            self.start()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    func start() {
        guard !running else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // .playback: plays even with the silent switch on.
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            node.play()
            running = true
            queuedFrames = 0
        } catch {
            running = false
        }
    }

    func stop() {
        guard running else { return }
        running = false
        node.stop()
        engine.stop()
        queuedFrames = 0
    }

    /// Interleaved s16le stereo PCM.
    func enqueue(pcm16 data: Data) {
        guard running else { return }
        let frames = data.count / 4
        guard frames > 0 else { return }

        if queuedFrames > Self.maxQueuedFrames { return } // behind: drop to catch up

        if queuedFrames == 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.cushionFrames) {
            silence.frameLength = Self.cushionFrames // zero-filled
            schedule(silence, frames: Int(Self.cushionFrames))
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)

        let left = channels[0]
        let right = channels[1]
        data.withUnsafeBytes { raw in
            // Read byte by byte: the packet may not start on a 2-byte boundary.
            let b = raw.bindMemory(to: UInt8.self)
            for f in 0..<frames {
                let i = f * 4
                let l = Int16(bitPattern: UInt16(b[i]) | (UInt16(b[i + 1]) << 8))
                let r = Int16(bitPattern: UInt16(b[i + 2]) | (UInt16(b[i + 3]) << 8))
                left[f] = Float(l) / 32768
                right[f] = Float(r) / 32768
            }
        }
        schedule(buffer, frames: frames)
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, frames: Int) {
        queuedFrames += frames
        node.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.queuedFrames = max(0, self.queuedFrames - frames)
            }
        }
    }
}
