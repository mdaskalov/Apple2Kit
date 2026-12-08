import Testing
@testable import Apple2Kit

/// The language card mapped into flat memory, a machine without ROMs, cards,
/// the I/O hook and copies: no ROM files needed (a ROM of $EA bytes stands in
/// where one is).
@Suite struct HostTests {
    private func plus() -> Apple2Machine {
        Apple2Machine(model: .apple2Plus, rom: [UInt8](repeating: 0xEA, count: 0x3000), diskROM: nil)
    }

    @Test func languageCardInFlatMemory() {
        let m = plus()
        #expect(m.cpu.read(0xD000) == 0xEA)                 // the ROM
        _ = m.cpu.read(0xC083); _ = m.cpu.read(0xC083)      // bank 2, read and write RAM
        #expect(!m.cpu.ioPages[0xD0] && !m.cpu.ioPages[0xFF])
        m.cpu.write(0xD000, 1)
        m.cpu.write(0xE000, 2)
        #expect(m.cpu.mem[0xD000] == 1 && m.cpu.mem[0xE000] == 2)
        _ = m.cpu.read(0xC08B); _ = m.cpu.read(0xC08B)      // bank 1
        #expect(m.languageCardBank == 1 && m.cpu.read(0xD000) == 0)
        m.cpu.write(0xD000, 3)
        _ = m.cpu.read(0xC083)                              // bank 2 again
        #expect(m.cpu.read(0xD000) == 1 && m.cpu.read(0xE000) == 2)
        _ = m.cpu.read(0xC080)                              // read RAM, write-protected: through `read`/`write`
        #expect(m.cpu.ioPages[0xD0])
        m.cpu.write(0xD000, 9)
        #expect(m.cpu.read(0xD000) == 1)
        _ = m.cpu.read(0xC082)                              // the ROM
        #expect(m.cpu.read(0xD000) == 0xEA && m.cpu.read(0xE000) == 0xEA)
        let ram = m.languageCardRAM
        #expect(ram[0] == 3 && ram[0x1000] == 1 && ram[0x2000] == 2)
        _ = m.cpu.read(0xC083); _ = m.cpu.read(0xC083)
        #expect(m.peek(0xD000) == 1 && m.languageCardRAM == ram)
    }

    @Test func withoutROMsTheROMIsRAM() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        var card = [UInt8](repeating: 0, count: 0x4000)
        card[0] = 0x11; card[0x1000] = 0x22; card[0x3FFF] = 0x33
        var main = [UInt8](repeating: 0, count: 0x10000)
        main[0x0300] = 0x44
        m.load(memory: main, languageCard: card)
        m.writeROM([0xA1, 0xA2], at: 0xD000)
        m.writeROM([0xA3, 0xA4], at: 0xFFFE)                // cut off at $FFFF
        #expect(m.cpu.mem[0x0300] == 0x44 && !m.readsLanguageCardRAM)
        #expect(m.cpu.read(0xD000) == 0xA1 && m.cpu.read(0xFFFF) == 0xA4 && m.romContents.count == 0x3000)
        m.cpu.write(0xD001, 0x66)                           // read ROM, write RAM: both written
        #expect(m.cpu.read(0xD001) == 0x66 && m.romContents[1] == 0x66 && m.languageCardRAM[0x1001] == 0x66)
        _ = m.cpu.read(0xC083); _ = m.cpu.read(0xC083)      // the card's RAM, bank 2, written
        #expect(m.readsLanguageCardRAM && m.cpu.mem[0xD000] == 0x22 && m.cpu.mem[0xFFFF] == 0x33)
        m.cpu.write(0xD002, 0x77)                           // the card's only
        _ = m.cpu.read(0xC08A)                              // bank 1, read-only: ROM again
        #expect(m.cpu.read(0xD000) == 0xA1 && m.romContents[2] == 0 && m.languageCardRAM[0x1002] == 0x77)
        m.cpu.write(0xD003, 0x88)                           // the ROM's place only
        #expect(m.romContents[3] == 0x88 && m.languageCardRAM[3] == 0)
        m.reset()
        m.powerOn()                                         // kept as a ROM is
        #expect(m.cpu.read(0xD000) == 0xA1 && m.cpu.read(0xD003) == 0x88)
        #expect(m.cpu.read(0xC600) == 0 && m.cpu.read(0xC300) == 0)     // no ROM in the slots
        let other = m.copy()
        let restored = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        #expect(throws: Never.self) { try restored.restore(m.state) }
        #expect(other.romContents == m.romContents && restored.romContents == m.romContents)
    }

    @Test func withoutROMsTheIIeTakesItsInternalROM() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        #expect(m.cpu.read(0xC300) == 0)                    // the slot's until loaded
        var image = [UInt8](repeating: 0, count: 0x3F00)    // $C100-$FFFF
        image[0x0200] = 0xC3; image[0x0F00] = 0xD0; image[0x3EFF] = 0xFF
        m.writeROM(image, at: 0xC100)
        #expect(m.cpu.read(0xC300) == 0xC3 && m.cpu.read(0xD000) == 0xD0 && m.cpu.read(0xFFFF) == 0xFF)
        #expect(m.romContents.count == 0x3000 && m.romContents[0] == 0xD0)
        m.cpu.write(0xD000, 0x55)                           // still RAM
        #expect(m.cpu.read(0xD000) == 0x55)
        let restored = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        #expect(throws: Never.self) { try restored.restore(m.state) }
        let other = m.copy()
        #expect(restored.cpu.read(0xC300) == 0xC3 && other.cpu.read(0xC300) == 0xC3)
    }

    @Test func withoutROMsTheLanguageCardComesOut() {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        #expect(m.canUnplug(m.languageCard))
        m.languageCardEnabled = false
        m.cpu.write(0xE000, 0x12)
        _ = m.cpu.read(0xC083); _ = m.cpu.read(0xC083)      // nothing there
        #expect(m.cpu.read(0xE000) == 0x12 && m.romContents[0x1000] == 0x12)
    }

    private final class Card: PeripheralCard {
        let page = (0 ..< 256).map { UInt8($0 ^ 0x5A) }
        var accessed: [Int] = []
        override var romPage: [UInt8]? { page }
        override func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 {
            accessed.append(n)
            return 0x77
        }
    }

    @Test func cardsAndTheHook() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        let card = Card()
        m.insert(card, slot: 2)
        #expect(m.cpu.read(0xC20C) == 0x0C ^ 0x5A && m.cpu.mem[0xC2FB] == 0xFB ^ 0x5A)
        #expect(m.cpu.read(0xC0A3) == 0x77 && card.accessed == [3])
        m.insert(nil, slot: 2)
        #expect(m.cpu.read(0xC20C) == 0 && m.cpu.read(0xC0A3) == 0)

        var seen: [(UInt16, Bool)] = []
        m.ioHook = { address, write, _ in
            seen.append((address, write))
            return address == 0xC000 ? 0xC1 : nil
        }
        #expect(m.cpu.read(0xC000) == 0xC1)
        m.clicks = []
        _ = m.cpu.read(0xC030)                              // the machine's: a click
        #expect(m.takeClicks().count == 1 && seen.count == 2)
    }

    @Test func printOnABlankScreen() {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        var rows = m.screenText().split(separator: "\n", omittingEmptySubsequences: false)
        #expect(rows.count == 24 && rows.allSatisfy { $0 == String(repeating: " ", count: 40) })   // no ROM: blank
        m.print("Loading...")
        rows = m.screenText().split(separator: "\n", omittingEmptySubsequences: false)
        #expect(rows[12] == String(repeating: " ", count: 15) + "LOADING..." + String(repeating: " ", count: 15))
        m.print("ABCD", atX: 38, y: 0, cls: false)                      // cut off at the row's end
        m.print("é" + String(repeating: "X", count: 50), y: 23, cls: false)     // too long, not ASCII
        m.print("off the screen", y: 24, cls: false)
        rows = m.screenText().split(separator: "\n", omittingEmptySubsequences: false)
        #expect(rows[0].hasSuffix(" AB") && rows[1] == String(repeating: " ", count: 40))
        #expect(rows[23] == String(repeating: "X", count: 40) && rows[12].contains("LOADING"))
        #expect(m.cpu.mem.count == 0x10000)
        m.print("lower", atX: 0, y: 0, uppercased: false)
        #expect(m.cpu.mem[0x400] == 0xEC)                               // as given: "l"
        let e = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        e.print("Hi", atX: 0, y: 0)
        #expect(e.screenText().hasPrefix("Hi "))                        // the //e: lower case
    }

    @Test func copiesAreIndependent() {
        let m = plus()
        _ = m.cpu.read(0xC08B); _ = m.cpu.read(0xC08B)      // bank 1 in flat memory
        m.cpu.write(0xD000, 1)
        m.cpu.write(0x2000, 2)
        m.cpu.pc = 0x1234
        let c = m.copy()
        #expect(c.cpu.read(0xD000) == 1 && c.cpu.read(0x2000) == 2 && c.cpu.pc == 0x1234 && c.languageCardBank == 1)
        c.cpu.write(0xD000, 9)
        _ = c.cpu.read(0xC083)
        #expect(m.cpu.read(0xD000) == 1 && m.languageCardBank == 1 && c.languageCardBank == 2)
        #expect(c.languageCardRAM[0] == 9 && m.languageCardRAM[0] == 1)
    }
}

/// `Apple2.load` without ROMs: up to $FFFF, the ROM's place written, the
/// I/O pages ($C000-$CFFF) left out and said so.
@MainActor
@Test func loadIntoTheROMsPlace() {
    let apple = Apple2(roms: .none)
    let bytes = (0 ..< 0x1004).map { UInt8($0 & 0xFF) }     // $BFFE-$D001
    apple.load(bytes, at: 0xBFFE, run: false)
    let m = apple.machine
    #expect(m.peek(0xBFFE) == 0 && m.peek(0xBFFF) == 1)
    #expect(m.peek(0xD000) == 0x02 && m.peek(0xD001) == 0x03 && m.romContents[0] == 0x02)
    #expect(apple.message == "4096 bytes at $C000-$CFFF (I/O) were left out.")
    apple.load([0xEA, 0x60, 0x99], at: 0xFFFE, run: false)
    #expect(m.peek(0xFFFE) == 0xEA && m.peek(0xFFFF) == 0x60)
    #expect(apple.message == "1 bytes past $FFFF were left out.")
}
