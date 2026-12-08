import MOS6502
import Testing
@testable import Apple2Kit

/// The //e's aux memory (the extended 80-column card), 80 columns and double
/// hi-res, on a //e without ROMs.
@Suite struct IIeTests {
    private func iie(_ model: Apple2Machine.Model = .apple2e) -> Apple2Machine {
        Apple2Machine(model: model, rom: nil, diskROM: nil)
    }

    /// Throws switch `address` (a write, as the //e's $C000-$C00F want).
    private func set(_ m: Apple2Machine, _ address: UInt16) {
        m.cpu.write(address, 0)
    }

    @Test func enhancedHasA65C02() {
        #expect(iie(.apple2eEnhanced).cpu.variant == .cmos65C02)
        #expect(iie().cpu.variant == .nmos6502)
    }

    @Test func ramReadAndRamWrite() {
        let m = iie()
        m.cpu.write(0x1234, 0x11)
        set(m, 0xC005)                                      // RAMWRT: writes to aux
        #expect(m.cpu.ioWritePages[0x12] && m.cpu.read(0xC014) & 0x80 != 0)
        m.cpu.write(0x1234, 0x22)
        #expect(m.cpu.read(0x1234) == 0x11 && m.cpu.mem[0x1234] == 0x11)
        set(m, 0xC003)                                      // RAMRD: reads aux, in `cpu.mem`
        #expect(!m.cpu.ioWritePages[0x12] && m.cpu.mem[0x1234] == 0x22)
        set(m, 0xC004)                                      // writes to main again
        m.cpu.write(0x1234, 0x33)
        #expect(m.cpu.read(0x1234) == 0x22)
        set(m, 0xC002)
        #expect(m.cpu.read(0x1234) == 0x33)
        #expect(m.ram()[0x1234] == 0x33 && m.ram(aux: true)[0x1234] == 0x22)
        #expect(m.cpu.read(0x0080) == 0)                    // the zero page: ALTZP's, not RAMRD's
    }

    @Test func store80AndPage2PickTheBankOfPage1() {
        let m = iie()
        set(m, 0xC001)                                      // 80STORE
        _ = m.cpu.read(0xC055)                              // PAGE2: aux text page 1
        m.cpu.write(0x0400, 0xC1)
        m.cpu.write(0x2000, 0x7F)                           // HIRES off: hi-res page 1 by RAMWRT, main
        #expect(m.video.page2 && !m.displayMode.page2)
        _ = m.cpu.read(0xC057)                              // HIRES: aux hi-res page 1 too
        m.cpu.write(0x2001, 0x55)
        _ = m.cpu.read(0xC054)
        #expect(m.cpu.read(0x0400) == 0xA0 && m.cpu.read(0x2000) == 0x7F && m.cpu.read(0x2001) == 0)   // main: blank
        #expect(m.ram(aux: true)[0x0400] == 0xC1 && m.ram(aux: true)[0x2001] == 0x55)
        set(m, 0xC000)
        _ = m.cpu.read(0xC055)                              // without 80STORE: page 2 shown
        #expect(m.displayMode.page2 && m.cpu.read(0x0400) == 0xA0)
    }

    @Test func altZPSwapsTheStackAndTheLanguageCard() {
        let m = iie()
        m.cpu.write(0x01FF, 0x42)
        _ = m.cpu.read(0xC083); _ = m.cpu.read(0xC083)      // the card's RAM, read and written
        m.cpu.write(0xD000, 0x05)
        set(m, 0xC009)                                      // ALTZP
        #expect(m.cpu.mem[0x1FF] == 0 && m.cpu.read(0xD000) == 0)
        m.cpu.write(0xD000, 0x06)
        m.cpu.write(0x00FF, 0x07)
        set(m, 0xC008)
        #expect(m.cpu.mem[0x1FF] == 0x42 && m.cpu.read(0xD000) == 0x05 && m.cpu.read(0x00FF) == 0)
        #expect(m.languageCardRAM[0x1000] == 0x05)
        set(m, 0xC009)
        #expect(m.languageCardRAM[0x1000] == 0x05 && m.cpu.read(0xD000) == 0x06 && m.cpu.read(0x00FF) == 0x07)
    }

    @Test func copiesAndResetKeepAuxMemory() {
        let m = iie()
        set(m, 0xC005)
        m.cpu.write(0x6000, 0x99)
        let c = m.copy()
        c.cpu.write(0x6000, 0x98)
        #expect(m.ram(aux: true)[0x6000] == 0x99 && c.ram(aux: true)[0x6000] == 0x98)
        set(m, 0xC003)
        m.reset()                                           // main memory again, aux kept
        #expect(m.cpu.read(0x6000) == 0 && !m.cpu.ioWritePages[0x60] && m.ram(aux: true)[0x6000] == 0x99)
    }

    @Test func eightyColumns() {
        let m = iie()
        m.print("BDF", atX: 0, y: 0)                        // main: the odd columns
        set(m, 0xC005)
        for (i, c) in "ACE".utf8.enumerated() { m.cpu.write(0x0400 + UInt16(i), c | 0x80) }
        set(m, 0xC004)
        set(m, 0xC00D)                                      // 80COL
        #expect(m.screenText().hasPrefix("ABCDEF@ @ "))   // aux memory's zeros: inverse @
        #expect(m.video.description == "80-column text")
    }

    @Test func mouseTextOnTheEnhancedIIe() {
        for model in [Apple2Machine.Model.apple2e, .apple2eEnhanced] {
            let m = iie(model)
            _ = m.cpu.read(0xC051)                          // text
            set(m, 0xC00F)                                  // ALTCHARSET
            m.cpu.write(0x0400, 0x40)                       // closed apple, or inverse @
            let row0 = m.screenPixels(style: .color)[0 ..< 14]
            if model == .apple2eEnhanced {                  // ....#.. as it is
                #expect(row0.indices.allSatisfy { row0[$0] == ($0 / 2 == 4 ? Screen.white : Screen.black) })
            } else {                                        // @'s ..###.. inverse
                #expect(row0.indices.allSatisfy { row0[$0] == ((2 ... 4).contains($0 / 2) ? Screen.black : Screen.white) })
            }
        }
    }

    @Test func doubleHiresColours() {
        let m = iie()
        for s: UInt16 in [0xC050, 0xC052, 0xC057, 0xC05E] { _ = m.cpu.read(s) }
        set(m, 0xC00D)
        #expect(m.displayMode.description == "Double hi-res")
        // magenta (lo-res 1) on line 0, dark blue (lo-res 2) on line 1: aux, main, aux, main
        let lines: [(address: UInt16, bytes: [UInt8])] = [(0x2000, [0x08, 0x11, 0x22, 0x44]), (0x2400, [0x11, 0x22, 0x44, 0x08])]
        for (address, bytes) in lines {
            for (i, byte) in bytes.enumerated() {
                set(m, i & 1 == 0 ? 0xC005 : 0xC004)
                m.cpu.write(address + UInt16(i / 2), byte)
            }
        }
        set(m, 0xC004)
        let pixels = m.screenPixels(style: .filled)
        #expect(pixels[0 ..< 28].allSatisfy { $0 == Screen.loresColours[1] })
        #expect(pixels[560 ..< 588].allSatisfy { $0 == Screen.loresColours[2] })
        #expect(pixels[28] == Screen.black)
        // Color: magenta's lit dots (3, 7, … 27) in it, the gaps between them dark, black around
        let color = m.screenPixels(style: .color)
        let gap = Screen.loresGapColours[1]
        #expect(color[0 ..< 3].allSatisfy { $0 == Screen.black })
        #expect(stride(from: 3, to: 28, by: 4).allSatisfy { color[$0] == Screen.loresColours[1] })
        #expect(color[4 ..< 7].allSatisfy { $0 == gap } && color[24 ..< 27].allSatisfy { $0 == gap })
        #expect(color[28 ..< 32].allSatisfy { $0 == Screen.black })
        #expect(color[560 ..< 588] != pixels[560 ..< 588])
        let mono = m.screenPixels(style: .monochrome)
        #expect(mono[3] == Screen.green && mono[0 ..< 3].allSatisfy { $0 == Screen.black })
        _ = m.cpu.read(0xC05F)                              // DHIRES off: hi-res from main memory alone
        #expect(m.displayMode.description == "Hi-res")
    }

    @Test func loresColourLines() {
        let m = iie()
        for s: UInt16 in [0xC050, 0xC052, 0xC054, 0xC056] { _ = m.cpu.read(s) }
        #expect(m.displayMode.description == "Lo-res")
        m.cpu.write(0x0400, 0xF9); m.cpu.write(0x0401, 0xF9)   // orange (9) over white (15), 2 blocks
        let filled = m.screenPixels(style: .filled)
        #expect(filled[0 ..< 28].allSatisfy { $0 == Screen.loresColours[9] } && filled[28] == Screen.black)
        // Color: orange's lit dots (2, 3, 6, 7, … 27) in it, the gaps between them dark, black around
        let color = m.screenPixels(style: .color)
        for line in 0 ..< 4 {
            let o = line * 560
            #expect(color[o ..< o + 2].allSatisfy { $0 == Screen.black })
            #expect((2 ..< 28).allSatisfy { color[o + $0] == ($0 & 2 != 0 ? Screen.loresColours[9] : Screen.loresGapColours[9]) })
            #expect(color[o + 28 ..< o + 40].allSatisfy { $0 == Screen.black })
        }
        #expect(color[4 * 560 + 2 ..< 4 * 560 + 26].allSatisfy { $0 == Screen.white })
        // Mono: the same dots in green – orange's lines, white solid, black around
        let mono = m.screenPixels(style: .monochrome)
        #expect((0 ..< 28).allSatisfy { mono[$0] == ($0 & 2 != 0 ? Screen.green : Screen.black) })
        #expect(mono[28 ..< 40].allSatisfy { $0 == Screen.black })
        #expect(mono[4 * 560 ..< 4 * 560 + 28].allSatisfy { $0 == Screen.green })
    }

    @Test func rgbCardModes() {
        let m = iie()
        for s: UInt16 in [0xC050, 0xC052, 0xC057] { _ = m.cpu.read(s) }
        /// Clocks the RGB card's flags in (AN3 off, on, with 80COL off for a 1), then double hi-res.
        func rgbMode(_ flags: [Bool]) {
            for f in flags {
                set(m, f ? 0xC00C : 0xC00D)
                _ = m.cpu.read(0xC05E); _ = m.cpu.read(0xC05F)
            }
            set(m, 0xC00D)
            _ = m.cpu.read(0xC05E)
        }
        set(m, 0xC005); m.cpu.write(0x2000, 0x01)          // aux: dot 0, black and white
        set(m, 0xC004); m.cpu.write(0x2000, 0xFF)          // main: dots 7-13, colour
        rgbMode([true, true])
        #expect(m.displayMode.rgb == .monochrome)
        var pixels = m.screenPixels(style: .filled)
        #expect(pixels[0] == Screen.white && pixels[1 ..< 7].allSatisfy { $0 == Screen.black })
        #expect(pixels[7 ..< 14].allSatisfy { $0 == Screen.white })
        rgbMode([true, false])
        #expect(m.displayMode.rgb == .mixed)
        pixels = m.screenPixels(style: .filled)
        #expect(pixels[0] == Screen.white && pixels[1 ..< 7].allSatisfy { $0 == Screen.black })
        #expect(pixels[7] == Screen.black)                  // pixel 1 begun in the black and white byte
        #expect(pixels[8 ..< 12].allSatisfy { $0 == Screen.loresColours[15] })
        #expect(m.screenPixels(style: .color)[0 ..< 14] != pixels[0 ..< 14])
        rgbMode([false, false])
        #expect(m.displayMode.rgb == .color)
        pixels = m.screenPixels(style: .filled)
        #expect(pixels[0 ..< 4].allSatisfy { $0 == pixels[0] } && pixels[0] != Screen.white)
        rgbMode([true, true])
        m.reset()
        #expect(m.displayMode.rgb == .color)
    }
}
