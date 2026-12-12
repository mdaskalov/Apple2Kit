import Foundation
import Testing
@testable import Apple2Kit

/// The Mockingboards (`MockingboardCard`): the switch's slot (4, 5 or 2 as
/// the others leave them), the VIAs at $Cn00/$Cn80 and their timers and
/// IRQ, the sound chips driven through the ports, and their sound
/// (`PSGRenderer`, `MockingboardStream`); two cards, their four chips.
@MainActor
struct MockingboardTests {
    /// A ][+ with a made-up ROM (NOPs) and ThunderClock ROM.
    static func machine() -> Apple2Machine {
        Apple2Machine(model: .apple2Plus, rom: [UInt8](repeating: 0xEA, count: 0x3000),
                      diskROM: [UInt8](repeating: 0, count: 256), clockROM: [UInt8](repeating: 0, count: 0x800))
    }

    @Test func theSwitchPutsItInTheFirstFreeOf4_5_2() {
        let m = Self.machine()
        #expect(m.mockingboard.slot == 4 && !m.mockingboardEnabled && m.cards.contains { $0 === m.mockingboard })
        m.mockingboardEnabled = true
        #expect(m.slots[4] === m.mockingboard)
        m.mouseEnabled = true                       // in the way: it moves on
        #expect(m.mockingboard.slot == 5 && m.slots[4] === m.mouse && m.slots[5] === m.mockingboard)
        m.thunderClockEnabled = true
        #expect(m.mockingboard.slot == 2 && m.slots[5] === m.thunderClock && m.slots[2] === m.mockingboard)
        m.mouseEnabled = false                      // it stays where it is
        #expect(m.mockingboard.slot == 2 && m.slots[4] == nil)
        m.mockingboardEnabled = false
        m.mockingboardEnabled = true
        #expect(m.mockingboard.slot == 4 && m.slots[4] === m.mockingboard)
    }

    /// With a host's card in 2 and the mouse and the clock in, there's no room: it stays out.
    @Test func noRoomLeavesItOut() {
        let m = Self.machine()
        m.mouseEnabled = true
        m.thunderClockEnabled = true
        m.insert(PeripheralCard(), slot: 2)
        m.mockingboardEnabled = true
        #expect(!m.mockingboardEnabled && !m.slots.contains { $0 === m.mockingboard })
    }

    @Test func itsVIAsAreAtCn00AndCn80() {
        let m = Self.machine()
        #expect(m.cpu.read(0xC40E) == 0)            // out: nothing there
        m.mockingboardEnabled = true
        #expect(m.cpu.read(0xC40E) == 0x80)         // IER, none enabled
        m.cpu.write(0xC403, 0xFF)                   // DDRA, VIA 1
        m.cpu.write(0xC483, 0x0F)                   // DDRA, VIA 2
        #expect(m.cpu.read(0xC403) == 0xFF && m.cpu.read(0xC483) == 0x0F)
        #expect(m.cpu.read(0xC473) == 0xFF && m.cpu.read(0xC4F3) == 0x0F)   // repeated every 16 bytes
        m.cpu.write(0xC40E, 0xC0)                   // IER: timer 1 on
        #expect(m.cpu.read(0xC40E) == 0xC0 && m.cpu.read(0xC48E) == 0x80)
        m.cpu.write(0xC40E, 0x40)                   // off again
        #expect(m.cpu.read(0xC40E) == 0x80)
        m.reset()
        #expect(m.cpu.read(0xC403) == 0)
    }

    /// Timer 1 counts down a cycle at a time from the cycle after its high byte is written.
    @Test func timer1CountsTheCycles() {
        let m = Self.machine()
        m.mockingboardEnabled = true
        m.cpu.cycles = 1000
        m.cpu.write(0xC404, 0x10)
        m.cpu.write(0xC405, 0x00)                   // latch $0010, written at 1003: 16 at 1004
        m.cpu.cycles = 1008                         // read at 1011
        #expect(m.cpu.read(0xC404) == 9 && m.cpu.read(0xC405) == 0)
        m.cpu.cycles = 1004 + 16 - 3                // 0 at 1020
        #expect(m.cpu.read(0xC404) == 0 && m.cpu.read(0xC40D) & 0x40 == 0)
        m.cpu.cycles += 1                           // -1: timed out
        #expect(m.cpu.read(0xC40D) == 0x40)         // flagged, no IRQ (not enabled)
        #expect(m.cpu.read(0xC405) == 0xFF && m.cpu.read(0xC404) == 0xFF)
        #expect(m.cpu.read(0xC40D) == 0)            // reading T1C-L cleared it
        m.cpu.cycles += 1                           // reloaded
        #expect(m.cpu.read(0xC404) == 0x10)
        m.cpu.cycles += 18                          // one-shot: no flag the second time
        #expect(m.cpu.read(0xC404) == 0x10 && m.cpu.read(0xC40D) == 0)
    }

    /// Free-running, enabled: the IRQ line every latch + 2 cycles; the CPU takes it.
    @Test func timer1Interrupts() throws {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)     // RAM at $D000-$FFFF
        m.mockingboardEnabled = true
        // $0300: CLI, JMP $0301; the handler at $0310: LDA $C404 (clears the flag), INC $00, RTI
        m.writeMain([0x58, 0x4C, 0x01, 0x03], at: 0x300)
        m.writeMain([0xAD, 0x04, 0xC4, 0xE6, 0x00, 0x40], at: 0x310)
        m.cpu.write(0xFFFE, 0x10)
        m.cpu.write(0xFFFF, 0x03)
        m.cpu.write(0xC40B, 0x40)                   // ACR: free-running
        m.cpu.write(0xC404, 0xFE)
        m.cpu.write(0xC405, 0x03)                   // latch $03FE: every 1024 cycles
        m.cpu.write(0xC40E, 0xC0)
        m.cpu.pc = 0x300
        try m.run(cycles: 1024 * 100)
        #expect((99 ... 100).contains(m.cpu.mem[0]))
        #expect(!m.mockingboard.irq)
    }

    /// The sound chip: its register latched (BDIR BC1 = 11), written (10),
    /// read (01) through port A, inactive (00) between; /RESET low clears it.
    @Test func itsSoundChipsThroughThePorts() {
        let m = Self.machine()
        m.mockingboardEnabled = true
        m.mockingboard.writes = []
        m.cpu.cycles = 5000
        let (orb, ora) = (UInt16(0xC480), UInt16(0xC481))    // the second chip
        m.cpu.write(0xC482, 0x07)                   // DDRB: the pins
        m.cpu.write(0xC483, 0xFF)                   // DDRA: out
        func set(_ register: UInt8, _ value: UInt8) {
            m.cpu.write(ora, register)
            m.cpu.write(orb, 0x07)                  // latch
            m.cpu.write(orb, 0x04)
            m.cpu.write(ora, value)
            m.cpu.write(orb, 0x06)                  // write
            m.cpu.write(orb, 0x04)
        }
        set(8, 0xFF)                                // amplitude A: 5 bits kept
        set(0, 0x55)
        #expect(m.mockingboard.psgs[1].registers[8] == 0x1F && m.mockingboard.psgs[1].registers[0] == 0x55)
        #expect(m.mockingboard.psgs[0].registers[8] == 0)
        #expect(m.takePSGWrites() == [PSGWrite(cycle: 5003, chip: 1, register: 8, value: 0x1F),
                                      PSGWrite(cycle: 5003, chip: 1, register: 0, value: 0x55)])
        m.cpu.write(0xC483, 0x00)                   // DDRA: in
        m.cpu.write(orb, 0x05)                      // read register 0
        #expect(m.cpu.read(ora) == 0x55)
        m.cpu.write(orb, 0x04)
        #expect(m.cpu.read(ora) == 0xFF)            // inputs float high
        m.cpu.write(orb, 0x00)                      // /RESET
        #expect(m.mockingboard.psgs[1].registers == [UInt8](repeating: 0, count: 16))
        #expect(m.takePSGWrites().count == PSG.soundRegisters)
    }

    /// Tone A at period $100: 1,020,484 / (16 × 256) ≈ 249 Hz on the left, the right silent.
    @Test func aToneAtItsPitch() {
        var stream = MockingboardStream()
        let second = UInt64(Apple2Machine.clock)
        let writes = [(0, 0x00), (1, 0x01), (7, 0x3E), (8, 0x0F)].map {
            PSGWrite(cycle: second, chip: 0, register: UInt8($0.0), value: UInt8($0.1))
        }
        #expect(stream.samples(writes, upTo: second, lead: 0).isEmpty)  // starts there
        let samples = stream.samples([], upTo: second * 2, lead: 0)
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let right = stride(from: 1, to: samples.count, by: 2).map { samples[$0] }
        #expect(abs(left.count - MockingboardStream.sampleRate) <= 1)
        let rises = zip(left, left.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        #expect((247 ... 251).contains(rises))
        #expect(right.allSatisfy { $0 == 0 })
        #expect(left.map(abs).max()! > 0.1 && stream.isPlaying)
        // silent and nothing written for a quarter of a second: it rests
        _ = stream.samples([PSGWrite(cycle: second * 2, chip: 0, register: 8, value: 0)], upTo: second * 3)
        #expect(!stream.isPlaying)
    }

    /// A card plugged in minutes into a run writes its chips' silence at
    /// cycle 0: the resting stream starts no more than `reach` back, not at 0.
    @Test func staleWritesStartNearby() {
        var stream = MockingboardStream()
        let now = UInt64(Apple2Machine.clock * 600)
        let writes = (0 ..< PSG.soundRegisters).map { PSGWrite(cycle: 0, chip: 0, register: UInt8($0), value: 0) }
        let samples = stream.samples(writes, upTo: now, lead: 0)
        let most = Int(MockingboardStream.reach / Apple2Machine.clock * Double(MockingboardStream.sampleRate)) + 1
        #expect(samples.count / 2 <= most)
    }

    /// The envelope's shapes: \___ (0), /‾‾ (13) after one cycle; \/\/ (10) goes on.
    @Test func envelopeShapes() {
        func level(shape: UInt8, after ticks: Int) -> Float {
            var chip = PSGRenderer()
            for (r, v) in [(7, 0x3F), (8, 0x10), (11, 1), (12, 0), (13, shape)] { chip.write(r, UInt8(v)) }
            var last: Float = 0
            for _ in 0 ..< ticks { last = chip.tick() }
            return last
        }
        // a step every 2 ticks (period 1): 16 steps in 32 ticks
        #expect(level(shape: 0, after: 1) > 0.8 && level(shape: 0, after: 40) == 0)
        #expect(level(shape: 13, after: 1) < 0.05 && level(shape: 13, after: 40) == 1)
        #expect(level(shape: 10, after: 40) > 0 && level(shape: 10, after: 40) < 1)
    }

    @Test func copiesAndStatesKeepIt() throws {
        let m = Self.machine()
        m.mouseEnabled = true
        m.mockingboardEnabled = true
        m.cpu.write(0xC503, 0xAB)                   // slot 5
        m.mockingboard.psgs[0].registers[3] = 7
        let c = m.copy()
        #expect(c.mockingboard !== m.mockingboard && c.slots[5] === c.mockingboard && c.cpu.read(0xC503) == 0xAB)
        let other = Self.machine()
        try other.restore(PropertyListDecoder().decode(Apple2Machine.State.self, from: PropertyListEncoder().encode(m.state)))
        #expect(other.mockingboardEnabled && other.mockingboard.slot == 5 && other.cpu.read(0xC503) == 0xAB)
        #expect(other.mockingboard.psgs[0].registers[3] == 7)
    }

    /// Two cards, in 4 and 5: both interrupt, and their writes come in
    /// cycle order, the second card's chips as 2 and 3.
    @Test func twoCards() throws {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)     // RAM at $D000-$FFFF
        #expect(m.put(.mockingboard, inSlot: 4) && m.put(.mockingboard, inSlot: 5))
        #expect(m.slots[4] === m.mockingboards[0] && m.slots[5] === m.mockingboards[1])
        m.recordsPSGWrites = true
        func set(_ base: UInt16, _ register: UInt8, _ value: UInt8) {
            for (a, v) in [(base + 1, register), (base, 0x07), (base, 0x04), (base + 1, value), (base, 0x06), (base, 0x04)] {
                m.cpu.write(a, v)
                m.cpu.cycles += 4
            }
        }
        for base: UInt16 in [0xC400, 0xC480, 0xC500, 0xC580] {
            m.cpu.write(base + 2, 0x07)
            m.cpu.write(base + 3, 0xFF)
        }
        m.cpu.cycles = 100
        set(0xC580, 8, 1)                           // card 2, chip 2: 3
        set(0xC400, 8, 2)                           // card 1, chip 1: 0
        set(0xC500, 8, 3)                           // card 2, chip 1: 2
        #expect(m.hasPSGWrites)
        let writes = m.takePSGWrites()
        #expect(writes.map(\.chip) == [3, 0, 2] && writes.map(\.value) == [1, 2, 3])
        #expect(writes.map(\.cycle) == writes.map(\.cycle).sorted() && !m.hasPSGWrites)
        // timer 1 of each card's first VIA, free-running and enabled: both handled
        // $0300: CLI, JMP $0301; at $0310: LDA $C404, LDA $C504 (clearing both flags), INC $00, RTI
        m.writeMain([0x58, 0x4C, 0x01, 0x03], at: 0x300)
        m.writeMain([0xAD, 0x04, 0xC4, 0xAD, 0x04, 0xC5, 0xE6, 0x00, 0x40], at: 0x310)
        m.cpu.write(0xFFFE, 0x10)
        m.cpu.write(0xFFFF, 0x03)
        for base: UInt16 in [0xC400, 0xC500] {
            m.cpu.write(base + 0xB, 0x40)
            m.cpu.write(base + 4, 0xFE)
            m.cpu.write(base + 5, base == 0xC400 ? 0x03 : 0x07)    // every 1024 and 2048 cycles
            m.cpu.write(base + 0xE, 0xC0)
        }
        m.cpu.pc = 0x300
        m.cpu.mem[0] = 0
        try m.run(cycles: 1024 * 100)
        // 100 of the first's, 50 of the second's, some at once (a line held unserved: hundreds)
        #expect((99 ... 150).contains(m.cpu.mem[0]))
        m.put(nil, inSlot: 4)                       // the second card alone: still served
        m.cpu.mem[0] = 0
        try m.run(cycles: 2048 * 50)
        #expect((49 ... 51).contains(m.cpu.mem[0]))
    }

    /// The second card's chips: left (2) and right (3), with the first's.
    @Test func theSecondCardsSound() {
        func levels(_ chip: UInt8) -> (left: Float, right: Float) {
            var stream = MockingboardStream()
            let writes = [(0, 0x40), (7, 0x3E), (8, 0x0F)].map {
                PSGWrite(cycle: 0, chip: chip, register: UInt8($0.0), value: UInt8($0.1))
            }
            let samples = stream.samples(writes, upTo: UInt64(Apple2Machine.clock / 10), lead: 0)
            let left = stride(from: 0, to: samples.count, by: 2).map { abs(samples[$0]) }.max()!
            let right = stride(from: 1, to: samples.count, by: 2).map { abs(samples[$0]) }.max()!
            return (left, right)
        }
        #expect(levels(2).left > 0.1 && levels(2).right == 0)
        #expect(levels(3).left == 0 && levels(3).right > 0.1)
        #expect(abs(levels(2).left - levels(0).left) < 0.01)
    }

    @Test func statesKeepBoth() throws {
        let m = Self.machine()
        #expect(m.put(.mockingboard, inSlot: 2) && m.put(.mockingboard, inSlot: 7))
        m.cpu.write(0xC703, 0xAB)
        let other = Self.machine()
        try other.restore(PropertyListDecoder().decode(Apple2Machine.State.self, from: PropertyListEncoder().encode(m.state)))
        #expect(other.slotKinds == [nil, nil, .mockingboard, nil, nil, nil, .diskII, .mockingboard])
        #expect(other.cpu.read(0xC703) == 0xAB && other.slots[7] === other.mockingboards[1])
        let c = m.copy()
        #expect(c.slots[2] === c.mockingboards[0] && c.mockingboards[1] !== m.mockingboards[1] && c.cpu.read(0xC703) == 0xAB)
    }

    @Test func apple2HasThemInItsMenu() {
        let apple = Apple2(roms: .none)
        apple.mockingboard = true
        apple.mouse = true
        #expect(apple.cardSlots == [4: .mouse, 5: .mockingboard, 6: .diskII])
        #expect(apple.machine.slots[5] === apple.machine.mockingboard)
        apple.put(.mockingboard, inSlot: 2)
        #expect(apple.cardSlots[2] == .mockingboard && apple.slots[0].choices.contains(.mockingboard))
        apple.put(.mockingboard, inSlot: 1)                 // both in: the one in slot 2 moves
        #expect(apple.cardSlots == [1: .mockingboard, 4: .mouse, 5: .mockingboard, 6: .diskII])
        apple.mockingboard = false
        #expect(apple.cardSlots == [4: .mouse, 6: .diskII])
    }
}
