import Foundation

/// The 16K language card in slot 0: RAM for $D000-$FFFF, $D000-$DFFF twice
/// (banks 1 and 2), read in place of the ROM or not, write-enabled or not, by
/// $C080-$C08F (Docs/Hardware.md).  The //e has it built in; the ][ and ][+
/// run without it while `Apple2Machine.languageCardEnabled` is off (48K: the
/// ROM at $D000-$FFFF, $C080-$C08F nothing).  The machine maps its RAM into
/// the CPU's memory as it is read and written (`Apple2Machine`): the card
/// holds the switches and, while not mapped, the RAM.
public nonisolated final class LanguageCard: PeripheralCard, Codable {
    public static let slot = 0

    /// $0000: $D000 bank 1, $1000: $D000 bank 2, $2000: $E000-$FFFF.
    var ram = [UInt8](repeating: 0, count: 0x4000)
    /// No ROM behind it: always read and written, the switches pick the bank only.
    let ramOnly: Bool
    public private(set) var readsRAM: Bool
    public private(set) var writesRAM = true
    public private(set) var bank2 = true
    /// An odd switch was read: a second read in a row enables writing.
    private var preWrite = false

    init(ramOnly: Bool) {
        self.ramOnly = ramOnly
        readsRAM = ramOnly
    }

    override public var name: String { "Language Card" }

    /// As after RESET: read ROM (with none: RAM), write RAM, bank 2.
    override public func reset() {
        readsRAM = ramOnly
        writesRAM = true
        bank2 = true
        preWrite = false
    }

    /// As at power-on: RESET's switches, the RAM cleared.
    override public func powerOn() {
        reset()
        ram = [UInt8](repeating: 0, count: 0x4000)
    }

    /// $C080 + n: bit 3 the bank (0: bank 2); bits 0-1 equal: read RAM;
    /// bit 0 set: two reads in a row enable writing; bit 0 clear disables it.
    /// (The machine maps the RAM after it.)
    override public func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
        bank2 = n & 8 == 0
        guard !ramOnly else { return 0 }
        readsRAM = n & 1 == n >> 1 & 1
        if n & 1 != 0 {
            if !write && preWrite { writesRAM = true }
            preWrite = !write
        } else {
            writesRAM = false
            preWrite = false
        }
        return 0
    }

    override public func copy() -> LanguageCard {
        let c = LanguageCard(ramOnly: ramOnly)
        (c.ram, c.readsRAM, c.writesRAM, c.bank2, c.preWrite) = (ram, readsRAM, writesRAM, bank2, preWrite)
        return c
    }

    /// `ram`'s offset of `a` ($D000-$FFFF).
    @inline(__always) func offset(_ a: UInt16) -> Int {
        a >= 0xE000 ? Int(a) - 0xC000 : Int(a) - (bank2 ? 0xC000 : 0xD000)
    }

    var description: String {
        "LC: read \(readsRAM ? "RAM" : "ROM"), write \(writesRAM ? "RAM" : "–"), bank \(bank2 ? 2 : 1)"
    }

    // MARK: a saved state (`Apple2Machine.State`): the RAM as `Data`

    private enum CodingKeys: String, CodingKey {
        case ram, ramOnly, readsRAM, writesRAM, bank2, preWrite
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ram = [UInt8](try c.decode(Data.self, forKey: .ram))
        ramOnly = try c.decode(Bool.self, forKey: .ramOnly)
        readsRAM = try c.decode(Bool.self, forKey: .readsRAM)
        writesRAM = try c.decode(Bool.self, forKey: .writesRAM)
        bank2 = try c.decode(Bool.self, forKey: .bank2)
        preWrite = try c.decode(Bool.self, forKey: .preWrite)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Data(ram), forKey: .ram)
        try c.encode(ramOnly, forKey: .ramOnly)
        try c.encode(readsRAM, forKey: .readsRAM)
        try c.encode(writesRAM, forKey: .writesRAM)
        try c.encode(bank2, forKey: .bank2)
        try c.encode(preWrite, forKey: .preWrite)
    }

    /// Takes `other`'s switches and RAM (a state restored).
    func take(_ other: LanguageCard) {
        (ram, readsRAM, writesRAM, bank2, preWrite) = (other.ram, other.readsRAM, other.writesRAM, other.bank2, other.preWrite)
    }

    /// Out of the machine (the ][/][+ without one): as if read ROM and
    /// write-protected, so the machine's paths for $D000-$FFFF see no RAM.
    func pullOut() {
        reset()
        writesRAM = false
        readsRAM = false
    }
}
