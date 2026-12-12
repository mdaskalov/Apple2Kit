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
    /// `Apple2Machine.takePSGWrites`, 2 and 3: the second card's, 4-7 the
    /// Phasor's (`PhasorCard`).  Even chips are left, odd ones right.
    public var chip: UInt8
    /// `register`'s value is the chip's clock: 1, the CPU's; 2, twice it
    /// (the Phasor in Phasor mode).
    public static let clockRegister: UInt8 = 16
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
