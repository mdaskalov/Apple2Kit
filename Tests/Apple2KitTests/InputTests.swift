import Testing
@testable import Apple2Kit

/// The keyboard (its repeat, any-key-down), the game port's timers and the
/// mouse card, with its interrupt: on machines without ROMs.
@Suite struct InputTests {
    @Test func theIIeRepeatsAKeyHeld() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        m.cpu.cycles = 0
        m.keyDown(0x41, id: 1)
        #expect(m.cpu.read(0xC000) == 0xC1)
        #expect(m.cpu.read(0xC010) == 0xC1)                 // any key down, the key
        #expect(m.cpu.read(0xC000) == 0x41)
        m.cpu.cycles = Keyboard.repeatDelay - 1
        #expect(m.cpu.read(0xC000) == 0x41)
        m.cpu.cycles = Keyboard.repeatDelay
        #expect(m.cpu.read(0xC000) == 0xC1)                 // repeated
        _ = m.cpu.read(0xC010)
        m.cpu.cycles += Keyboard.repeatPeriod - 1
        #expect(m.cpu.read(0xC000) == 0x41)
        m.cpu.cycles += 1
        #expect(m.cpu.read(0xC000) == 0xC1)
        m.keyUp(id: 1)
        #expect(m.cpu.read(0xC010) == 0x41)                 // no key down
        m.cpu.cycles += 10 * Keyboard.repeatPeriod
        #expect(m.cpu.read(0xC000) == 0x41)
    }

    /// A loop reading keys as GETLN does: wait for the strobe, take the
    /// key, clear the strobe.  Its keys at $0300 on, their count at $06.
    private static func keyReader(_ m: Apple2Machine) {
        let code: [UInt8] = [
            0xAD, 0x00, 0xC0,   // 0800 LDA $C000
            0x10, 0xFB,         //      BPL 0800
            0x8D, 0x10, 0xC0,   //      STA $C010
            0xA6, 0x06,         //      LDX $06
            0x9D, 0x00, 0x03,   //      STA $0300,X
            0xE6, 0x06,         //      INC $06
            0x4C, 0x00, 0x08,   //      JMP 0800
        ]
        m.writeMain(code, at: 0x800)
        m.writeMain([0], at: 0x06)
        m.cpu.pc = 0x800
    }

    private static func keysRead(_ m: Apple2Machine) -> [UInt8] {
        (0 ..< Int(m.peek(0x06))).map { m.peek(UInt16(0x300 + $0)) }
    }

    @Test func keysTypedBetweenTwoBurstsAreAllRead() throws {
        for model in [Apple2Machine.Model.apple2Plus, .apple2e] {
            let m = Apple2Machine(model: model, rom: nil, diskROM: nil)
            Self.keyReader(m)
            try m.run(cycles: 1000)
            // three keys before the CPU runs again: the latch can hold one
            for (i, c) in "LS ".utf8.enumerated() {
                m.keyDown(c, id: i)
                m.keyUp(id: i)
            }
            try m.run(cycles: Apple2Machine.cyclesPerFrame)
            #expect(Self.keysRead(m) == [0xCC, 0xD3, 0xA0])
            // a key typed a frame on goes in at once
            try m.run(cycles: Apple2Machine.cyclesPerFrame)
            m.keyDown(0x41, id: 9)
            #expect(m.keyboard.latch == 0xC1)
            m.keyUp(id: 9)
        }
    }

    @Test func aKeyHeldBackAndLetGoDoesNotRepeat() throws {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        Self.keyReader(m)
        try m.run(cycles: 1000)
        m.keyDown(0x41, id: 1)
        m.keyUp(id: 1)
        m.keyDown(0x42, id: 2)          // held back
        m.keyUp(id: 2)
        try m.run(cycles: 2 * Int(Keyboard.repeatDelay))
        #expect(Self.keysRead(m) == [0xC1, 0xC2])
        #expect(m.cpu.read(0xC010) & 0x80 == 0)        // no key down
    }

    /// A host stepping the CPU itself (`step`, not `run`) gets its held-back
    /// keys too, and keys typed after them aren't held back for good.
    @Test func keysHeldBackAreTypedWhenTheHostSteps() throws {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        Self.keyReader(m)
        try m.run(cycles: 1000)
        func stepFrame() throws {
            let end = m.cpu.cycles + UInt64(Apple2Machine.cyclesPerFrame)
            while m.cpu.cycles < end { try m.step() }
        }
        m.keyDown(0x41, id: 1)
        m.keyUp(id: 1)
        m.keyDown(0x42, id: 2)          // held back
        m.keyUp(id: 2)
        try stepFrame()
        #expect(Self.keysRead(m) == [0xC1, 0xC2])
        try stepFrame()
        m.keyDown(0x43, id: 3)
        m.keyUp(id: 3)
        try stepFrame()
        #expect(Self.keysRead(m) == [0xC1, 0xC2, 0xC3])
    }

    @Test func aProgramNotReadingLosesKeysAsOnTheMachine() throws {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        m.writeMain([0x4C, 0x00, 0x08], at: 0x800)     // JMP 0800: no reads
        m.cpu.pc = 0x800
        try m.run(cycles: 1000)
        m.keyDown(0x41, id: 1)
        m.keyDown(0x42, id: 2)                          // held back a frame
        #expect(m.keyboard.latch == 0xC1)
        try m.run(cycles: Apple2Machine.cyclesPerFrame + 10)
        #expect(m.keyboard.latch == 0xC2)               // then over the first, unread
        try m.run(cycles: Apple2Machine.cyclesPerFrame + 10)
        m.keyDown(0x43, id: 3)                          // the latch's key a frame old: over it
        #expect(m.keyboard.latch == 0xC3)
    }

    @Test func thePlusDoesNotRepeat() {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        m.keyDown(0x41, id: 1)
        _ = m.cpu.read(0xC010)
        m.cpu.cycles += 10 * Keyboard.repeatPeriod + Keyboard.repeatDelay
        #expect(m.cpu.read(0xC000) == 0x41)
    }

    @Test func paddleTimers() {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        m.cpu.cycles = 100
        _ = m.cpu.read(0xC070)
        #expect(m.cpu.read(0xC064) == 0x80)                 // nothing plugged in: never runs out
        m.cpu.cycles = 1_000_000
        #expect(m.cpu.read(0xC064) == 0x80 && m.cpu.read(0xC067) == 0x80)

        m.gamePort.joystick = GamePort.Joystick(x: 0, y: 255, buttons: [true, false])
        m.cpu.cycles = 2_000_000
        _ = m.cpu.read(0xC070)
        #expect(m.cpu.read(0xC064) == 0x80)                 // 0: out after the strobe's cycle
        m.cpu.cycles += 1
        #expect(m.cpu.read(0xC064) == 0)
        let end = 2_000_000 + UInt64(287 * GamePort.cyclesPerStep)     // 255 as 287
        m.cpu.cycles = end
        #expect(m.cpu.read(0xC065) == 0x80)
        m.cpu.cycles = end + 1
        #expect(m.cpu.read(0xC065) == 0)
        #expect(m.cpu.read(0xC061) == 0x80 && m.cpu.read(0xC062) == 0)

        m.gamePort.joystick?.y = 100
        m.cpu.cycles = 3_000_000
        _ = m.cpu.read(0xC070)
        m.gamePort.joystick?.y = 0
        m.cpu.cycles += 2                                   // still running: the strobe doesn't restart it
        _ = m.cpu.read(0xC070)
        let y100 = 3_000_000 + UInt64(100 * GamePort.cyclesPerStep)
        m.cpu.cycles = y100
        #expect(m.cpu.read(0xC065) == 0x80)
        m.cpu.cycles = y100 + 1
        #expect(m.cpu.read(0xC065) == 0)
    }

    /// SETMOUSE (on, VBL interrupts), CLI, and a handler that serves the
    /// interrupt and counts it: one each frame.
    @Test func theMouseCardInterruptsAtEachVerticalBlank() throws {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        #expect(m.cpu.read(0xC40C) == 0)                    // not there yet
        m.mouseEnabled = true
        #expect(m.cpu.read(0xC40C) == 0x20 && m.cpu.read(0xC4FB) == 0xD6)
        #expect(m.cpu.read(0xC412) == 0x80 && m.cpu.read(0xC413) == 0x81)
        let program: [UInt8] = [0xA9, 0x09, 0x20, 0x80, 0xC4, 0x58, 0x4C, 0x06, 0x02]   // LDA #9 JSR SETMOUSE CLI JMP *
        let handler: [UInt8] = [0x20, 0x81, 0xC4, 0xE6, 0x10, 0x40]                     // JSR SERVEMOUSE INC $10 RTI
        m.cpu.mem.replaceSubrange(0x200 ..< 0x200 + program.count, with: program)
        m.cpu.mem.replaceSubrange(0x300 ..< 0x300 + handler.count, with: handler)
        m.writeROM([0x00, 0x03], at: 0xFFFE)                // the IRQ vector
        (m.cpu.pc, m.cpu.cycles, m.cpu.sp) = (0x200, 0, 0xFF)
        try m.run(cycles: 2 * Apple2Machine.cyclesPerFrame)
        #expect(m.cpu.mem[0x10] == 2)
        #expect(m.cpu.mem[MouseCard.Hole.status] & MouseCard.Bit.vblInterrupt != 0)
        #expect(m.cpu.mem[MouseCard.Hole.mode] == 9)
    }

    @Test func readMouse() throws {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        m.mouseEnabled = true
        func call(_ c: MouseCard.Call, a: UInt8 = 0) throws {
            m.cpu.a = a
            try m.cpu.call(c.entry)
        }
        try call(.setMouse, a: 1)
        m.moveMouse(dx: 5, dy: -3)                          // clamped at 0
        m.mouseButton(down: true)
        try call(.readMouse)
        #expect(m.cpu.mem[MouseCard.Hole.status] == 0xA0 && m.cpu.mem[MouseCard.Hole.xLow] == 5 && m.cpu.mem[MouseCard.Hole.yLow] == 0)
        try call(.readMouse)
        #expect(m.cpu.mem[MouseCard.Hole.status] == 0xC0)   // down, and at the last read
        m.mouseButton(down: false)
        try call(.readMouse)
        #expect(m.cpu.mem[MouseCard.Hole.status] == 0x40)
        m.mouseReportsClickOnce = true
        m.mouseButton(down: true)
        try call(.readMouse)
        try call(.readMouse)
        #expect(m.cpu.mem[MouseCard.Hole.status] == 0)      // the one press read already
        try call(.serveMouse)
        #expect(m.cpu.p & 1 == 1)                           // no interrupt of the mouse's
    }

    /// The card's ROM page stays in its slot through a power cycle (a disk
    /// booted), where programs look for the card.
    @Test func mouseCardAfterPowerOn() {
        let m = Apple2Machine(model: .apple2e, rom: nil, diskROM: nil)
        m.mouseEnabled = true
        m.powerOn()
        #expect(m.cpu.mem[0xC405] == 0x38 && m.cpu.mem[0xC40C] == 0x20 && m.cpu.mem[0xC4FB] == 0xD6)
    }

    /// The host's movements through `Apple2`: none without the card, the
    /// fractions of a count kept for the next.
    @MainActor
    @Test func hostMouse() throws {
        let apple = Apple2(model: .apple2e, roms: .none)
        apple.moveMouse(dx: 10, dy: 10)
        apple.mouseButton(down: true)
        #expect(apple.machine.mouse.x == 0 && !apple.machine.mouse.button)    // no card
        apple.mouse = true
        apple.machine.cpu.a = 1
        try apple.machine.cpu.call(MouseCard.Call.setMouse.entry)
        apple.moveMouse(dx: 0.6, dy: 2.5)
        #expect(apple.machine.mouse.x == 0 && apple.machine.mouse.y == 2)
        apple.moveMouse(dx: 0.6, dy: 0.5)
        #expect(apple.machine.mouse.x == 1 && apple.machine.mouse.y == 3)
        apple.mouseButton(down: true)
        #expect(apple.machine.mouse.button)
    }
}
