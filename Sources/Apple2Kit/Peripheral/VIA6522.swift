import Foundation

/// A 6522 VIA (Versatile Interface Adapter) as the Mockingboard and the
/// Phasor have it (`MockingboardCard`, `PhasorCard`),
/// after AppleWin's: two 8-bit ports with their direction registers, the
/// two 16-bit timers and the interrupt flags; not the shift register, the
/// handshake lines or timer 2's pulse counting.
///
/// The timers count down at the CPU's clock and are worked out from the
/// cycle they were last at (`advance`) rather than ticked.  Timer 1, once
/// started (writing $5), reloads from its latch after each time-out: every
/// latch + 2 cycles; it sets its flag (IFR bit 6) at each time-out in
/// free-running mode (ACR bit 6), at the first only in one-shot mode.
/// Timer 2 is one-shot: it flags (bit 5) once, then counts on from $FFFF.
/// The VIA holds the IRQ line while a flag is set whose interrupt is enabled
/// (IER).
public nonisolated struct VIA6522: Codable, Equatable, Sendable {
    public enum Register {
        public static let orb = 0x0, ora = 0x1, ddrb = 0x2, ddra = 0x3
        public static let t1cl = 0x4, t1ch = 0x5, t1ll = 0x6, t1lh = 0x7, t2cl = 0x8, t2ch = 0x9
        public static let sr = 0xA, acr = 0xB, pcr = 0xC, ifr = 0xD, ier = 0xE, oraNoHandshake = 0xF
    }

    /// IFR and IER bits.
    public enum Flag {
        public static let timer1: UInt8 = 0x40, timer2: UInt8 = 0x20, irq: UInt8 = 0x80
    }

    public internal(set) var orb: UInt8 = 0, ora: UInt8 = 0, ddrb: UInt8 = 0, ddra: UInt8 = 0
    public internal(set) var acr: UInt8 = 0, pcr: UInt8 = 0, sr: UInt8 = 0
    /// The interrupt flags (bits 0-6) and the interrupts enabled.
    public internal(set) var ifr: UInt8 = 0, ier: UInt8 = 0
    /// Timer 1's latch: $FFFF as it starts (programs that look for the card
    /// time it, and a tiny latch would fail them).
    public internal(set) var t1Latch: UInt16 = 0xFFFF
    /// Timer 2's latch: its low byte only (the high byte goes straight in).
    var t2LatchLow: UInt8 = 0
    /// Timer 1's counter at `t1Cycle`: -1 right after a time-out ($FFFF),
    /// reloaded the cycle after.
    var t1Value = 0xFFFF, t1Cycle: UInt64 = 0
    /// Timer 2's counter (0-$FFFF) at `t2Cycle`.
    var t2Value = 0xFFFF, t2Cycle: UInt64 = 0
    /// The timer's next time-out sets its flag.
    var t1Armed = false, t2Armed = false

    /// It holds the IRQ line.
    public var irq: Bool { ifr & ier & 0x7F != 0 }

    /// Port B's pins: what it drives (inputs float high, but the sound
    /// chip only looks at what is driven).
    var portBPins: UInt8 { orb & ddrb }
    var portAPins: UInt8 { ora & ddra }

    /// The RESET line: the registers but the timers' cleared, the timers stopped.
    mutating func reset() {
        (orb, ora, ddrb, ddra, acr, pcr, sr, ifr, ier) = (0, 0, 0, 0, 0, 0, 0, 0, 0)
        (t1Armed, t2Armed) = (false, false)
    }

    /// Register `n` (0-15) read at `cycle`; `portA`: what drives port A's
    /// inputs (the sound chip reading), else they read high.
    mutating func read(_ n: Int, at cycle: UInt64, portA: UInt8? = nil) -> UInt8 {
        advance(to: cycle)
        switch n {
        case Register.orb: return orb & ddrb | ~ddrb
        case Register.ora, Register.oraNoHandshake: return ora & ddra | (portA ?? 0xFF) & ~ddra
        case Register.ddrb: return ddrb
        case Register.ddra: return ddra
        case Register.t1cl:
            ifr &= ~Flag.timer1
            return UInt8(truncatingIfNeeded: t1Value)
        case Register.t1ch: return UInt8(truncatingIfNeeded: t1Value >> 8)
        case Register.t1ll: return UInt8(t1Latch & 0xFF)
        case Register.t1lh: return UInt8(t1Latch >> 8)
        case Register.t2cl:
            ifr &= ~Flag.timer2
            return UInt8(t2Value & 0xFF)
        case Register.t2ch: return UInt8(t2Value >> 8)
        case Register.sr: return sr
        case Register.acr: return acr
        case Register.pcr: return pcr
        case Register.ifr: return ifr | (irq ? Flag.irq : 0)
        default: return ier | 0x80                  // IER
        }
    }

    /// Register `n` (0-15) written with `value` at `cycle`.
    mutating func write(_ n: Int, _ value: UInt8, at cycle: UInt64) {
        advance(to: cycle)
        switch n {
        case Register.orb: orb = value
        case Register.ora, Register.oraNoHandshake: ora = value
        case Register.ddrb: ddrb = value
        case Register.ddra: ddra = value
        case Register.t1cl, Register.t1ll: t1Latch = t1Latch & 0xFF00 | UInt16(value)
        case Register.t1ch:
            // the latch into the counter, counting from the next cycle
            t1Latch = t1Latch & 0x00FF | UInt16(value) << 8
            ifr &= ~Flag.timer1
            (t1Value, t1Cycle, t1Armed) = (Int(t1Latch), cycle + 1, true)
        case Register.t1lh:
            t1Latch = t1Latch & 0x00FF | UInt16(value) << 8
            ifr &= ~Flag.timer1
        case Register.t2cl: t2LatchLow = value
        case Register.t2ch:
            ifr &= ~Flag.timer2
            (t2Value, t2Cycle, t2Armed) = (Int(value) << 8 | Int(t2LatchLow), cycle + 1, true)
        case Register.sr: sr = value
        case Register.acr: acr = value
        case Register.pcr: pcr = value
        case Register.ifr: ifr &= ~(value & 0x7F)
        default:                                    // IER: bit 7 sets the bits given, else clears them
            ier = value & 0x80 != 0 ? ier | value & 0x7F : ier & ~(value & 0x7F)
        }
    }

    /// The first cycle one of its timers sets a flag whose interrupt is
    /// enabled; `.max`: none.
    var nextTimeOut: UInt64 {
        var next = UInt64.max
        if t1Armed && ier & Flag.timer1 != 0 {
            // at -1 the time-out is past: the next is a reload and a period away
            next = t1Value >= 0 ? t1Cycle + UInt64(t1Value + 1) : t1Cycle + UInt64(t1Latch) + 2
        }
        if t2Armed && ier & Flag.timer2 != 0 { next = min(next, t2Cycle + UInt64(t2Value + 1)) }
        return next
    }

    /// The timers counted down to `cycle`, their flags set where they time out.
    mutating func advance(to cycle: UInt64) {
        advanceTimer1(to: cycle)
        advanceTimer2(to: cycle)
    }

    private mutating func advanceTimer1(to cycle: UInt64) {
        guard cycle > t1Cycle else { return }
        var elapsed = cycle - t1Cycle
        t1Cycle = cycle
        let toTimeOut = UInt64(t1Value + 1)        // 0: at -1 already, its time-out counted
        if elapsed < toTimeOut {
            t1Value -= Int(elapsed)
            return
        }
        if toTimeOut > 0 { timer1TimedOut() }
        elapsed -= toTimeOut                        // cycles since it was -1
        if elapsed == 0 {
            t1Value = -1
            return
        }
        // reloaded the cycle after: then latch, latch - 1, ... -1 (another time-out), every latch + 2 cycles
        elapsed -= 1
        let period = UInt64(t1Latch) + 2
        if elapsed >= period { timer1TimedOut() }
        t1Value = Int(t1Latch) - Int(elapsed % period)
        if t1Value == -1 { timer1TimedOut() }
    }

    private mutating func timer1TimedOut() {
        guard t1Armed else { return }
        ifr |= Flag.timer1
        if acr & 0x40 == 0 { t1Armed = false }     // one-shot: once
    }

    private mutating func advanceTimer2(to cycle: UInt64) {
        guard cycle > t2Cycle else { return }
        let elapsed = cycle - t2Cycle
        t2Cycle = cycle
        if t2Armed && elapsed >= UInt64(t2Value + 1) {
            ifr |= Flag.timer2
            t2Armed = false
        }
        t2Value = (t2Value - Int(elapsed & 0xFFFF)) & 0xFFFF
    }
}
