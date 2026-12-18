import AVFoundation

/// Plays the speaker as the Apple's would: its clicks streamed to the cycle
/// (`SpeakerStream`), the samples queued one batch after the other as the
/// machine runs, frame by frame; and the Mockingboard's sound chips in
/// stereo (`MockingboardStream`) on a node of their own.
public final class SoundPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(SpeakerRenderer.sampleRate), channels: 1)!
    private let mockingboardNode = AVAudioPlayerNode()
    private let stereo = AVAudioFormat(standardFormatWithSampleRate: Double(MockingboardStream.sampleRate), channels: 2)!
    /// The player nodes reach the output; if not, nothing plays.
    private let connected: Bool
    private var stream = SpeakerStream()
    private var mockingboard = MockingboardStream()

    #if !os(macOS)
    /// The audio session's category, set once for every player, off the main
    /// thread (it can block while the session is active): playback, so it
    /// sounds whatever the ring/silent switch, mixing with other apps' sound.
    private static let sessionCategory: Void = {
        DispatchQueue.global(qos: .userInitiated).async {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
    }()
    #endif

    public init() {
        #if !os(macOS)
        SoundPlayer.sessionCategory
        #endif
        engine.attach(node)
        engine.attach(mockingboardNode)
        // `#available` is checked at run time only: an older SDK lacks
        // `connectNode` altogether, so the compiler must not see it there.
        #if compiler(>=6.4)
        if #available(macOS 27, iOS 27, tvOS 27, watchOS 27, visionOS 27, *) {
            connected = (try? engine.connectNode(node, to: engine.mainMixerNode, format: format)) != nil
                && (try? engine.connectNode(mockingboardNode, to: engine.mainMixerNode, format: stereo)) != nil
            return
        }
        #endif
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.connect(mockingboardNode, to: engine.mainMixerNode, format: stereo)
        connected = true
    }

    /// A stretch of sound goes on: the speaker clicked within the last
    /// `SpeakerStream.hold` (`SpeakerStream`), or the Mockingboard sounds
    /// (`MockingboardStream`).
    public var isSounding: Bool { stream.isPlaying || mockingboard.isPlaying }

    /// The loudness, 0 (silent) to 1 (the speaker's full swing).
    public var volume: Float = 1 {
        didSet {
            node.volume = max(0, min(1, volume))
            mockingboardNode.volume = node.volume
        }
    }

    /// Takes the speaker's `clicks` up to cycle `now`; plays them unless
    /// `muted`.  `quiet`: nothing clicks for a while after `now` (paused):
    /// the sound ends there, the cone settling.  A new stretch plays at
    /// once, after its lead: what is still queued goes (the last stretch's
    /// silence, or sound that came late), else it would play first.
    public func play(_ clicks: [UInt64], upTo now: UInt64, quiet: Bool = false, muted: Bool) {
        let starting = !stream.isPlaying
        let samples = stream.samples(clicks, upTo: now, quiet: quiet)
        guard !muted, !samples.isEmpty else { return }
        if starting { node.stop() }
        schedule(samples)
    }

    /// Takes the Mockingboard's `writes` up to cycle `now`; plays them
    /// unless `muted` (`MockingboardStream`), as `play(_:upTo:quiet:muted:)`
    /// the speaker's clicks.
    public func playMockingboard(_ writes: [PSGWrite], upTo now: UInt64, quiet: Bool = false, muted: Bool) {
        let starting = !mockingboard.isPlaying
        let samples = mockingboard.samples(writes, upTo: now, quiet: quiet)
        guard !muted, !samples.isEmpty else { return }
        if starting { mockingboardNode.stop() }
        scheduleStereo(samples)
    }

    /// The Mockingboards' and the Phasor's chips start again from
    /// `registers` (the cards' `psgs`: chips 0-7; `fast` at twice the
    /// clock, `MockingboardStream.reset`), what is queued dropped: after a
    /// pause, a restart or a restored state.
    public func resetMockingboard(registers: [[UInt8]], fast: Set<Int> = []) {
        mockingboardNode.stop()
        mockingboard.reset(registers: registers, fast: fast)
    }

    /// Plays `samples` at once (a whole sound), in place of what the
    /// speaker's node still has to play.
    public func play(_ samples: [Float]) {
        node.stop()
        stream.reset()
        schedule(samples)
    }

    /// Queues `samples` after what is still to play.
    private func schedule(_ samples: [Float]) {
        guard connected, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        start(node, with: buffer)
    }

    /// Queues `buffer` on `node`, playing.
    private func start(_ node: AVAudioPlayerNode, with buffer: AVAudioPCMBuffer) {
        do {
            if !engine.isRunning { try engine.start() }
            node.scheduleBuffer(buffer)
            if !node.isPlaying {
                #if compiler(>=6.4)
                if #available(macOS 27, iOS 27, tvOS 27, watchOS 27, visionOS 27, *) {
                    try node.playAudio()
                    return
                }
                #endif
                node.play()
            }
        } catch {
            return
        }
    }

    /// Queues `samples` (left and right in turn) on the Mockingboard's node.
    private func scheduleStereo(_ samples: [Float]) {
        let frames = samples.count / 2
        guard connected, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(frames))
        else { return }
        buffer.frameLength = buffer.frameCapacity
        let left = buffer.floatChannelData![0], right = buffer.floatChannelData![1]
        for i in 0 ..< frames {
            left[i] = samples[2 * i]
            right[i] = samples[2 * i + 1]
        }
        start(mockingboardNode, with: buffer)
    }

    /// Drops what is still to play (the Mockingboard's chips keep their
    /// registers).
    public func stop() {
        node.stop()
        stream.reset()
        mockingboardNode.stop()
        mockingboard.rest()
    }
}
