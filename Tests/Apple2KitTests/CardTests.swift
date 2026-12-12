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
        #expect(m.cards.map(\.slot) == [0, 4, 4, 4, 4, 6, 7])
        #expect(m.cards.map(\.name) == ["Language Card", "Mouse Card", "Mockingboard", "Mockingboard", "Phasor",
                                        "Disk II", "Hard Disk Controller"])
        #expect(m.cards.map(\.isPlugged) == [true, false, false, false, false, true, false])
        #expect(m.cards.map { m.kind(of: $0) } == [nil, .mouse, .mockingboard, .mockingboard, .phasor,
                                                   .diskII, .hardDisk])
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
        #expect(host.canUnplug(host.languageCard))   // RAM in the ROM's place, the card over it
    }

    /// Without its extended 80-column card the //e has 64K: aux memory (and
    /// the language card's aux banks) reads `noAuxByte`, its writes go
    /// nowhere, main memory as it was; in again, cleared.  Kept in copies
    /// and states; the ][+ has no aux slot.
    @Test func theIIesAuxCardComesOut() throws {
        let m = Self.machine(.apple2e)
        #expect(m.auxCardEnabled)
        m.cpu.write(0x0800, 0x11)                   // main
        m.cpu.write(0xC005, 0)                      // RAMWRT: aux
        m.cpu.write(0x0800, 0x22)
        m.cpu.write(0xC003, 0)                      // RAMRD: aux
        #expect(m.cpu.read(0x0800) == 0x22)
        m.auxCardEnabled = false
        #expect(!m.auxCardEnabled && m.cpu.read(0x0800) == Apple2Machine.noAuxByte)
        m.cpu.write(0x0800, 0x33)                   // reading and writing aux: nowhere
        #expect(m.cpu.read(0x0800) == Apple2Machine.noAuxByte)
        m.cpu.write(0xC002, 0)                      // RAMRD: main
        #expect(m.cpu.read(0x0800) == 0x11)
        m.cpu.write(0x0800, 0x44)                   // writing aux, reading main
        #expect(m.cpu.read(0x0800) == 0x11 && m.ram(aux: true)[0x0800] == Apple2Machine.noAuxByte)
        m.cpu.write(0xC004, 0)                      // RAMWRT: main
        m.cpu.write(0xC009, 0)                      // ALTZP: the zero page and stack, aux
        m.cpu.write(0x0080, 0x55)
        #expect(m.cpu.read(0x0080) == Apple2Machine.noAuxByte)
        _ = m.cpu.read(0xC08B)
        _ = m.cpu.read(0xC08B)                      // the language card's RAM, read and write: aux
        m.cpu.write(0xD000, 0x66)
        #expect(m.cpu.read(0xD000) == Apple2Machine.noAuxByte)
        m.cpu.write(0xC008, 0)                      // ALTZP off: main's language card RAM
        m.cpu.write(0xD000, 0x77)
        #expect(m.cpu.read(0xD000) == 0x77 && m.cpu.read(0x0080) == 0)

        let copy = m.copy()
        #expect(!copy.auxCardEnabled)
        let restored = Self.machine(.apple2e)
        try restored.restore(m.state)
        #expect(!restored.auxCardEnabled && restored.cpu.read(0xD000) == 0x77)
        restored.cpu.write(0xC009, 0)
        #expect(restored.cpu.read(0xD000) == Apple2Machine.noAuxByte)

        m.cpu.write(0xC003, 0)
        m.auxCardEnabled = true                     // in again, cleared
        #expect(m.cpu.read(0x0800) == 0)
        m.cpu.write(0xC005, 0)
        m.cpu.write(0x0800, 0x88)
        #expect(m.cpu.read(0x0800) == 0x88 && m.ram()[0x0800] == 0x11)
        m.auxCardEnabled = false
        m.powerOn()                                 // stays out
        #expect(!m.auxCardEnabled && m.ram(aux: true).allSatisfy { $0 == Apple2Machine.noAuxByte })

        let plus = Self.machine()
        plus.auxCardEnabled = true
        #expect(!plus.auxCardEnabled)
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
        #expect(card.slot == 2 && card.isPlugged && m.cards.map(\.slot) == [0, 2, 4, 4, 4, 4, 6, 7])
        #expect(m.cpu.read(0xC200) == 0x33 && m.cpu.read(0xC0A0) == 0x77)
        m.plug(card, false)
        #expect(m.cpu.read(0xC200) == 0 && m.cpu.read(0xC0A0) == 0 && m.cards.contains { $0 === card })
        m.plug(card, true)
        #expect(m.cpu.read(0xC200) == 0x33)
        m.insert(nil, slot: 2)
        #expect(!card.isPlugged && m.cards.count == 7 && m.cpu.read(0xC200) == 0)
    }

    /// A host's card takes its slot: the machine's card there comes out, and none goes in.
    @Test func aHostsCardTakesItsSlot() {
        let m = Self.machine()
        m.mouseEnabled = true
        m.insert(Card(), slot: 4)
        #expect(!m.mouseEnabled && m.cpu.read(0xC400) == 0x33)
        #expect(!m.canPut(.mouse, inSlot: 4) && !m.put(.mockingboard, inSlot: 4) && m.slotKinds[4] == nil)
        m.insert(nil, slot: 4)
        #expect(m.put(.mouse, inSlot: 4) && m.mouseEnabled)
    }

    @Test func copiesAndStatesKeepThem() throws {
        let m = Self.machine()
        m.languageCardEnabled = false
        m.diskIIEnabled = false
        m.mouseEnabled = true
        m.hardDiskEnabled = true
        let c = m.copy()
        #expect(c.cards.map(\.isPlugged) == [false, true, false, false, false, false, true])
        #expect(c.cpu.read(0xD000) == 0xEA && c.slots[4] === c.mouse && c.slots[4] !== m.mouse)
        let other = Self.machine()
        try other.restore(m.state)
        #expect(other.cards.map(\.isPlugged) == [false, true, false, false, false, false, true])
        #expect(other.slots[0] == nil && other.slots[6] == nil && other.cpu.read(0xC707) == 0x3C)
    }

    /// The slots the cards go in (`CardKind.slots`), how many of each, and
    /// one of a kind the machine has one of moving.
    @Test func cardsGoWhereTheyCan() {
        let m = Self.machine()
        #expect(m.slotKinds == [nil, nil, nil, nil, nil, nil, .diskII, nil])
        #expect(m.canPut(.mouse, inSlot: 4) && !m.canPut(.mouse, inSlot: 2))
        #expect(m.canPut(.hardDisk, inSlot: 7) && !m.canPut(.hardDisk, inSlot: 6))
        #expect(!m.canPut(.thunderClock, inSlot: 5))         // no clock ROM
        #expect(m.put(.mockingboard, inSlot: 1) && m.put(.mockingboard, inSlot: 3))
        #expect(m.canPut(.mockingboard, inSlot: 2) && m.canPut(.mockingboard, inSlot: 1))   // both in
        #expect(m.put(.mockingboard, inSlot: 1) && m.mockingboards.filter(\.isPlugged).count == 2)
        #expect(m.put(.mockingboard, inSlot: 2))             // the one in slot 1 moves
        #expect(m.slotKinds == [nil, nil, .mockingboard, .mockingboard, nil, nil, .diskII, nil])
        #expect(m.put(.mockingboard, inSlot: 1))             // the one in slot 2 moves back
        #expect(m.put(.diskII, inSlot: 1))                   // moves, the Mockingboard there out
        #expect(m.slotKinds == [nil, .diskII, nil, .mockingboard, nil, nil, nil, nil] && m.disk.slot == 1)
        #expect(m.put(nil, inSlot: 3) && !m.mockingboardEnabled && m.put(nil, inSlot: 5))
        #expect(m.canPut(.mockingboard, inSlot: 2))
    }

    /// The Disk II in slot 5: its boot ROM at $C500, its switches $C0D0-$C0DF
    /// (and none at $C0E0); copies and states keep it there.
    @Test func theDiskIIMoves() throws {
        let m = Self.machine()
        m.disk.insert(DiskImage.blank(), drive: 0)
        #expect(m.put(.diskII, inSlot: 5))
        #expect(m.slots[6] == nil && m.cpu.read(0xC501) == 0x01 ^ 0xA5 && m.cpu.read(0xC601) == 0)
        _ = m.cpu.read(0xC0E9)
        #expect(!m.disk.motorOn(at: m.cpu.cycles))
        _ = m.cpu.read(0xC0D9)
        #expect(m.disk.motorOn(at: m.cpu.cycles))
        #expect(m.copy().slots[5] is DiskII)
        let other = Self.machine()
        try other.restore(m.state)
        #expect(other.slotKinds[5] == .diskII && other.slots[6] == nil && other.disk.motorOn(at: other.cpu.cycles))
    }

    /// The switches put a card in its usual slot; a Mockingboard in the way moves on.
    @Test func theSwitchesUseTheUsualSlots() {
        let m = Self.machine()
        m.mockingboardEnabled = true
        #expect(m.slotKinds[4] == .mockingboard)
        m.mouseEnabled = true
        #expect(m.slotKinds[4] == .mouse && m.slotKinds[5] == .mockingboard)
        m.diskIIEnabled = false
        #expect(m.put(.diskII, inSlot: 2))
        m.diskIIEnabled = true                              // in already: stays
        #expect(m.slotKinds[2] == .diskII)
        m.mockingboardEnabled = false                       // off: all of them
        #expect(m.put(.mockingboard, inSlot: 1) && m.put(.mockingboard, inSlot: 3))
        m.mockingboardEnabled = false
        #expect(!m.slotKinds.contains(.mockingboard))
    }

    /// `Apple2`: the slots for a menu, the cards put as chosen, kept across a model switch.
    @Test func putAsChosen() {
        let apple = Apple2(roms: .none)
        #expect(apple.cardSlots == [6: .diskII] && apple.languageCardRemovable)    // the ][+'s: comes out
        #expect(apple.slots.map(\.slot) == Array(1 ... 7))
        #expect(apple.slots[3].choices == [.diskII, .mouse, .mockingboard, .phasor])          // slot 4
        #expect(apple.slots[6].choices == [.diskII, .hardDisk, .mockingboard, .phasor])       // slot 7
        apple.put(.mouse, inSlot: 4)
        apple.put(.diskII, inSlot: 5)
        apple.put(.mockingboard, inSlot: 2)
        apple.put(.mockingboard, inSlot: 7)
        #expect(apple.mouse && apple.machine.mouseEnabled && apple.machine.disk.slot == 5)
        #expect(apple.cardSlots == [2: .mockingboard, 4: .mouse, 5: .diskII, 7: .mockingboard])
        #expect(apple.slots[0].choices.contains(.mockingboard) && apple.slots[1].choices.contains(.mockingboard))
        apple.model = .apple2e
        #expect(apple.machine.model == .apple2e && apple.machine.mouseEnabled && apple.machine.slotKinds[5] == .diskII)
        #expect(apple.cardSlots == [2: .mockingboard, 4: .mouse, 5: .diskII, 7: .mockingboard])
        apple.cardSlots = [6: .diskII, 4: .mockingboard, 3: .mouse]                    // the mouse can't: out
        #expect(apple.cardSlots == [4: .mockingboard, 6: .diskII] && !apple.mouse)
        apple.mouse = true                                                            // the switch: moves it on
        #expect(apple.cardSlots == [4: .mouse, 5: .mockingboard, 6: .diskII])
    }
}
