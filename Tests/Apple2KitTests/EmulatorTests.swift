import Foundation
import Testing
@testable import Apple2Kit

/// The ROMs (not in the package): `$APPLE2_ROMS`, else `roms/` in the
/// package's folder (git-ignored).  The tests that need them are skipped
/// without them.
private let romDirectory: URL = {
    if let path = ProcessInfo.processInfo.environment["APPLE2_ROMS"] { return URL(fileURLWithPath: path) }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../roms").standardizedFileURL
}()

private func hasROMs(_ models: [Apple2.Model] = Apple2.Model.allCases) -> Bool {
    (models.map(\.romName) + [ROMs.diskROMName]).allSatisfy {
        FileManager.default.fileExists(atPath: romDirectory.appendingPathComponent($0 + ".rom").path)
    }
}

/// Runs the machine `seconds` of its time, without a display.
@MainActor
private func run(_ emulator: Apple2, _ seconds: Double) throws {
    try emulator.machine.run(cycles: Int(seconds * Apple2.clock))
}

@MainActor
@Test(.enabled(if: hasROMs([.apple2Plus]), "no ROMs")) func applesoftPrints() throws {
    let emulator = Apple2(roms: .directory(romDirectory))
    try run(emulator, 1)
    emulator.type("PRINT 2+2\n")
    try run(emulator, 1)
    #expect(emulator.screenText.split(separator: "\n").contains { $0.hasPrefix("4 ") })
}

/// A binary that prints "HI" through COUT ($FDED) and returns.
private let printHI: [UInt8] = [0xA9, 0xC8, 0x20, 0xED, 0xFD, 0xA9, 0xC9, 0x20, 0xED, 0xFD, 0x60]

@MainActor
@Test(.enabled(if: hasROMs(), "no ROMs"), arguments: Apple2.Model.allCases)
func loadAndRunBinary(model: Apple2.Model) throws {
    let emulator = Apple2(model: model, roms: .directory(romDirectory))
    emulator.load(printHI, at: 0x0300)
    #expect(emulator.machine.cpu.pc == 0x0300)
    #expect(emulator.machine.peek(0x0300) == 0xA9)
    try run(emulator, 1)
    // printed, then RTS to the monitor's prompt
    let lines = emulator.screenText.split(separator: "\n")
    #expect(emulator.screenText.contains("HI"))
    #expect(lines.contains { $0.hasPrefix("*") })
}

@MainActor
@Test(.enabled(if: hasROMs([.apple2e]), "no ROMs")) func iieLowerCase() throws {
    let emulator = Apple2(model: .apple2e, roms: .directory(romDirectory))
    try run(emulator, 1)
    #expect(emulator.screenText.contains("Apple ]["))
    emulator.type("print 6*7\n")             // caps lock is on
    try run(emulator, 1)
    #expect(emulator.screenText.contains("PRINT 6*7"))
    emulator.capsLock = false
    emulator.type("print 6*7\n")
    try run(emulator, 1)
    #expect(emulator.screenText.contains("print 6*7"))
}

/// A //e without ROMs runs its 16K ROM image loaded at $C000 as its ROM:
/// $C100-$CFFF (the internal firmware) included, the 80 columns too.
@MainActor
@Test(.enabled(if: hasROMs([.apple2e, .apple2eEnhanced]), "no ROMs"), arguments: [Apple2.Model.apple2e, .apple2eEnhanced])
func iieROMLoadedIntoRAM(model: Apple2.Model) throws {
    let emulator = Apple2(model: model, roms: .none)
    let rom = [UInt8](try Data(contentsOf: romDirectory.appendingPathComponent(model.romName + ".rom")))
    emulator.load(rom, at: 0xC000, run: false)
    #expect(emulator.message == nil)                // the I/O page of a ROM image: no loss
    emulator.startBASIC()
    try run(emulator, 1)
    emulator.type("PRINT 6*7\n")
    try run(emulator, 1)
    #expect(emulator.screenText.split(separator: "\n").contains { $0.hasPrefix("42") || $0.hasPrefix(" 42") })
    emulator.type("PR#3\n")
    try run(emulator, 1)
    #expect(emulator.machine.video.col80)
}

/// PR#3: the //e's 80-column firmware in aux memory, a 50-character line on one row.
@MainActor
@Test(.enabled(if: hasROMs([.apple2e, .apple2eEnhanced]), "no ROMs"), arguments: [Apple2.Model.apple2e, .apple2eEnhanced])
func iieEightyColumns(model: Apple2.Model) throws {
    let emulator = Apple2(model: model, roms: .directory(romDirectory))
    try run(emulator, 1)
    emulator.type("PR#3\n")
    try run(emulator, 1)
    let line = "0123456789ABCDEFGHIJ0123456789ABCDEFGHIJ0123456789"
    emulator.type("PRINT \"\(line)\"\n")
    try run(emulator, 1)
    #expect(emulator.machine.video.col80)
    let rows = emulator.screenText.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(rows.count == 24 && rows.allSatisfy { $0.count == 80 })
    #expect(rows.contains { $0.hasPrefix(line + " ") })
}

@Test func loadAddressFromName() {
    #expect(Apple2.loadAddress(in: "GAME#064000.bin") == 0x4000)
    #expect(Apple2.loadAddress(in: "PROG#FF2000.bin") == 0x2000)
    #expect(Apple2.loadAddress(in: "GAME.bin") == nil)
}

/// RESET into the monitor from a program in graphics (in 80 columns on the
/// //e): the `*` prompt in 40-column text, the monitor taking commands, the
/// soft-reset vector ($3F2) not used – one that makes RESET reboot, as
/// games set it – and left as it was.
@MainActor
@Test(.enabled(if: hasROMs(), "no ROMs"), arguments: Apple2.Model.allCases)
func resetToMonitor(model: Apple2.Model) throws {
    let emulator = Apple2(model: model, roms: .directory(romDirectory))
    emulator.startBASIC()
    try run(emulator, 1)
    if model.isIIe { emulator.type("PR#3\n"); try run(emulator, 1) }
    for address: UInt16 in [0xC050, 0xC055, 0xC057] { emulator.machine.throwSwitch(address) }  // hi-res, page 2
    #expect(!emulator.machine.video.text && emulator.machine.video.col80 == model.isIIe)
    let vector: [UInt8] = [0x00, 0x03, 0x00]            // a bad power-up byte: RESET reboots
    emulator.machine.writeMain(vector, at: 0x3F2)

    emulator.resetToMonitor()
    try run(emulator, 1)
    let m = emulator.machine
    #expect(m.video.text && !m.video.col80 && !m.video.page2)
    #expect((0x3F2 ... 0x3F4).map { m.peek(UInt16($0)) } == vector)
    let rows = emulator.screenText.split(separator: "\n")
    #expect(rows.last { !$0.allSatisfy(\.isWhitespace) }?.hasPrefix("*") == true)
    emulator.type("300:AB\n300\n")
    try run(emulator, 1)
    #expect(emulator.screenText.contains("0300- AB"))
}

/// RESET into the monitor in a loop: the PC kept ($3A); G goes on, the
/// loop counting on; L lists there.
@MainActor
@Test(.enabled(if: hasROMs(), "no ROMs"), arguments: Apple2.Model.allCases)
func resetToMonitorAndGo(model: Apple2.Model) throws {
    let emulator = Apple2(model: model, roms: .directory(romDirectory))
    emulator.startBASIC()
    try run(emulator, 1)
    let program: [UInt8] = [
        0xA0, 0x00,                         // $300 LDY #0
        0x88,                               // $302 DEY
        0xD0, 0xFD,                         //      BNE $302
        0xE6, 0x06,                         //      INC $06
        0x4C, 0x00, 0x03,                   //      JMP $300
    ]
    emulator.load(program, at: 0x0300)
    try run(emulator, 0.3)
    let m = emulator.machine
    let pc = m.cpu.pc
    #expect((0x0300 ... 0x0309).contains(pc))

    emulator.resetToMonitor()
    try run(emulator, 1)
    #expect(m.peek(0x3A) == UInt8(pc & 0xFF) && m.peek(0x3B) == 0x03)
    emulator.type("G\n")
    try run(emulator, 0.5)
    let count = m.peek(0x06)
    try run(emulator, 0.5)
    #expect(m.peek(0x06) &- count > 10)
    #expect((0x0300 ... 0x0309).contains(m.cpu.pc))

    let again = m.cpu.pc                    // L moves PCL/PCH on: G after it goes elsewhere
    emulator.resetToMonitor()
    try run(emulator, 1)
    emulator.type("L\n")
    try run(emulator, 1)
    let listed = String(format: "%04X-", again)
    #expect(emulator.screenText.split(separator: "\n").contains { $0.hasPrefix(listed) }, "\(emulator.screenText)")
}
