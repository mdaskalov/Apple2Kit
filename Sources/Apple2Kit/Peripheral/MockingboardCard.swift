import Foundation

/// A Mockingboard C (`PeripheralCard`): two 6522 VIAs (`VIA6522`), each
/// driving an AY-3-8913 sound chip (`PSG`) – the first the left channel,
/// the second the right.  The card's speech chip (an SSI-263) isn't here.
///
/// The machine has two (`Apple2Machine.mockingboards`), each in the slot it
/// is put in (`Apple2Machine.put`, any of 1-7); switched on
/// (`Apple2Machine.mockingboardEnabled`), the first goes in the first free
/// of 4, 5 and 2 (`slots`): 4 as most programs look for it there first (and
/// most scan all slots), 5 while the mouse card is in 4, 2 while the
/// ThunderClock is in 5 as well.
///
/// It has no ROM: $Cn00-$Cn7F are the first VIA's 16 registers, $Cn80-$CnFF
/// the second's (each repeated every 16 bytes; `pageAccess`).  A VIA's port
/// A is the sound chip's data bus, port B bits 0-2 its BC1, BDIR and /RESET
/// pins: a program latches a register's number (BDIR BC1 = 11), writes it
/// (10) or reads it (01), going back to inactive (00) in between.  The
/// VIAs' timers interrupt (the IRQ line, `serve`), which is how most
/// programs pace their music.
///
/// The sound: every write to a sound chip's register, with its cycle, goes
/// into `writes` (when not nil, as the speaker's clicks do), for
/// `MockingboardStream` to play.
public nonisolated final class MockingboardCard: PeripheralCard, Codable {
    /// Its usual slots, the first free one switched on: 4, else 5, else 2.
    public static let slots = [4, 5, 2]
    /// The cycle in an instruction where it reaches a register: the 4th
    /// (the last) of an absolute LDA or STA, as most code does it.
    static let accessCycle: UInt64 = 3

    /// The two VIAs: $Cn00 and $Cn80.
    public internal(set) var vias = [VIA6522(), VIA6522()]
    /// The two sound chips, one on each VIA.
    public internal(set) var psgs = [PSG(), PSG()]
    /// The writes to the sound chips' registers since the host last took
    /// them (`Apple2Machine.takePSGWrites`), when not nil.
    public var writes: [PSGWrite]?
    /// The VIAs hold the IRQ line.
    @exclusivity(unchecked) public private(set) var irq = false
    /// The first cycle a VIA's timer whose interrupt is enabled times out:
    /// `serve` brings the VIAs up to date there.
    @exclusivity(unchecked) private var nextTimeOut = UInt64.max

    override public init() {
        super.init()
        slot = Self.slots[0]
    }

    override public var name: String { "Mockingboard" }
    override public var hasPageRegisters: Bool { true }
    override public var isServed: Bool { true }

    /// $Cn00 + `offset`: a register of the first VIA ($00-$7F) or the
    /// second ($80-$FF).  Writing port B drives its sound chip's pins.
    override public func pageAccess(_ offset: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
        let n = offset >> 7, register = offset & 0xF
        let at = cycles + Self.accessCycle
        var result: UInt8 = 0
        if write {
            vias[n].write(register, value, at: at)
            if register == VIA6522.Register.orb { drivePSG(n, at: at) }
        } else {
            result = vias[n].read(register, at: at, portA: psgs[n].drivesBus ? psgs[n].readRegister() : nil)
        }
        refresh()
        return result
    }

    /// Its timers' interrupts: the VIAs brought up to date where one times
    /// out; the IRQ line.
    override public func serve(_ machine: Apple2Machine) -> Bool {
        holdsIRQ(at: machine.cpu.cycles)
    }

    /// `serve` at cycle `now`, for the machine before each instruction.
    @inline(__always) func holdsIRQ(at now: UInt64) -> Bool {
        if now >= nextTimeOut { timeOut(at: now) }
        return irq
    }

    private func timeOut(at now: UInt64) {
        for n in vias.indices { vias[n].advance(to: now) }
        refresh()
    }

    /// As at power-on: the VIAs' registers cleared, the sound chips silent.
    override public func powerOn() {
        vias = [VIA6522(), VIA6522()]
        for n in psgs.indices { resetPSG(n, at: 0) }
        refresh()
    }

    /// The RESET line, which goes to the VIAs and the sound chips.
    override public func reset() {
        for n in vias.indices {
            vias[n].reset()
            resetPSG(n, at: 0)
        }
        refresh()
    }

    override public func copy() -> MockingboardCard {
        let c = MockingboardCard()
        (c.vias, c.psgs, c.writes, c.slot) = (vias, psgs, writes, slot)
        c.refresh()
        return c
    }

    /// The writes since the last call, in order (empty unless `writes` is set).
    func takeWrites() -> [PSGWrite] {
        guard let taken = writes else { return [] }
        writes = []
        return taken
    }

    /// `irq` and `nextTimeOut` as the VIAs are.
    private func refresh() {
        irq = vias.contains { $0.irq }
        nextTimeOut = vias.map(\.nextTimeOut).min() ?? .max
    }

    /// VIA `n`'s port B, as its pins are (the bits it drives), on its sound
    /// chip's: /RESET low resets it; else BDIR and BC1 (BC2 is tied high)
    /// pick what it does, which it does as it leaves inactive.
    private func drivePSG(_ n: Int, at cycle: UInt64) {
        let pins = vias[n].portBPins
        guard pins & 4 != 0 else { return resetPSG(n, at: cycle) }
        let function = PSG.Function(rawValue: pins & 3)!
        let bus = vias[n].portAPins
        if let (register, value) = psgs[n].drive(function, bus: bus) {
            writes?.append(PSGWrite(cycle: cycle, chip: UInt8(n), register: register, value: value))
        }
    }

    private func resetPSG(_ n: Int, at cycle: UInt64) {
        psgs[n] = PSG()
        guard writes != nil else { return }
        for register in 0 ..< PSG.soundRegisters {
            writes?.append(PSGWrite(cycle: cycle, chip: UInt8(n), register: UInt8(register), value: 0))
        }
    }

    // MARK: a saved state (`Apple2Machine.State`)

    private enum CodingKeys: String, CodingKey { case vias, psgs }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        super.init()
        slot = Self.slots[0]
        vias = try c.decode([VIA6522].self, forKey: .vias)
        psgs = try c.decode([PSG].self, forKey: .psgs)
        guard vias.count == 2, psgs.count == 2 else {
            throw DecodingError.dataCorruptedError(forKey: .vias, in: c, debugDescription: "two VIAs and two sound chips")
        }
        refresh()
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vias, forKey: .vias)
        try c.encode(psgs, forKey: .psgs)
    }
}

/// A write to a sound chip's register, at its CPU cycle (`MockingboardCard.writes`).
public nonisolated struct PSGWrite: Equatable, Sendable {
    public var cycle: UInt64
    /// 0: a card's first chip (left), 1: its second (right); from
    /// `Apple2Machine.takePSGWrites`, 2 and 3: the second card's.
    public var chip: UInt8
    public var register: UInt8
    public var value: UInt8
}

/// An AY-3-8913 sound chip as its VIA sees it: its 16 registers and the
/// register latched (`MockingboardCard`).  The sound it makes from them is
/// `PSGRenderer`'s.
///
/// Registers: 0-5 the three tone channels' periods (A, B, C: fine 8 bits,
/// coarse 4), 6 the noise's period (5 bits), 7 the mixer (bits 0-2 tone
/// off, 3-5 noise off, for A-C), 8-10 the channels' amplitudes (4 bits, bit
/// 4 the envelope's instead), 11-12 the envelope's period, 13 its shape.
/// The 8913 has no I/O ports: 14 and 15 just keep what is written.
public nonisolated struct PSG: Codable, Equatable, Sendable {
    /// The registers that make the sound: 0-13.
    public static let soundRegisters = 14
    /// The bits each register keeps.
    static let masks: [UInt8] = [0xFF, 0x0F, 0xFF, 0x0F, 0xFF, 0x0F, 0x1F, 0xFF,
                                 0x1F, 0x1F, 0x1F, 0xFF, 0xFF, 0x0F, 0xFF, 0xFF]

    /// BDIR and BC1 (BC2 high): what the chip does with its bus.
    enum Function: UInt8, Codable, Sendable {
        case inactive, read, write, latch
    }

    public internal(set) var registers = [UInt8](repeating: 0, count: 16)
    /// The register latched (valid once one has been).
    public internal(set) var address = 0
    var addressValid = false
    /// What its pins last said: a function takes effect from inactive only.
    var function = Function.inactive
    /// It drives port A (READ, a register latched).
    var drivesBus = false

    /// The latched register's value, as the chip puts it on the bus.
    func readRegister() -> UInt8 { registers[address] }

    /// Its pins set to `new` with `bus` on port A; the register written and
    /// its value, if it wrote one.
    mutating func drive(_ new: Function, bus: UInt8) -> (UInt8, UInt8)? {
        let from = function
        function = new
        drivesBus = false
        guard from == .inactive else { return nil }
        switch new {
        case .latch:
            // a number past 15 selects nothing (the 8913's other register banks)
            if bus <= 0x0F { (address, addressValid) = (Int(bus), true) }
        case .write:
            guard addressValid else { return nil }
            let value = bus & Self.masks[address]
            registers[address] = value
            return (UInt8(address), value)
        case .read:
            drivesBus = addressValid
        case .inactive:
            break
        }
        return nil
    }
}

/// A 6522 VIA (Versatile Interface Adapter) as the Mockingboard has it,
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
