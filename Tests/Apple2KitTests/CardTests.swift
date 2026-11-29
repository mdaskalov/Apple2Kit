import Foundation
import Testing
@testable import Apple2Kit

/// The cards (`PeripheralCard`): every one the machine has in `cards`,
/// plugged into its slot or not (`plug`), the slot then empty; kept so in
/// copies, states and (`Apple2`) across a model switch.  The machines have
/// a made-up ROM (NOPs): nothing runs, but the language card can come out.
@MainActor
struct CardTests {
    static func machine(_ model: Apple2Machine.Model = .apple2Plus) -> Apple2Machine {
        Apple2Machine(model: model, rom: [UInt8](repeating: 0xEA, count: model.romSize),
                      diskROM: (0 ..< 256).map { UInt8($0 ^ 0xA5) })
    }

    @Test func theMachinesCards() {
        let m = Self.machine()
        #expect(m.cards.map(\.slot) == [0, 4, 6, 7])
        #expect(m.cards.map(\.name) == ["Language Card", "Mouse Card", "Disk II", "Hard Disk Controller"])
        #expect(m.cards.map(\.isPlugged) == [true, false, true, false])
        #expect(m.cards.map(\.id) == ["LanguageCard", "MouseCard", "DiskII", "HardDiskCard"])
        #expect(m.slots[0] === m.languageCard && m.slots[6] === m.disk && m.slots[4] == nil && m.slots[7] == nil)
        m.plug(m.mouse, true)
        #expect(m.mouseEnabled && m.slots[4] === m.mouse && m.cpu.read(0xC40C) == 0x20)
        #expect(m.cpu.traps[Int(MouseCard.Call.readMouse.entry)])
        m.mouseEnabled = false
        #expect(!m.mouse.isPlugged && m.slots[4] == nil && m.cpu.read(0xC40C) == 0)
        #expect(!m.cpu.traps[Int(MouseCard.Call.readMouse.entry)])
    }

    /// Out, the ][+ is a 48K machine: the ROM at $D000-$FFFF, written to
    /// nothing, $C080-$C08F nothing.
    @Test func theLanguageCardComesOut() {
        let m = Self.machine()
        _ = m.cpu.read(0xC083)
        _ = m.cpu.read(0xC083)                      // read and write RAM, bank 2
        m.cpu.write(0xD000, 0x42)
        #expect(m.cpu.read(0xD000) == 0x42 && m.readsLanguageCardRAM)
        #expect(m.canUnplug(m.languageCard))
        m.languageCardEnabled = false
        #expect(m.slots[0] == nil && !m.readsLanguageCardRAM)
        #expect(m.cpu.read(0xD000) == 0xEA)         // the ROM
        _ = m.cpu.read(0xC083)
        _ = m.cpu.read(0xC083)
        m.cpu.write(0xD000, 0x42)
        #expect(m.cpu.read(0xD000) == 0xEA && !m.readsLanguageCardRAM)
        m.reset()                                   // RESET leaves it out
        #expect(m.cpu.read(0xD000) == 0xEA && m.slots[0] == nil)
        m.languageCardEnabled = true
        _ = m.cpu.read(0xC083)
        #expect(m.cpu.read(0xD000) == 0)            // in again, its RAM cleared
    }

    @Test func theIIesLanguageCardStays() {
        let m = Self.machine(.apple2e)
        #expect(!m.canUnplug(m.languageCard))
        m.languageCardEnabled = false
        #expect(m.languageCardEnabled && m.slots[0] === m.languageCard)
        let host = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        #expect(!host.canUnplug(host.languageCard))  // its RAM is in the ROM's place
    }

    /// Out, slot 6 is empty – no boot ROM, switches 0 – and the disk stays in.
    @Test func theDiskIIComesOut() throws {
        let m = Self.machine()
        m.disk.insert(DiskImage.blank(), drive: 0)
        #expect(m.cpu.read(0xC601) == 0x01 ^ 0xA5)
        _ = m.cpu.read(0xC0E9)                      // the motor on
        #expect(m.disk.motorOn(at: m.cpu.cycles))
        m.diskIIEnabled = false
        #expect(m.cpu.read(0xC601) == 0 && m.slots[6] == nil)
        #expect(m.cpu.read(0xC0EC) == 0 && !m.disk.motorOn(at: m.cpu.cycles))
        #expect(m.disk.drives[0].image != nil)
        m.diskIIEnabled = true
        #expect(m.cpu.read(0xC601) == 0x01 ^ 0xA5)
    }

    private final class Card: PeripheralCard {
        override var name: String { "Test Card" }
        override var romPage: [UInt8]? { [UInt8](repeating: 0x33, count: 256) }
        override func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 { 0x77 }
    }

    /// A host's card is one of `cards` once in, and comes out and back as the others do.
    @Test func aHostsCard() {
        let m = Self.machine()
        let card = Card()
        m.insert(card, slot: 2)
        #expect(card.slot == 2 && card.isPlugged && m.cards.map(\.slot) == [0, 2, 4, 6, 7])
        #expect(m.cpu.read(0xC200) == 0x33 && m.cpu.read(0xC0A0) == 0x77)
        m.plug(card, false)
        #expect(m.cpu.read(0xC200) == 0 && m.cpu.read(0xC0A0) == 0 && m.cards.contains { $0 === card })
        m.plug(card, true)
        #expect(m.cpu.read(0xC200) == 0x33)
        m.insert(nil, slot: 2)
        #expect(!card.isPlugged && m.cards.count == 4 && m.cpu.read(0xC200) == 0)
    }

    @Test func copiesAndStatesKeepThem() throws {
        let m = Self.machine()
        m.languageCardEnabled = false
        m.diskIIEnabled = false
        m.mouseEnabled = true
        m.hardDiskEnabled = true
        let c = m.copy()
        #expect(c.cards.map(\.isPlugged) == [false, true, false, true])
        #expect(c.cpu.read(0xD000) == 0xEA && c.slots[4] === c.mouse && c.slots[4] !== m.mouse)
        let other = Self.machine()
        try other.restore(m.state)
        #expect(other.cards.map(\.isPlugged) == [false, true, false, true])
        #expect(other.slots[0] == nil && other.slots[6] == nil && other.cpu.read(0xC707) == 0x3C)
    }

    /// `Apple2`: the cards for a menu, plugged as chosen, kept across a model switch.
    @Test func pluggedAsChosen() {
        let apple = Apple2(roms: .none)
        #expect(apple.cards.map(\.id) == ["LanguageCard", "MouseCard", "DiskII", "HardDiskCard"])
        #expect(apple.cards.map(\.removable) == [false, true, true, true])   // no ROM: the language card stays
        apple.plug("MouseCard", true)
        apple.diskII = false
        #expect(apple.mouse && apple.machine.mouseEnabled && !apple.machine.diskIIEnabled)
        #expect(apple.cards.map(\.plugged) == [true, true, false, false])
        apple.model = .apple2e
        #expect(apple.machine.model == .apple2e && apple.machine.mouseEnabled && !apple.machine.diskIIEnabled)
        #expect(apple.pluggedCards == ["MouseCard": true, "DiskII": false])
    }
}
