import Foundation

/// A No-Slot Clock (Dallas SmartWatch DS1216), in no slot: it sits under
/// a ROM and is reached through the ROM's addresses (as AppleWin has it) –
/// the //e's internal ROM at $C300-$C3FF (while it is the one seen there)
/// and at $C800-$C8FF (while INTCXROM is on), the ][/][+'s at $F800-$FFFF
/// (while the ROM is read and the language card isn't written).  On while
/// `Apple2Machine.noSlotClockEnabled`.  It needs a driver of its own on the
/// boot disk (ProDOS has none): `NS.CLOCK.SYSTEM`, for one, from
/// https://github.com/a2stuff/prodos-drivers.
///
/// An access with A2 low writes the bit on A0, one with A2 high reads a
/// bit on D0 (the rest of the byte is the ROM's).  Until 64 bits written
/// match the pattern (`pattern`, low bit first; a read starts it over, a
/// bit that doesn't match ignores the rest) the clock does nothing and
/// the ROM reads as it is; then 64 bits come out, low bit first: the
/// hundredths of a second, seconds, minutes, hours, day of the week (1
/// Sunday), day of the month, month and year (00-99), two BCD digits each.
/// Its time is the host's, written to it in vain (Docs/Hardware.md "Clocks").
public nonisolated struct NoSlotClock: Codable, Equatable, Sendable {
    /// The bits that open the clock.
    public static let pattern: UInt64 = 0x5CA3_3AC5_5CA3_3AC5

    /// The time, as the clock reads it out.
    public internal(set) var register: UInt64 = 0
    /// The next bit of `register` (0-63).
    var bit = 0
    /// The bits of `pattern` matched so far.
    var matched = 0
    /// The pattern matched: `register` is read (or written) bit by bit.
    public internal(set) var isOpen = false
    /// Bits written are compared with `pattern` (a read sets it again).
    var listening = true

    /// As at power-on: closed, listening.
    mutating func reset() {
        (matched, isOpen, listening) = (0, false, true)
    }

    /// An access of the ROM's `address` that reads `byte`: the byte read,
    /// the clock's bit in D0 while it is read.  `now`: the host's time.
    mutating func access(_ address: UInt16, byte: UInt8, now: () -> Date) -> UInt8 {
        if address & 4 != 0 {
            guard isOpen else {
                (matched, listening) = (0, true)
                return byte
            }
            let out = UInt8(register >> UInt64(bit) & 1)
            next()
            return byte & 0xFE | out
        }
        guard listening else { return byte }
        if isOpen {
            next()                              // written: the clock keeps the host's time
        } else if UInt64(address & 1) == Self.pattern >> UInt64(matched) & 1 {
            matched += 1
            if matched == 64 {
                (matched, isOpen, bit) = (0, true, 0)
                register = Self.register(for: now())
            }
        } else {
            listening = false
        }
        return byte
    }

    /// The next bit of `register`; after the 64th, closed.
    private mutating func next() {
        bit += 1
        if bit == 64 { (bit, isOpen) = (0, false) }
    }

    /// The register at `date` (local time).
    static func register(for date: Date) -> UInt64 {
        let c = Calendar.current.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second, .nanosecond],
                                                from: date)
        let fields = [c.nanosecond! / 10_000_000, c.second!, c.minute!, c.hour!, c.weekday!, c.day!, c.month!, c.year! % 100]
        return fields.enumerated().reduce(0) { $0 | UInt64(bcd($1.element)) << UInt64($1.offset * 8) }
    }
}
