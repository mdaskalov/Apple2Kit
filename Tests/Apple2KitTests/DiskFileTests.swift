import Foundation
import Testing
@testable import Apple2Kit

/// A disk put in from a file: write-protected until switched off, then
/// written into its file.
@MainActor
struct DiskFileTests {
    /// A .dsk in a temporary folder.
    static func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("test.dsk")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(WOZTests.sectors).write(to: url)
        return url
    }

    /// The controller writing nibbles at track 0, as DOS does (motor on,
    /// write mode, load and shift out).
    static func write(_ nibbles: [UInt8], to disk: DiskII) {
        _ = disk.access(9, write: false, value: 0, cycles: 0)
        _ = disk.access(0xF, write: false, value: 0, cycles: 10)
        var cycle: UInt64 = 1000
        for value in nibbles {
            _ = disk.access(0xD, write: true, value: value, cycles: cycle - 4)
            _ = disk.access(0xC, write: false, value: 0, cycles: cycle)
            cycle += 32
        }
        _ = disk.access(0xE, write: false, value: 0, cycles: cycle)     // read mode
        _ = disk.access(8, write: false, value: 0, cycles: cycle)       // motor off
    }

    /// The nibbles of sector 0 of track 0 rewritten with `byte`: an address
    /// field and a data field as DOS writes them.
    static func sector0(of byte: UInt8) -> [UInt8] {
        var data = WOZTests.sectors
        data.replaceSubrange(0 ..< DiskImage.sectorSize, with: repeatElement(byte, count: DiskImage.sectorSize))
        return DiskImage.nibblize(track: 0, of: data, order: .dos)
    }

    @Test func protectedByDefault() throws {
        let url = try Self.file()
        let apple = Apple2(roms: .none)
        apple.insert(url, drive: 0)
        #expect(apple.drives[0].writeProtected && !apple.drives[0].locked)
        // the switch reads as on (bit 7 of Q6H/Q7L)
        _ = apple.machine.disk.access(0xD, write: false, value: 0, cycles: 0)
        #expect(apple.machine.disk.access(0xE, write: false, value: 0, cycles: 0) & 0x80 != 0)
        Self.write(Self.sector0(of: 0x55), to: apple.machine.disk)
        #expect(!apple.drives[0].modified)
        apple.eject(drive: 0)
        #expect(try [UInt8](Data(contentsOf: url)) == WOZTests.sectors)
    }

    @Test func writesIntoItsFile() throws {
        let url = try Self.file()
        let apple = Apple2(roms: .none)
        apple.insert(url, drive: 0)
        apple.setWriteProtected(false, drive: 0)
        #expect(!apple.drives[0].writeProtected)
        Self.write(Self.sector0(of: 0x55), to: apple.machine.disk)
        // a copy saved elsewhere leaves the file still to be written
        #expect(apple.diskFileData(drive: 0)?.prefix(DiskImage.sectorSize).allSatisfy { $0 == 0x55 } == true)
        #expect(try [UInt8](Data(contentsOf: url)) == WOZTests.sectors)
        apple.flushDisks()
        let saved = try [UInt8](Data(contentsOf: url))
        #expect(saved.prefix(DiskImage.sectorSize).allSatisfy { $0 == 0x55 })
        #expect(saved.dropFirst(DiskImage.sectorSize) == WOZTests.sectors.dropFirst(DiskImage.sectorSize))
        // another disk goes in protected again
        apple.insert(url, drive: 0)
        #expect(apple.drives[0].writeProtected)
    }

    /// A blank disk has no sectors (the boot ROM finds none) until a track
    /// is written; saved, it is the sectors written, zeros elsewhere.
    @Test func blankDiskIsUnformatted() throws {
        var blank = DiskImage.blank()
        #expect(blank.format == .dos && !blank.isModified)
        for t in 0 ..< DiskImage.tracks {
            #expect(DiskImage.denibblize(blank.track(atHalfTrack: 2 * t), track: t).isEmpty)
        }
        #expect(blank.fileData() == [UInt8](repeating: 0, count: DiskImage.sectorImageSize))
        #expect(DiskImage.blank(name: "new.po").format == .prodos)

        let apple = Apple2(roms: .none)
        apple.insert(blank, drive: 0)
        apple.setWriteProtected(false, drive: 0)
        var data = [UInt8](repeating: 0, count: DiskImage.sectorImageSize)
        data.replaceSubrange(0 ..< DiskImage.sectorSize, with: repeatElement(0x55, count: DiskImage.sectorSize))
        Self.write(DiskImage.nibblize(track: 0, of: data, order: .dos), to: apple.machine.disk)
        let image = try #require(apple.machine.disk.drives[0].image)
        #expect(DiskImage.denibblize(image.track(atHalfTrack: 0), track: 0).count == DiskImage.sectors)
        #expect(apple.diskFileData(drive: 0) == data)
    }

    /// A file that can't be written: the switch stays on.
    @Test func readOnlyFileIsLocked() throws {
        let url = try Self.file()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let apple = Apple2(roms: .none)
        apple.insert(url, drive: 1)
        #expect(apple.drives[1].locked)
        apple.setWriteProtected(false, drive: 1)
        #expect(apple.drives[1].writeProtected)
    }

    /// On a .dsk a nibble written takes the time it was written in, 32
    /// cycles a nibble: 40 self-sync FFs of 40 cycles fill 50, as the disk
    /// turned (else a track DOS 3.3's INIT writes is short, and an address
    /// field of the track before stays between its end and its start).
    @Test func selfSyncBytesTakeTheirTime() throws {
        let disk = DiskII()
        disk.insert(try DiskImage(name: "t.dsk", data: WOZTests.sectors), drive: 0)
        _ = disk.access(9, write: false, value: 0, cycles: 0)
        _ = disk.access(0xF, write: false, value: 0, cycles: 10)
        var cycle: UInt64 = 1000
        for (value, cycles) in Array(repeating: (UInt8(0xFF), UInt64(40)), count: 40) + [(0xD5, 32), (0xAA, 32), (0x96, 32)] {
            _ = disk.access(0xD, write: true, value: value, cycles: cycle - 4)
            _ = disk.access(0xC, write: false, value: 0, cycles: cycle)
            cycle += cycles
        }
        let track = disk.drives[0].image!.track(atHalfTrack: 0)
        #expect(track[0 ..< 50].allSatisfy { $0 == 0xFF })
        #expect(Array(track[50 ..< 53]) == [0xD5, 0xAA, 0x96])
    }
}
