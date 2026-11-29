import Foundation
import MOS6502
import Testing
@testable import Apple2Kit

/// The hard disk controller (`HardDiskCard`): its ROM page, ProDOS's block
/// driver, the image formats, and the boot (with ROMs).  The images are
/// made here.
@MainActor
struct HardDiskTests {
    /// An image of `blocks` blocks, each filled with its number's low byte.
    static func image(blocks: Int = 16, name: String = "test.hdv") throws -> HardDiskImage {
        try HardDiskImage(name: name, data: (0 ..< blocks).flatMap { [UInt8](repeating: UInt8($0 & 0xFF), count: 512) })
    }

    /// A machine without ROMs, the controller in, `image` attached.
    static func machine(_ image: HardDiskImage? = nil) throws -> Apple2Machine {
        let m = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        m.hardDiskEnabled = true
        m.attachHardDisk(try image ?? Self.image())
        return m
    }

    /// Calls the driver with `command`, `unit` ($70: slot 7, drive 1),
    /// `buffer` and `block`; returns A and the carry.
    @discardableResult
    static func call(_ m: Apple2Machine, _ command: HardDiskCard.Command, unit: UInt8 = 0x70,
                     buffer: UInt16 = 0x2000, block: UInt16 = 0) throws -> (a: UInt8, carry: Bool) {
        for (i, byte) in [command.rawValue, unit, UInt8(buffer & 0xFF), UInt8(buffer >> 8),
                          UInt8(block & 0xFF), UInt8(block >> 8)].enumerated() {
            m.cpu.mem[HardDiskCard.Parameter.command + i] = byte
        }
        try m.call(HardDiskCard.Entry.driver)
        return (m.cpu.a, m.cpu.p & CPU6502.Flag.carry != 0)
    }

    @Test func theROMPageIsAProDOSBlockDevice() throws {
        let m = try Self.machine()
        let page = (0 ... 0xFF).map { m.cpu.read(0xC700 + UInt16($0)) }
        #expect([page[1], page[3], page[5], page[7]] == [0x20, 0x00, 0x03, 0x3C])
        #expect(page[0xFF] == 0x0A && page[0xFE] == 0x9F)  // removable, two volumes, the four commands
        m.hardDiskEnabled = false
        #expect(m.cpu.read(0xC701) == 0)        // the slot empty
        #expect(!m.cpu.traps[Int(HardDiskCard.Entry.driver)])
    }

    @Test func statusGivesTheBlocks() throws {
        let m = try Self.machine(Self.image(blocks: 300))
        #expect(try Self.call(m, .status) == (0, false))
        #expect(Int(m.cpu.x) | Int(m.cpu.y) << 8 == 300)
    }

    @Test func readsAndWritesBlocks() throws {
        let m = try Self.machine()
        #expect(try Self.call(m, .read, buffer: 0x2000, block: 5) == (0, false))
        #expect(m.cpu.mem[0x2000 ..< 0x2200].allSatisfy { $0 == 5 })
        for i in 0 ..< 512 { m.cpu.mem[0x3000 + i] = UInt8(i & 0xFF) }
        #expect(try Self.call(m, .write, buffer: 0x3000, block: 9) == (0, false))
        #expect(m.hardDisk.image?.block(9).elementsEqual((0 ..< 512).map { UInt8($0 & 0xFF) }) == true)
        #expect(m.takeHardDiskWrites() == [9])
        #expect(m.takeHardDiskWrites().isEmpty)
        #expect(m.hardDisk.lastAccess != nil)
    }

    @Test func errors() throws {
        let m = try Self.machine()
        #expect(try Self.call(m, .read, block: 16) == (HardDiskCard.Error.io, true))           // past the end
        #expect(try Self.call(m, .read, buffer: 0xBF80) == (HardDiskCard.Error.io, true))    // into the I/O page
        #expect(try Self.call(m, .read, unit: 0xF0) == (HardDiskCard.Error.noDevice, true))  // drive 2
        var locked = try Self.image()
        locked.writeProtected = true
        m.attachHardDisk(locked)
        #expect(try Self.call(m, .write) == (HardDiskCard.Error.writeProtected, true))
        m.attachHardDisk(nil)
        #expect(try Self.call(m, .status) == (HardDiskCard.Error.noDevice, true))
    }

    /// Drive 2 (the unit's bit 7) has its own image: STATUS, READ and
    /// WRITE go to it, its writes are its own.
    @Test func theSecondDrive() throws {
        let m = try Self.machine()
        #expect(try Self.call(m, .read, unit: 0xF0) == (HardDiskCard.Error.noDevice, true))  // none yet
        m.attachHardDisk(try Self.image(blocks: 40, name: "two.hdv"), drive: 1)
        #expect(try Self.call(m, .status, unit: 0xF0) == (0, false) && m.cpu.x == 40)
        #expect(try Self.call(m, .status) == (0, false) && m.cpu.x == 16)
        #expect(try Self.call(m, .read, unit: 0xF0, block: 33) == (0, false))
        #expect(m.cpu.mem[0x2000 ..< 0x2200].allSatisfy { $0 == 33 })
        for i in 0 ..< 512 { m.cpu.mem[0x3000 + i] = 0xEE }
        #expect(try Self.call(m, .write, unit: 0xF0, buffer: 0x3000, block: 2) == (0, false))
        #expect(m.hardDisk.images[1]?.block(2).allSatisfy { $0 == 0xEE } == true)
        #expect(m.hardDisk.images[0]?.block(2).allSatisfy { $0 == 2 } == true)
        #expect(m.takeHardDiskWrites(drive: 1) == [2] && m.takeHardDiskWrites(drive: 0).isEmpty)
        #expect(m.hardDisk.lastAccesses[1] != nil && m.hardDisk.lastAccesses[0] == nil)
        m.setHardDiskWriteProtected(true, drive: 1)
        #expect(try Self.call(m, .write, unit: 0xF0) == (HardDiskCard.Error.writeProtected, true))
        #expect(try Self.call(m, .write) == (0, false))      // drive 1 isn't
        let c = m.copy()
        #expect(c.hardDisk.images[1]?.name == "two.hdv" && c.hardDisk.images[1]?.writeProtected == true)
        m.attachHardDisk(nil, drive: 1)
        #expect(c.hardDisk.images[1] != nil)                  // the copy's own
    }

    @Test func blankImages() {
        let image = HardDiskImage.blank(blocks: 1600)
        #expect(image.blockCount == 1600 && image.name == "Untitled.hdv" && !image.writeProtected)
        #expect(image.blocks.allSatisfy { $0 == 0 })
        #expect(HardDiskImage.blankSizes.first?.blocks == HardDiskImage.maxBlocks)
    }

    @Test func a2MGImage() throws {
        var header = [UInt8](repeating: 0, count: 64)
        header.replaceSubrange(0 ..< 4, with: Array("2IMG".utf8))
        header[12] = 1                                  // ProDOS order
        header[24] = 64                                 // data offset
        header[29] = 4                                  // 1024 bytes: two blocks
        header[19] = 0x80                               // locked
        let data = header + [UInt8](repeating: 1, count: 512) + [UInt8](repeating: 2, count: 512)
        let image = try HardDiskImage(name: "test.2mg", data: data)
        #expect(image.blockCount == 2 && image.dataOffset == 64 && image.writeProtected)
        #expect(image.block(1).allSatisfy { $0 == 2 })
        header[12] = 0                                  // DOS order
        #expect(throws: HardDiskImage.Problem.self) { try HardDiskImage(name: "test.2mg", data: header + data.dropFirst(64)) }
        #expect(throws: HardDiskImage.Problem.self) { try HardDiskImage(name: "empty.hdv", data: [UInt8](repeating: 0, count: 100)) }
    }

    @Test func copiesAndStatesKeepTheCard() throws {
        let m = try Self.machine()
        let c = m.copy()
        #expect(c.hardDiskEnabled && c.hardDisk.image?.blockCount == 16)
        let other = Apple2Machine(model: .apple2Plus, rom: nil, diskROM: nil)
        try other.restore(m.state)
        #expect(other.hardDiskEnabled && other.cpu.read(0xC707) == 0x3C)
        #expect(other.hardDisk.image == nil)            // the state has no image
    }
}

/// The boot, with the ROMs (`roms/`, git-ignored; skipped without them).
private let romDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../roms").standardizedFileURL

private func hasROMs(_ models: [Apple2.Model]) -> Bool {
    (models.map(\.romName) + [ROMs.diskROMName]).allSatisfy {
        FileManager.default.fileExists(atPath: romDirectory.appendingPathComponent($0 + ".rom").path)
    }
}

/// Block 0 of a bootable image: LDA #$AA, STA $0300, STX $0301, JMP *.
private func bootImage() throws -> HardDiskImage {
    let code: [UInt8] = [0x01, 0xA9, 0xAA, 0x8D, 0x00, 0x03, 0x8E, 0x01, 0x03, 0x4C, 0x09, 0x08]
    return try HardDiskImage(name: "boot.hdv", data: code + [UInt8](repeating: 0, count: 4 * 512 - code.count))
}

@MainActor
@Test(.enabled(if: hasROMs([.apple2Plus, .apple2e, .apple2eEnhanced]), "no ROMs"),
      arguments: [Apple2.Model.apple2Plus, .apple2e, .apple2eEnhanced])
func theAutostartROMBootsTheHardDisk(model: Apple2.Model) throws {
    let apple = Apple2(model: model, roms: .directory(romDirectory))
    apple.attachHardDisk(try bootImage(), boot: true)
    try apple.machine.run(cycles: Int(Apple2.clock))
    #expect(apple.machine.cpu.mem[0x0300] == 0xAA)
    #expect(apple.machine.cpu.mem[0x0301] == 0x70)  // X: the slot × 16
}

@MainActor
@Test(.enabled(if: hasROMs([.apple2Plus, .apple2e]), "no ROMs"), arguments: [Apple2.Model.apple2Plus, .apple2e])
func withoutAnImageTheScanGoesOn(model: Apple2.Model) throws {
    let apple = Apple2(model: model, roms: .directory(romDirectory))
    apple.hardDisk = true
    apple.restart()
    try apple.machine.run(cycles: Int(Apple2.clock))
    apple.type("PRINT 2+2\n")
    try apple.machine.run(cycles: Int(Apple2.clock))
    #expect(apple.screenText.split(separator: "\n").contains { $0.hasPrefix("4 ") })
}

@MainActor
@Test(.enabled(if: hasROMs([.apple2Plus]), "no ROMs")) func startBASICHidesTheHardDisk() throws {
    let apple = Apple2(model: .apple2Plus, roms: .directory(romDirectory))
    apple.hardDisk = true
    apple.attachHardDisk(try bootImage())
    apple.startBASIC()
    try apple.machine.run(cycles: Int(Apple2.clock))
    #expect(apple.machine.cpu.mem[0x0300] != 0xAA)
    #expect(apple.machine.cpu.read(0xC707) == 0x3C)     // back once BASIC reads the keyboard
}

@MainActor
@Test func writesGoToTheFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("test.hdv")
    try Data(repeating: 0, count: 8 * 512).write(to: url)
    let apple = Apple2(roms: .none)
    apple.hardDisk = true
    apple.attachHardDisk(url)
    #expect(apple.hardDiskName == "test.hdv")
    for i in 0 ..< 512 { apple.machine.cpu.mem[0x2000 + i] = 0x5A }
    try HardDiskTests.call(apple.machine, .write, buffer: 0x2000, block: 3)
    apple.flushHardDisk()
    let data = [UInt8](try Data(contentsOf: url))
    #expect(data[3 * 512 ..< 4 * 512].allSatisfy { $0 == 0x5A } && data[0 ..< 3 * 512].allSatisfy { $0 == 0 })
    apple.detachHardDisk()
    #expect(apple.hardDiskName == nil && apple.machine.hardDisk.image == nil)
}

/// A blank image made as a file (`newHardDisk`) in drive 2: its blocks
/// zeros, written in place; a read-only file locks the protection on.
@MainActor
@Test func newHardDiskMakesItsFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("new.hdv")
    let apple = Apple2(roms: .none)
    apple.hardDisk = true
    apple.newHardDisk(at: url, blocks: 1600, drive: 1)
    #expect(try Data(contentsOf: url).count == 1600 * 512)
    #expect(apple.hardDisks[1].name == "new.hdv" && apple.hardDisks[1].blocks == 1600 && !apple.hardDisks[1].inMemory)
    #expect(apple.hardDisks[0].name == nil)
    for i in 0 ..< 512 { apple.machine.cpu.mem[0x2000 + i] = 0x11 }
    try HardDiskTests.call(apple.machine, .write, unit: 0xF0, buffer: 0x2000, block: 1599)
    #expect(apple.hardDiskFileData(drive: 1)?.suffix(512).allSatisfy { $0 == 0x11 } == true)   // flushed first
    apple.setHardDiskWriteProtected(true, drive: 1)
    #expect(apple.hardDisks[1].writeProtected && !apple.hardDisks[1].locked)
    apple.setHardDiskWriteProtected(false, drive: 1)
    #expect(!apple.hardDisks[1].writeProtected)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
    apple.attachHardDisk(url, drive: 1)
    #expect(apple.hardDisks[1].locked && apple.hardDisks[1].writeProtected)
    apple.setHardDiskWriteProtected(false, drive: 1)
    #expect(apple.hardDisks[1].writeProtected)          // stays on
}
