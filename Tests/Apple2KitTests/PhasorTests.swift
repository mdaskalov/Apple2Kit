import Foundation
import Testing
@testable import Apple2Kit

/// The Phasor (`PhasorCard`): its modes through $C0n0-$C0nF, the VIAs where
/// each mode puts them, its four sound chips picked by port B, their sound
/// (chips 4-7, at twice the clock in Phasor mode), copies and states.
@MainActor
struct PhasorTests {
    static func machine() -> Apple2Machine {
        let m = MockingboardTests.machine()
        #expect(m.put(.phasor, inSlot: 4))
        return m
    }

    /// $C0n0 + n: bit 3 clears the mode, bits 0-2 set theirs; RESET: Mockingboard mode.
    @Test func itsSwitchesSetTheMode() {
        let m = Self.machine()
        #expect(m.phasor.mode == PhasorCard.mockingboardMode && m.slots[4] === m.phasor)
        _ = m.cpu.read(0xC0C5)
        #expect(m.phasor.mode == PhasorCard.phasorMode && m.phasor.isFast)
        m.cpu.write(0xC0C8, 0)
        #expect(m.phasor.mode == 0)
        _ = m.cpu.read(0xC0C1)
        _ = m.cpu.read(0xC0C4)
        #expect(m.phasor.mode == 5)
        _ = m.cpu.read(0xC0CD)                      // cleared, then 5: what PHASOR1's STARTUP does
        #expect(m.phasor.mode == 5)
        m.reset()
        #expect(m.phasor.mode == 0)
    }

    /// Mockingboard mode: $Cn00 and $Cn80 as on the Mockingboard.  Phasor
    /// mode: the first VIA where bit 4 is set, the second where bit 7 is,
    /// both at $Cn90, neither at $Cn00 – PHASOR1's test for the mode.
    @Test func theModePlacesTheVIAs() {
        let m = Self.machine()
        m.cpu.write(0xC403, 0x11)                   // DDRA, VIA 1
        m.cpu.write(0xC483, 0x22)                   // DDRA, VIA 2
        #expect(m.cpu.read(0xC413) == 0x11 && m.cpu.read(0xC493) == 0x22)
        _ = m.cpu.read(0xC0CD)
        #expect(m.cpu.read(0xC403) == 0 && m.cpu.read(0xC413) == 0x11)
        #expect(m.cpu.read(0xC483) == 0x22 && m.cpu.read(0xC493) == 0x33)
        m.cpu.write(0xC493, 0x44)                   // both
        #expect(m.cpu.read(0xC413) == 0x44 && m.cpu.read(0xC483) == 0x44)
        // the slot finder: $Cn11 = $Cn1F, $Cn1E = $80 (in Mockingboard mode)
        _ = m.cpu.read(0xC0C8)
        #expect(m.cpu.read(0xC411) == m.cpu.read(0xC41F) && m.cpu.read(0xC41E) == 0x80)
    }

    /// Port B bits 4 and 3 (low) pick a VIA's first and second chip; a latch
    /// in the second latches both, a write through the first writes the
    /// second too while it is selected.
    @Test func portBPicksTheChips() {
        let m = Self.machine()
        _ = m.cpu.read(0xC0C5)
        m.recordsPSGWrites = true
        _ = m.takePSGWrites()
        let (orb, ora) = (UInt16(0xC410), UInt16(0xC411))        // VIA 1
        m.cpu.write(0xC412, 0x1F)                   // DDRB
        m.cpu.write(0xC413, 0xFF)                   // DDRA
        func set(_ chips: UInt8, _ register: UInt8, _ value: UInt8) {
            m.cpu.write(orb, chips | 4)
            m.cpu.write(ora, register)
            m.cpu.write(orb, chips | 7)             // latch
            m.cpu.write(orb, chips | 4)
            m.cpu.write(ora, value)
            m.cpu.write(orb, chips | 6)             // write
            m.cpu.write(orb, chips | 4)
        }
        set(0x08, 0, 0x11)                          // bit 4 low: the first
        set(0x10, 0, 0x22)                          // bit 3 low: the second
        #expect(m.phasor.psgs[0].registers[0] == 0x11 && m.phasor.psgs[2].registers[0] == 0x22)
        set(0x00, 1, 0x05)                          // both
        #expect(m.phasor.psgs[0].registers[1] == 0x05 && m.phasor.psgs[2].registers[1] == 0x05)
        #expect(m.phasor.psgs[1].registers == [UInt8](repeating: 0, count: 16))
        let writes = m.takePSGWrites()
        #expect(writes.first?.chip == 4 && writes.dropFirst().first?.chip == 6)
        #expect(Set(writes.map(\.chip)) == [4, 6])
        m.cpu.write(orb, 0x00)                      // /RESET: both of the VIA's chips
        #expect(m.phasor.psgs[2].registers == [UInt8](repeating: 0, count: 16))
    }

    /// In Phasor mode the chips run at twice the clock: the same period an octave up.
    @Test func phasorModeDoublesThePitch() {
        func rises(fast: Bool) -> Int {
            var stream = MockingboardStream()
            let second = UInt64(Apple2Machine.clock)
            var writes = [(0, 0x00), (1, 0x01), (7, 0x3E), (8, 0x0F)].map {
                PSGWrite(cycle: second, chip: 4, register: UInt8($0.0), value: UInt8($0.1))
            }
            if fast { writes.insert(PSGWrite(cycle: second, chip: 4, register: PSGWrite.clockRegister, value: 2), at: 0) }
            _ = stream.samples(writes, upTo: second, lead: 0)
            let samples = stream.samples([], upTo: second * 2, lead: 0)
            let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
            #expect(stride(from: 1, to: samples.count, by: 2).allSatisfy { samples[$0] == 0 })
            return zip(left, left.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        }
        #expect((247 ... 251).contains(rises(fast: false)))
        #expect((494 ... 502).contains(rises(fast: true)))
    }

    @Test func copiesAndStatesKeepIt() throws {
        let m = Self.machine()
        #expect(m.put(.phasor, inSlot: 2) && m.slots[4] == nil)
        _ = m.cpu.read(0xC0AD)
        m.cpu.write(0xC213, 0xAB)
        let other = Self.machine()
        try other.restore(PropertyListDecoder().decode(Apple2Machine.State.self, from: PropertyListEncoder().encode(m.state)))
        #expect(other.slotKinds[2] == .phasor && other.slots[2] === other.phasor && other.phasor.mode == 5)
        #expect(other.cpu.read(0xC213) == 0xAB)
        let c = m.copy()
        #expect(c.slots[2] === c.phasor && c.phasor !== m.phasor && c.cpu.read(0xC213) == 0xAB)
    }
}
