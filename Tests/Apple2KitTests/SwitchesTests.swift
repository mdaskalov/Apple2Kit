import Testing
@testable import Apple2Kit

/// The soft switches as a debugger's view shows them (`Apple2Machine.switches`)
/// and throws them (`throwSwitch`).
@Suite struct SwitchesTests {
    @Test func displaySwitchesAndAnnunciators() {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        #expect(m.switches.video.text && !m.switches.video.page2)
        #expect(m.switches.annunciators == [false, false, false, true])
        for a: UInt16 in [0xC050, 0xC055, 0xC057, 0xC059, 0xC05D, 0xC05E] { m.throwSwitch(a) }
        let s = m.switches
        #expect(!s.video.text && s.video.page2 && s.video.hires && s.video.dhires)
        #expect(s.annunciators == [true, false, true, false])
        _ = m.cpu.read(0xC05C)                              // a program's BIT
        #expect(m.switches.annunciators[2] == false)
        let restored = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        try? restored.restore(m.state)
        #expect(restored.switches == m.switches)
    }

    @Test func iieMemorySwitchesAreWritten() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        m.throwSwitch(0xC001)
        m.throwSwitch(0xC00D)
        #expect(m.switches.store80 && m.switches.video.col80)
        m.throwSwitch(0xC000)
        #expect(!m.switches.store80)
    }

    @Test func languageCardWriteNeedsTwoReads() {
        let m = Apple2Machine(model: .apple2Plus, rom: [UInt8](repeating: 0, count: 0x3000), diskROM: nil)
        m.throwSwitch(Switches.languageCardAddress(bank2: false, readsRAM: false, writesRAM: false))
        #expect(!m.switches.languageCardBank2 && !m.switches.languageCardReadsRAM && !m.switches.languageCardWritesRAM)
        m.throwSwitch(Switches.languageCardAddress(bank2: true, readsRAM: true, writesRAM: true))
        #expect(m.switches.languageCardBank2 && m.switches.languageCardReadsRAM && m.switches.languageCardWritesRAM)
    }
}
