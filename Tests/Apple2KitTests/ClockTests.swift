import Foundation
import Testing
@testable import Apple2Kit

/// The clocks: the ThunderClock Plus card (`ThunderClockCard`, its µPD1990AC
/// chip) and the No-Slot Clock (`NoSlotClock`), each at a set time.  The
/// No-Slot Clock is read by NS.CLOCK.SYSTEM's own routine; the ThunderClock
/// by its firmware (`ThunderClockPlus.rom`, as the other ROMs not in the
/// package: those tests are skipped without it).
@MainActor
struct ClockTests {
    /// Sunday, 29 November 2026, 18:05:30.25, local time.
    static let date: Date = {
        let c = DateComponents(year: 2026, month: 11, day: 29, hour: 18, minute: 5, second: 30, nanosecond: 250_000_000)
        return Calendar.current.date(from: c)!
    }()

    nonisolated static let romDirectory: URL = {
        if let path = ProcessInfo.processInfo.environment["APPLE2_ROMS"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../roms").standardizedFileURL
    }()

    nonisolated static var hasClockROM: Bool {
        ["apple2plus", ROMs.diskROMName, ROMs.clockROMName].allSatisfy {
            FileManager.default.fileExists(atPath: romDirectory.appendingPathComponent($0 + ".rom").path)
        }
    }

    // MARK: the µPD1990AC

    /// Pins: bit 0 DATA IN, 1 CLK, 2 STB, 3-5 the command.
    static func strobe(_ chip: inout UPD1990AC, _ command: UPD1990AC.Command, at date: Date) {
        chip.write(command.rawValue << 3, now: date)
        chip.write(command.rawValue << 3 | 4, now: date)
        chip.write(command.rawValue << 3, now: date)
    }

    /// The 40 bits shifted out, `bits` (low first) shifted in.
    static func shift(_ chip: inout UPD1990AC, in bits: UInt64 = 0, at date: Date) -> UInt64 {
        var out: UInt64 = 0
        for i in 0 ..< 40 {
            if chip.dataOut(now: date) { out |= 1 << UInt64(i) }
            let bit = UInt8(bits >> UInt64(i) & 1), pins = UPD1990AC.Command.shift.rawValue << 3 | bit
            chip.write(pins, now: date)
            chip.write(pins | 2, now: date)
            chip.write(pins, now: date)
        }
        return out
    }

    @Test func theChipReadsTheTime() {
        var chip = UPD1990AC()
        Self.strobe(&chip, .readTime, at: Self.date)
        Self.strobe(&chip, .shift, at: Self.date)
        // 30 s, 05 min, 18 h, the 29th, Sunday (0), November
        #expect(Self.shift(&chip, at: Self.date) == 0xB_0_29_18_05_30)
    }

    @Test func theChipIsSet() {
        var chip = UPD1990AC()
        Self.strobe(&chip, .shift, at: Self.date)
        _ = Self.shift(&chip, in: 0x3_1_24_23_59_00, at: Self.date)     // 24 March, 23:59:00
        Self.strobe(&chip, .setTime, at: Self.date)
        let later = Self.date.addingTimeInterval(61)
        Self.strobe(&chip, .readTime, at: later)
        Self.strobe(&chip, .shift, at: later)
        // a minute on, Wednesday 25 March 2026 (the year as it was)
        #expect(Self.shift(&chip, at: later) == 0x3_3_25_00_00_01)
    }

    @Test func theChipHolds() {
        var chip = UPD1990AC()
        Self.strobe(&chip, .hold, at: Self.date)
        #expect(chip.dataOut(now: Self.date))                         // 1 Hz: high the first half second
        #expect(!chip.dataOut(now: Self.date.addingTimeInterval(0.5)))
    }

    // MARK: the ThunderClock

    @Test(.enabled(if: hasClockROM, "no ThunderClockPlus.rom")) func theCardIsAThunderClock() throws {
        let m = try ROMs.machine(.apple2Plus, roms: .directory(Self.romDirectory))
        #expect(m.cards.map(\.slot) == [0, 4, 4, 4, 4, 5, 6, 7])
        #expect(!m.thunderClockEnabled && m.cpu.read(0xC500) == 0)
        m.thunderClockEnabled = true
        #expect(m.slots[5] === m.thunderClock)
        // what ProDOS looks for
        #expect([0xC500, 0xC502, 0xC504, 0xC506].map { m.cpu.read($0) } == [0x08, 0x28, 0x58, 0x70])
        // its expansion ROM: $C800 once $C5xx is touched, until $CFFF
        #expect(m.cpu.read(0xC800) == 0x08)
        _ = m.cpu.read(0xCFFF)
        #expect(m.cpu.read(0xC800) == 0)
        _ = m.cpu.read(0xC5FF)
        #expect(m.cpu.read(0xC900) == m.thunderClock.rom![0x100])
        m.thunderClockEnabled = false
        #expect(m.cpu.read(0xC800) == 0 && m.cpu.read(0xC500) == 0)
    }

    /// As ProDOS's driver: "#" (numeric) to $Cn0B, then $Cn08 reads the time
    /// into $200: month, day of the week, day, hour, minute, second.
    @Test(.enabled(if: hasClockROM, "no ThunderClockPlus.rom")) func theFirmwareReadsTheTime() throws {
        let m = try ROMs.machine(.apple2Plus, roms: .directory(Self.romDirectory))
        m.clockTime = { Self.date }
        m.thunderClockEnabled = true
        m.cpu.a = 0xA3
        try m.call(0xC50B)
        try m.call(0xC508)
        let text = String(decoding: m.cpu.mem[0x200 ..< 0x211].map { $0 & 0x7F }, as: UTF8.self)
        #expect(text == "11,00,29,18,05,30")
        #expect(m.cpu.mem[0x211] == 0x8D)
    }

    @Test(.enabled(if: hasClockROM, "no ThunderClockPlus.rom")) func theCardIsCopiedAndKept() throws {
        let m = try ROMs.machine(.apple2Plus, roms: .directory(Self.romDirectory))
        m.thunderClockEnabled = true
        m.noSlotClockEnabled = true
        _ = m.cpu.read(0xC500)
        let c = m.copy()
        #expect(c.thunderClockEnabled && c.slots[5] === c.thunderClock && c.noSlotClockEnabled)
        #expect(c.cpu.read(0xC800) == 0x08)                          // its expansion ROM still in
        let restored = try ROMs.machine(.apple2Plus, roms: .directory(Self.romDirectory))
        try restored.restore(m.state)
        #expect(restored.thunderClockEnabled && restored.noSlotClockEnabled && restored.cpu.read(0xC800) == 0x08)
    }

    /// Put in slot 2, its ROM page is at $C200 and its expansion ROM follows.
    @Test(.enabled(if: hasClockROM, "no ThunderClockPlus.rom")) func theCardInAnotherSlot() throws {
        let m = try ROMs.machine(.apple2Plus, roms: .directory(Self.romDirectory))
        #expect(m.put(.thunderClock, inSlot: 2) && m.slots[5] == nil)
        #expect([0xC200, 0xC202, 0xC204, 0xC206].map { m.cpu.read($0) } == [0x08, 0x28, 0x58, 0x70])
        #expect(m.cpu.read(0xC800) == 0x08)
    }

    @Test func noROMNoThunderClock() {
        let m = CardTests.machine()
        #expect(!m.cards.contains { $0 === m.thunderClock })
        m.thunderClockEnabled = true
        #expect(!m.thunderClockEnabled && m.slots[5] == nil)
    }

    // MARK: the No-Slot Clock

    @Test func theClockOpensToThePattern() {
        var nsc = NoSlotClock()
        _ = nsc.access(0xC304, byte: 0, now: { Self.date })          // a read: start over
        for i in 0 ..< 64 {
            _ = nsc.access(0xC300 | UInt16(NoSlotClock.pattern >> UInt64(i) & 1), byte: 0, now: { Self.date })
        }
        #expect(nsc.isOpen)
        var bits: UInt64 = 0
        for i in 0 ..< 64 { bits |= UInt64(nsc.access(0xC304, byte: 0xEA, now: { Self.date }) & 1) << UInt64(i) }
        // .25 s, 30 s, 05 min, 18 h, Sunday (1), the 29th, November, (20)26
        #expect(bits == 0x26_11_29_01_18_05_30_25)
        #expect(!nsc.isOpen)
    }

    @Test func aWrongBitShutsTheClock() {
        var nsc = NoSlotClock()
        _ = nsc.access(0xC301, byte: 0, now: { Self.date })          // the pattern's first bit is 1: the rest is ignored
        for i in 0 ..< 64 {
            _ = nsc.access(0xC300 | UInt16(NoSlotClock.pattern >> UInt64(i) & 1), byte: 0, now: { Self.date })
        }
        #expect(!nsc.isOpen)
    }

    /// NS.CLOCK.SYSTEM's routine ($13F5-$1470, AppleWin's
    /// docs/NoSlotClock/NoSlotClockDriverDisassembly.txt): opens the clock
    /// through $C300 and $C304 (`page`, the high byte) and puts the time
    /// in ProDOS's $BF90-$BF93.
    static func driver(page: UInt8) -> [UInt8] {
        [0x08, 0x78, 0xAD, 0xFF, 0xCF, 0x48, 0x8D, 0x00, page, 0xAD, 0x04, page, 0xA2, 0x08,
         0xBD, 0x68, 0x14, 0x38, 0x6A, 0x48, 0xA9, 0x00, 0x2A, 0xA8, 0xB9, 0x00, page, 0x68, 0x4A, 0xD0, 0xF4,
         0xCA, 0xD0, 0xEC, 0xA2, 0x08, 0xA0, 0x08, 0xAD, 0x04, page, 0x6A, 0x7E, 0xFF, 0x01, 0x88, 0xD0, 0xF6,
         0xBD, 0xFF, 0x01, 0x4A, 0x4A, 0x4A, 0x4A, 0xA8, 0xF0, 0x0E, 0xBD, 0xFF, 0x01, 0x29, 0x0F, 0x18,
         0x69, 0x0A, 0x88, 0xD0, 0xFB, 0x9D, 0xFF, 0x01, 0xCA, 0xD0, 0xD9, 0xAD, 0x04, 0x02, 0x8D, 0x93, 0xBF,
         0xAD, 0x05, 0x02, 0x8D, 0x92, 0xBF, 0xAD, 0x01, 0x02, 0x0A, 0x0A, 0x0A, 0x0A, 0x0A, 0x0D, 0x02, 0x02,
         0x8D, 0x90, 0xBF, 0xAD, 0x00, 0x02, 0x2A, 0x8D, 0x91, 0xBF, 0x68, 0x30, 0x03, 0x8D, 0xFF, 0xCF,
         0x28, 0x60, 0x5C, 0xA3, 0x3A, 0xC5, 0x5C, 0xA3, 0x3A, 0xC5]
    }

    /// Runs the driver on `m` (its clock at `date`): ProDOS's date and time,
    /// year, month, day, hour, minute.
    static func readNoSlotClock(_ m: Apple2Machine, page: UInt8) throws -> [Int] {
        m.clockTime = { Self.date }
        let code = driver(page: page)
        #expect(code.count == 0x1471 - 0x13F5 && code[0x1469 - 0x13F5] == 0x5C)
        m.cpu.mem.replaceSubrange(0x13F5 ..< 0x13F5 + code.count, with: code)
        try m.call(0x13F5)
        let mem = m.cpu.mem, date = Int(mem[0xBF90]) | Int(mem[0xBF91]) << 8
        return [date >> 9, date >> 5 & 0xF, date & 0x1F, Int(mem[0xBF93]), Int(mem[0xBF92])]
    }

    @Test func theDriverReadsTheIIesClock() throws {
        let m = CardTests.machine(.apple2eEnhanced)
        #expect(try Self.readNoSlotClock(m, page: 0xC3) == [0, 0, 0, 0, 0])   // none: the ROM's NOPs
        m.noSlotClockEnabled = true
        #expect(try Self.readNoSlotClock(m, page: 0xC3) == [26, 11, 29, 18, 5])
        #expect(m.cpu.read(0xC304) == 0xEA)                           // closed again: the ROM
    }

    @Test func theDriverReadsTheIIPlusClock() throws {
        let m = CardTests.machine()
        m.noSlotClockEnabled = true
        _ = m.cpu.read(0xC082)                                        // the ROM, not written (the driver's BIT $C082)
        #expect(try Self.readNoSlotClock(m, page: 0xF8) == [26, 11, 29, 18, 5])
        _ = m.cpu.read(0xC083)
        _ = m.cpu.read(0xC083)                                        // the language card's RAM: no clock
        #expect(try Self.readNoSlotClock(m, page: 0xF8) == [0, 0, 0, 0, 0])
    }
}
