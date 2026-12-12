import Foundation

/// A Phasor (`PeripheralCard`), after AppleWin's: two 6522 VIAs
/// (`VIA6522`), each driving two AY-3-8913 sound chips (`PSG`) – the first
/// VIA's on the left channel, the second's on the right.  Its speech chips
/// aren't here.
///
/// The card is in one of its modes, which a program picks through its
/// switches ($C0n0-$C0nF, `access`): from one with bit 3 of the address set
/// the mode's bits are cleared, then bits 0-2 of the address set in it.
/// RESET puts it in Mockingboard mode.
///
/// * Mockingboard mode (0): as a Mockingboard C (`MockingboardCard`) – the
///   first VIA at $Cn00-$Cn7F, the second at $Cn80-$CnFF, each with one
///   sound chip.
/// * Phasor mode (5): the VIAs are where address bit 4 (the first) and bit
///   7 (the second) are set – both at once at $Cn90-$Cn9F, $CnB0-…, neither
///   at $Cn00-$Cn0F; port B bits 3 and 4 (low: chosen) pick a VIA's second
///   and first sound chip, and the chips run at twice the clock.  Latching
///   a register in the first deselects the second, in the second latches it
///   in both; a write (or read) through the first goes to the second too
///   while that one is selected.
/// * Others (Echo+, 7, and the undefined ones) aren't here: the VIAs
///   aren't reached.
///
/// The sound: every write to a sound chip's register goes into `writes`
/// (as `MockingboardCard`'s do) – chip `via + 2 × n`, the VIA's `n`th chip
/// (so even chips are left, odd ones right) – and, as the clock changes
/// with the mode, a write of `PSGWrite.clockRegister` to each chip.
public nonisolated final class PhasorCard: PeripheralCard, Codable {
    /// Where it is put by default.
    public static let slot = 4
    /// The modes (`mode`).
    public static let mockingboardMode: UInt8 = 0, phasorMode: UInt8 = 5

    /// The two VIAs.
    public internal(set) var vias = [VIA6522(), VIA6522()]
    /// The four sound chips: VIA n's first is `n`, its second `2 + n`.
    public internal(set) var psgs = [PSG(), PSG(), PSG(), PSG()]
    /// The chips selected (the GAL's chip select, Phasor mode).
    var selected = [false, false, false, false]
    /// The mode's bits (0-7): `mockingboardMode`, `phasorMode`, ….
    public internal(set) var mode = PhasorCard.mockingboardMode
    /// What port A's inputs read, a VIA's chips driving them (nil: none).
    var portAInput: [UInt8?] = [nil, nil]
    /// The writes to the sound chips' registers since the host last took
    /// them (`Apple2Machine.takePSGWrites`), when not nil.
    public var writes: [PSGWrite]?
    /// The VIAs hold the IRQ line.
    @exclusivity(unchecked) public private(set) var irq = false
    /// The first cycle a VIA's timer whose interrupt is enabled times out.
    @exclusivity(unchecked) private var nextTimeOut = UInt64.max

    override public init() {
        super.init()
        slot = Self.slot
    }

    override public var name: String { "Phasor" }
    override public var hasPageRegisters: Bool { true }
    override public var isServed: Bool { true }

    /// The sound chips run at twice the clock: Phasor mode.
    public var isFast: Bool { mode == Self.phasorMode }

    /// Its switches: the mode (see the type).
    override public func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
        setMode((n & 8 != 0 ? 0 : mode) | UInt8(n & 7), at: cycles + MockingboardCard.accessCycle)
        return 0
    }

    /// $Cn00 + `offset`: the VIAs the mode picks; writing port B drives
    /// their sound chips' pins.  A read reaching none gives 0.
    override public func pageAccess(_ offset: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
        let register = offset & 0xF
        let at = cycles + MockingboardCard.accessCycle
        let chosen: Int = switch mode {
        case Self.mockingboardMode: offset & 0x80 != 0 ? 2 : 1
        case Self.phasorMode: (offset & 0x80) >> 6 | (offset & 0x10) >> 4
        default: 0
        }
        var result: UInt8 = 0
        for n in 0 ..< 2 where chosen >> n & 1 != 0 {
            if write {
                vias[n].write(register, value, at: at)
                if register == VIA6522.Register.orb { drivePSGs(n, at: at) }
            } else {
                result |= vias[n].read(register, at: at, portA: portAInput[n])
            }
        }
        refresh()
        return result
    }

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

    /// As at power-on: the VIAs' registers cleared, the chips silent,
    /// Mockingboard mode.
    override public func powerOn() {
        vias = [VIA6522(), VIA6522()]
        for n in vias.indices { resetPSGs(n, at: 0) }
        setMode(Self.mockingboardMode, at: 0)
        refresh()
    }

    /// The RESET line: the VIAs, the sound chips, Mockingboard mode.
    override public func reset() {
        for n in vias.indices {
            vias[n].reset()
            resetPSGs(n, at: 0)
        }
        setMode(Self.mockingboardMode, at: 0)
        refresh()
    }

    override public func copy() -> PhasorCard {
        let c = PhasorCard()
        (c.vias, c.psgs, c.selected, c.mode, c.portAInput) = (vias, psgs, selected, mode, portAInput)
        (c.writes, c.slot) = (writes, slot)
        c.refresh()
        return c
    }

    /// The writes since the last call, in order (empty unless `writes` is set).
    func takeWrites() -> [PSGWrite] {
        guard let taken = writes else { return [] }
        writes = []
        return taken
    }

    private func refresh() {
        irq = vias.contains { $0.irq }
        nextTimeOut = vias.map(\.nextTimeOut).min() ?? .max
    }

    private func setMode(_ new: UInt8, at cycle: UInt64) {
        let wasFast = isFast
        mode = new
        if mode == Self.mockingboardMode { selected[0] = true; selected[1] = true }
        guard isFast != wasFast, writes != nil else { return }
        for chip in 0 ..< 4 {
            writes?.append(PSGWrite(cycle: cycle, chip: UInt8(chip), register: PSGWrite.clockRegister, value: isFast ? 2 : 1))
        }
    }

    /// VIA `n`'s port B on its chips' pins: /RESET (bit 2) low resets both;
    /// else the function (BDIR, BC1: bits 1, 0) goes to the chips selected
    /// – in Phasor mode by bits 4 (the first) and 3 (the second), low; in
    /// Mockingboard mode the first.
    private func drivePSGs(_ n: Int, at cycle: UInt64) {
        let pins = vias[n].portBPins
        guard pins & 4 != 0 else { return resetPSGs(n, at: cycle) }
        let function = PSG.Function(rawValue: pins & 3)!
        let phasor = mode == Self.phasorMode
        let chosen = phasor ? ~(pins >> 3) & 3 : 2              // 2: the first, 1: the second
        portAInput[n] = nil
        if chosen & 2 != 0 { drive(n, function, phasor: phasor, at: cycle) }
        if chosen & 1 != 0 { drive(2 + n, function, phasor: phasor, at: cycle) }
    }

    /// Chip `chip`'s pins set to `function` (from inactive only, as the
    /// chip does), port A on its bus; in Phasor mode the GAL's rules for the
    /// other chip of the VIA.
    private func drive(_ chip: Int, _ function: PSG.Function, phasor: Bool, at cycle: UInt64) {
        let n = chip & 1, other = chip ^ 2, first = chip < 2
        let from = psgs[chip].function
        psgs[chip].function = function
        psgs[chip].drivesBus = false
        guard from == .inactive else { return }
        let bus = vias[n].portAPins
        switch function {
        case .latch:
            guard bus <= 0x0F else { break }
            (psgs[chip].address, psgs[chip].addressValid, selected[chip]) = (Int(bus), true, true)
            guard phasor else { break }
            if first {
                selected[other] = false
            } else {
                (psgs[other].address, psgs[other].addressValid, selected[other]) = (Int(bus), true, true)
            }
        case .write:
            write(chip, bus, at: cycle)
            if phasor && first { write(other, bus, at: cycle) }
        case .read:
            read(chip)
            if phasor && first { read(other) }
        case .inactive:
            break
        }
    }

    private func write(_ chip: Int, _ bus: UInt8, at cycle: UInt64) {
        guard selected[chip], psgs[chip].addressValid else { return }
        let register = psgs[chip].address
        let value = bus & PSG.masks[register]
        psgs[chip].registers[register] = value
        writes?.append(PSGWrite(cycle: cycle, chip: UInt8(chip), register: UInt8(register), value: value))
    }

    private func read(_ chip: Int) {
        guard selected[chip], psgs[chip].addressValid else { return }
        let n = chip & 1
        portAInput[n] = (portAInput[n] ?? 0) | psgs[chip].readRegister()
    }

    /// Both of VIA `n`'s chips reset (their /RESET pins are wired together).
    private func resetPSGs(_ n: Int, at cycle: UInt64) {
        portAInput[n] = nil
        for chip in [n, 2 + n] {
            psgs[chip] = PSG()
            selected[chip] = mode == Self.mockingboardMode && chip < 2
            guard writes != nil else { continue }
            for register in 0 ..< PSG.soundRegisters {
                writes?.append(PSGWrite(cycle: cycle, chip: UInt8(chip), register: UInt8(register), value: 0))
            }
        }
    }

    // MARK: a saved state (`Apple2Machine.State`)

    private enum CodingKeys: String, CodingKey { case vias, psgs, selected, mode }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        super.init()
        slot = Self.slot
        vias = try c.decode([VIA6522].self, forKey: .vias)
        psgs = try c.decode([PSG].self, forKey: .psgs)
        selected = try c.decode([Bool].self, forKey: .selected)
        mode = try c.decode(UInt8.self, forKey: .mode)
        guard vias.count == 2, psgs.count == 4, selected.count == 4 else {
            throw DecodingError.dataCorruptedError(forKey: .vias, in: c, debugDescription: "two VIAs and four sound chips")
        }
        refresh()
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vias, forKey: .vias)
        try c.encode(psgs, forKey: .psgs)
        try c.encode(selected, forKey: .selected)
        try c.encode(mode, forKey: .mode)
    }
}
