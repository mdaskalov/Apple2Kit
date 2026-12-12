import Foundation

/// The sound of an AY-3-8913 (`PSG`): its three tone channels, the noise
/// and the envelope, from its registers, tick by tick.  The chip runs at
/// the Apple's clock (as on the Mockingboard); a tick is 8 cycles:
///
/// * a tone channel's square wave flips every `period` ticks (R0-R5, 12
///   bits; 0 as 1): clock / (16 × period) Hz;
/// * the noise, a 17-bit shift register (bit 0 out, bit 0 ⊕ bit 3 in), steps
///   every 2 × `period` ticks (R6, 5 bits);
/// * the envelope goes through 16 levels, a step every 2 × `period` ticks
///   (R11-R12, 16 bits), in the shape R13 says (writing it starts it
///   again): CONT, ATT(ack), ALT(ernate), HOLD;
/// * a channel is on while its tone and its noise, each unless the mixer
///   (R7) leaves it out, are high; at its amplitude (R8-R10: 4 bits, or
///   bit 4: the envelope's).
///
/// The 16 amplitudes are not the data sheet's: Matthew Westcott's
/// measurements of the chip (comp.sys.sinclair, 2001), as AppleWin and FUSE
/// have them.
public nonisolated struct PSGRenderer {
    /// CPU cycles a tick.
    public static let cyclesPerTick = 8
    static let levels: [Float] = [0x0000, 0x0385, 0x053D, 0x0770, 0x0AD7, 0x0FD5, 0x15B0, 0x230C,
                                  0x2B4C, 0x43C1, 0x5A4B, 0x732F, 0x9204, 0xAFF1, 0xD921, 0xFFFF].map { $0 / 0xFFFF }

    public private(set) var registers = [UInt8](repeating: 0, count: 16)
    private var toneCount = (0, 0, 0)
    private var toneHigh = (false, false, false)
    private var noiseCount = 0, noise: UInt32 = 1
    private var envelopeCount = 0, envelopeStep = 0, envelopeLevel = 15
    private var attack = false, holding = false
    /// The noise and the envelope step at every other tick.
    private var oddTick = false

    public init() {}

    /// A channel would sound: its amplitude isn't 0, and its tone or its noise is on.
    public var isAudible: Bool {
        (0 ..< 3).contains { i in registers[8 + i] & 0x1F != 0 && registers[7] >> i & 9 != 9 }
    }

    /// Register `r` written with `value` (masked as the chip keeps it).
    public mutating func write(_ r: Int, _ value: UInt8) {
        guard r < 16 else { return }
        registers[r] = value & PSG.masks[r]
        if r == 13 {
            attack = value & 4 != 0
            (envelopeStep, envelopeCount, holding) = (0, 0, false)
            envelopeLevel = attack ? 0 : 15
        }
    }

    /// One tick: the three channels' levels summed (0-3).
    public mutating func tick() -> Float {
        let r = registers
        toneHigh.0 = step(&toneCount.0, period: Int(r[0]) | Int(r[1]) << 8) != toneHigh.0
        toneHigh.1 = step(&toneCount.1, period: Int(r[2]) | Int(r[3]) << 8) != toneHigh.1
        toneHigh.2 = step(&toneCount.2, period: Int(r[4]) | Int(r[5]) << 8) != toneHigh.2
        oddTick.toggle()
        if oddTick {
            if step(&noiseCount, period: Int(r[6])) {
                noise = noise >> 1 | ((noise ^ noise >> 3) & 1) << 16
            }
            if step(&envelopeCount, period: Int(r[11]) | Int(r[12]) << 8) { stepEnvelope() }
        }
        let noiseHigh = noise & 1 != 0, mixer = r[7]
        return channel(0, toneHigh.0, noiseHigh, mixer) + channel(1, toneHigh.1, noiseHigh, mixer)
            + channel(2, toneHigh.2, noiseHigh, mixer)
    }

    /// A counter at `period` (0 as 1) for one tick: true, it came round.
    @inline(__always) private func step(_ count: inout Int, period: Int) -> Bool {
        count += 1
        guard count >= max(period, 1) else { return false }
        count = 0
        return true
    }

    @inline(__always) private func channel(_ i: Int, _ tone: Bool, _ noise: Bool, _ mixer: UInt8) -> Float {
        guard (tone || mixer >> i & 1 != 0) && (noise || mixer >> (i + 3) & 1 != 0) else { return 0 }
        let amplitude = registers[8 + i]
        return Self.levels[amplitude & 0x10 != 0 ? envelopeLevel : Int(amplitude & 0x0F)]
    }

    /// The envelope's next step: after 16 the shape (R13) says what follows.
    private mutating func stepEnvelope() {
        guard !holding else { return }
        envelopeStep += 1
        if envelopeStep < 16 {
            envelopeLevel = attack ? envelopeStep : 15 - envelopeStep
            return
        }
        let shape = registers[13]
        if shape & 8 == 0 {                         // not CONT: once, then 0
            (envelopeLevel, holding) = (0, true)
        } else if shape & 1 != 0 {                  // HOLD: at the end, or the other end with ALT
            holding = true
            envelopeLevel = attack != (shape & 2 != 0) ? 15 : 0
        } else {                                    // again, the other way with ALT
            envelopeStep = 0
            if shape & 2 != 0 { attack.toggle() }
            envelopeLevel = attack ? 0 : 15
        }
    }
}

/// The Mockingboards' and the Phasor's sound chips as the machine runs, in
/// stereo – even chips left, odd ones right (`PSGWrite.chip`; a
/// Mockingboard's first left, its second right; the Phasor's first VIA's
/// two left, its second's right): their register writes as they come
/// (`Apple2Machine.takePSGWrites`), rendered to the cycle up to where the
/// machine is (`PSGRenderer`), as the speaker's clicks are
/// (`SpeakerStream`).  Each sample is the average of the ticks in it, the
/// two cards' summed, with the DC taken out (a high pass at about 35 Hz,
/// the card's coupling).  The chips past the first card's are rendered
/// once they're written to (or `reset` with sound in them); a chip at twice
/// the clock (`PSGWrite.clockRegister`) ticks twice in a tick.
///
/// A stretch of sound starts with a write, or with the chips sounding
/// (`PSGRenderer.isAudible`: after `reset(registers:)`), and goes on while
/// they do; once they are silent and nothing was written for `hold`, the
/// stream rests.  `quiet` (the machine paused) ends it at once, fading out.
public nonisolated struct MockingboardStream {
    public static let sampleRate = SpeakerRenderer.sampleRate
    /// A chip's three channels at full amplitude, a square wave each, swing
    /// ±0.375: as loud as the speaker.
    public static let gain: Float = 0.25
    /// The silence after the last write that is still part of a stretch.
    public static let hold = Apple2Machine.clock / 4
    /// The furthest back a stretch starts, before the cycle it is asked for:
    /// writes from earlier go in at its first tick.  (A card powered on or
    /// reset writes its chips' silence at cycle 0: rendered from there,
    /// minutes into a run, it took millions of samples in one frame.)
    public static let reach = Apple2Machine.clock / 4
    /// The fade at the end of a stretch the machine paused in.
    public static let fade = sampleRate / 100
    static let perSample = Apple2Machine.clock / Double(sampleRate)
    private static let pole: Float = 0.995

    /// The chips: 0-3 the Mockingboards', 4-7 the Phasor's.
    public static let chipCount = 8
    private var chips = [PSGRenderer](repeating: PSGRenderer(), count: chipCount)
    /// The chips rendered (bits 0-7): the first card's, and those written to.
    private var chipsUsed: UInt8 = 3
    /// The chips at twice the clock (bits 0-7).
    private var fastChips: UInt8 = 0
    /// The cycle the samples reach (nil: resting), and the chips' next tick.
    private var position: Double?
    private var nextTick = 0.0
    private var pending: [PSGWrite] = []
    /// The last cycle a chip was written or sounded.
    private var lastActive = 0.0
    /// The high pass's last input and output, left and right.
    private var input: (Float, Float) = (0, 0), output: (Float, Float) = (0, 0)

    public init() {}

    /// Rendering, not resting.
    public var isPlaying: Bool { position != nil }

    /// The samples, left and right in turn, from where the stream is to cycle
    /// `now`, with `writes` (in order, the card's since the last call);
    /// empty while it rests.  A stretch starts with at least `lead` samples.
    /// `quiet`: the stretch ends at `now`, fading out.
    public mutating func samples(_ writes: [PSGWrite], upTo now: UInt64, quiet: Bool = false,
                                 lead: Int = SpeakerStream.lead) -> [Float] {
        pending += writes
        let starting = position == nil
        if starting {
            let audible = isAudible
            guard audible || !pending.isEmpty else { return [] }
            let earliest = Double(now) - Self.reach
            let start = min(max(Double(pending.first?.cycle ?? now), earliest), Double(now))
            (position, nextTick, lastActive) = (start, start, start)
            (input, output) = ((0, 0), (0, 0))
        }
        let start = position!
        let count = max(0, Int((Double(now) - start) / Self.perSample))
        var out = render(count, from: start)
        let reached = start + Double(count) * Self.perSample
        position = reached
        if quiet {
            var faded = render(Self.fade, from: reached)
            for i in 0 ..< Self.fade {
                let g = Float(Self.fade - i) / Float(Self.fade)
                faded[2 * i] *= g
                faded[2 * i + 1] *= g
            }
            out += faded
        }
        if starting && out.count < 2 * lead {
            out = [Float](repeating: 0, count: 2 * lead - out.count) + out
        }
        if quiet || pending.isEmpty && reached - lastActive > Self.hold { rest() }
        return out
    }

    /// Rests where it is: what is pending goes into the chips' registers
    /// unrendered.
    public mutating func rest() {
        position = nil
        for w in pending { write(w) }
        pending = []
    }

    /// Rests, the chips' registers as `registers` (the cards', a list of 16
    /// for each chip: 0-7), those in `fast` at twice the clock: what was
    /// pending is dropped.
    public mutating func reset(registers: [[UInt8]] = [], fast: Set<Int> = []) {
        position = nil
        pending = []
        chips = [PSGRenderer](repeating: PSGRenderer(), count: Self.chipCount)
        chipsUsed = 3
        fastChips = 0
        for n in fast where n < Self.chipCount { fastChips |= 1 << n }
        for (n, list) in registers.prefix(Self.chipCount).enumerated() {
            for (r, value) in list.prefix(16).enumerated() { chips[n].write(r, value) }
            if chips[n].isAudible { chipsUsed |= 1 << n }
        }
    }

    /// A chip rendered would sound.
    private var isAudible: Bool {
        chips.indices.contains { chipsUsed >> $0 & 1 != 0 && chips[$0].isAudible }
    }

    /// `w` into its chip's registers, or its clock.
    private mutating func write(_ w: PSGWrite) {
        let n = Int(w.chip) % Self.chipCount
        chipsUsed |= 1 << n
        if w.register == PSGWrite.clockRegister {
            fastChips = w.value > 1 ? fastChips | 1 << n : fastChips & ~(1 << n)
        } else {
            chips[n].write(Int(w.register), w.value)
        }
    }

    /// `count` samples from cycle `start`, the pending writes put in at
    /// their ticks.
    private mutating func render(_ count: Int, from start: Double) -> [Float] {
        var out = [Float](repeating: 0, count: 2 * count)
        var next = 0
        for i in 0 ..< count {
            let end = start + Double(i + 1) * Self.perSample
            var left: Float = 0, right: Float = 0, ticks: Float = 0
            while nextTick < end {
                while next < pending.count && Double(pending[next].cycle) <= nextTick {
                    write(pending[next])
                    lastActive = nextTick
                    next += 1
                }
                var n = 0, used = chipsUsed
                while used != 0 {
                    if used & 1 != 0 {
                        var level = chips[n].tick()
                        if fastChips >> n & 1 != 0 { level = (level + chips[n].tick()) / 2 }
                        if n & 1 == 0 { left += level } else { right += level }
                    }
                    used >>= 1
                    n += 1
                }
                ticks += 1
                nextTick += Double(PSGRenderer.cyclesPerTick)
            }
            if isAudible { lastActive = end }
            let x = (ticks > 0 ? left / ticks : 0, ticks > 0 ? right / ticks : 0)
            output = (x.0 - input.0 + Self.pole * output.0, x.1 - input.1 + Self.pole * output.1)
            input = x
            out[2 * i] = max(-1, min(1, output.0 * Self.gain))
            out[2 * i + 1] = max(-1, min(1, output.1 * Self.gain))
        }
        pending.removeFirst(next)
        return out
    }
}
