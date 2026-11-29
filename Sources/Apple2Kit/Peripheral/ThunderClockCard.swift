import Foundation

/// A ThunderClock Plus in slot 5 (`PeripheralCard`), in the slot while
/// `Apple2Machine.thunderClockEnabled`; among the machine's cards only with
/// its ROM (`ThunderClockPlus.rom`, `ROMs`).  The card's own firmware runs:
/// its 2K ROM is the expansion ROM at $C800-$CFFF, the first page of it the
/// slot's ROM page as well ($Cn00 $08, $Cn02 $28, $Cn04 $58, $Cn06 $70:
/// what ProDOS looks for, then it reads the clock through $Cn08 and $Cn0B).
///
/// The firmware talks to the card's clock chip (`UPD1990AC`) through one
/// switch, $C080 + slot × 16: written, its bits are the chip's pins (bit 0
/// DATA IN, 1 CLK, 2 STB, 3-5 the command C0-C2); read, bit 7 is DATA OUT.
/// The chip keeps the host's time (`now`), or the time a program set it to
/// (by how far it is from the host's).  It has no year: ProDOS works it
/// out from the date and the day of the week (Docs/Hardware.md "Clocks").
public nonisolated final class ThunderClockCard: PeripheralCard {
    public static let slot = 5
    /// The ROM's size: 2K.
    public static let romSize = 0x800

    /// The card's firmware; nil: none (the machine leaves the card out of
    /// its `cards`).
    public let rom: [UInt8]?
    private let page: [UInt8]?
    /// The clock chip.
    public internal(set) var chip = UPD1990AC()
    /// The host's time, as the chip keeps it (`Apple2Machine.clockTime`).
    public var now: () -> Date = { Date() }

    public init(rom: [UInt8]?) {
        precondition(rom.map { $0.count == ThunderClockCard.romSize } ?? true, "the 2K ThunderClock Plus ROM")
        self.rom = rom
        page = rom.map { Array($0[0 ..< 0x100]) }
    }

    override public var name: String { "ThunderClock Plus" }
    override public var romPage: [UInt8]? { page }
    override public var expansionROM: [UInt8]? { rom }

    /// $C0n0-$C0nF: written, the chip's pins; read, DATA OUT in bit 7.
    override public func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
        if write {
            chip.write(value, now: now())
            return 0
        }
        return chip.dataOut(now: now()) ? 0x80 : 0
    }

    /// Its pins and register as at first; the time (battery-backed) stays.
    override public func powerOn() {
        chip = UPD1990AC(offset: chip.offset)
    }

    override public func copy() -> ThunderClockCard {
        let c = ThunderClockCard(rom: rom)
        (c.chip, c.now) = (chip, now)
        return c
    }
}

/// NEC's µPD1990AC, a clock chip: a 40-bit shift register (`register`),
/// read and written a bit at a time, and the time it keeps.  The register,
/// low bit first: the seconds, minutes, hours and day of the month (two BCD
/// digits each), the day of the week (4 bits, 0 Sunday) and the month (4
/// bits, 1-12).  The command (C0-C2) is taken as STB goes high: 0 hold, 1
/// shift (DATA OUT the register's low bit; at each rise of CLK the register
/// shifts down, DATA IN going in at the top), 2 set the time from the
/// register, 3 put the time in the register; 4-7 (test pulses) do nothing
/// here.  Holding, setting or reading the time, DATA OUT is a 1 Hz signal.
public nonisolated struct UPD1990AC: Codable, Equatable, Sendable {
    public enum Command: UInt8, Sendable {
        case hold, shift, setTime, readTime
    }

    public internal(set) var register: UInt64 = 0
    /// The command taken (0-7).
    public internal(set) var command: UInt8 = 0
    /// The pins as last written.
    var clock = false, strobe = false
    /// How far (in seconds) its time is from the host's: 0 until a
    /// program sets it.
    public internal(set) var offset: TimeInterval = 0

    /// The pins written (bit 0 DATA IN, 1 CLK, 2 STB, 3-5 C0-C2) at the host's time `now`.
    mutating func write(_ pins: UInt8, now: Date) {
        let dataIn = pins & 1 != 0, clk = pins & 2 != 0, stb = pins & 4 != 0
        if stb && !strobe {
            command = pins >> 3 & 7
            switch Command(rawValue: command) {
            case .setTime: setTime(now: now)
            case .readTime: register = Self.register(for: now.addingTimeInterval(offset))
            default: break
            }
        }
        if clk && !clock && command == Command.shift.rawValue {
            register = register >> 1 | (dataIn ? 1 << 39 : 0)
        }
        (clock, strobe) = (clk, stb)
    }

    /// DATA OUT at the host's time `now`.
    func dataOut(now: Date) -> Bool {
        switch Command(rawValue: command) {
        case .shift: return register & 1 != 0
        case .hold, .setTime, .readTime:
            let t = now.timeIntervalSinceReferenceDate + offset
            return t - t.rounded(.down) < 0.5
        case nil: return false
        }
    }

    /// The register as the chip has it at `date` (local time).
    static func register(for date: Date) -> UInt64 {
        let c = Calendar.current.dateComponents([.month, .day, .weekday, .hour, .minute, .second], from: date)
        let fields: [(Int, Int)] = [(bcd(c.second!), 0), (bcd(c.minute!), 8), (bcd(c.hour!), 16), (bcd(c.day!), 24),
                                    (c.weekday! - 1, 32), (c.month!, 36)]
        return fields.reduce(0) { $0 | UInt64($1.0) << UInt64($1.1) }
    }

    /// The time the register says, in the year of the chip's time, as the
    /// chip's (`offset`); a register that is no date leaves it.
    private mutating func setTime(now: Date) {
        let calendar = Calendar.current
        let register = register
        let field = { (shift: UInt64) in Int(register >> shift & 0xFF) }
        var c = DateComponents()
        c.year = calendar.component(.year, from: now.addingTimeInterval(offset))
        c.month = Int(register >> 36 & 0xF)
        (c.day, c.hour, c.minute, c.second) = (unbcd(field(24)), unbcd(field(16)), unbcd(field(8)), unbcd(field(0)))
        guard let date = calendar.date(from: c), calendar.component(.day, from: date) == c.day else { return }
        offset = date.timeIntervalSince(now)
    }
}

/// `n` (0-99) as two BCD digits.
nonisolated func bcd(_ n: Int) -> Int { (n / 10) << 4 | n % 10 }
/// Two BCD digits as a number.
nonisolated func unbcd(_ b: Int) -> Int { (b >> 4) * 10 + (b & 0xF) }
