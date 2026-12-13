import Foundation
import Testing
@testable import Apple2Kit

/// `DiskSectors`: any image by sector and block, writes kept in the image's format.
@Suite struct DiskSectorsTests {
    static let sectors = WOZTests.sectors

    /// `sectors` in ProDOS order (a `.po`'s bytes).
    static let prodosOrder: [UInt8] = {
        var out = [UInt8](repeating: 0, count: DiskSectors.size)
        for t in 0 ..< DiskSectors.tracks {
            for p in 0 ..< 16 {
                let to = t * 4096 + Int(SectorOrder.prodos.imageSector[p]) * 256
                let from = DiskSectors.offset(track: t, physical: p)
                out.replaceSubrange(to ..< to + 256, with: sectors[from ..< from + 256])
            }
        }
        return out
    }()

    @Test(arguments: ["dsk", "po", "nib", "woz"]) func readsEveryFormat(_ ext: String) throws {
        let disk = try DiskSectors(name: "disk.\(ext)", data: Self.file(ext))
        #expect(disk.data == Self.sectors)
    }

    @Test func blocks() throws {
        let disk = try DiskSectors(name: "disk.dsk", data: Self.sectors)
        for n in [0, 1, 4, 7, 8, 279] {
            #expect(disk.block(n)[...] == Self.prodosOrder[n * 512 ..< n * 512 + 512], "block \(n)")
        }
        #expect(disk.read(block: 3, length: 700) == Array(Self.prodosOrder[3 * 512 ..< 3 * 512 + 700]))
    }

    @Test(arguments: ["dsk", "po", "nib", "woz"]) func writesInTheFileFormat(_ ext: String) throws {
        var disk = try DiskSectors(name: "disk.\(ext)", data: Self.file(ext))
        let sector = [UInt8](repeating: 0x55, count: 256), block = (0 ..< 512).map { UInt8($0 & 0xFF) }
        let wroteSector = disk.write(sector, track: 17, physical: 9), wroteBlock = disk.write(block: 100, block)
        #expect(wroteSector && wroteBlock)
        #expect(disk.isModified)
        var expected = Self.sectors
        let at = DiskSectors.offset(track: 17, physical: 9)
        expected.replaceSubrange(at ..< at + 256, with: sector)
        for (k, o) in DiskSectors.offsets(block: 100).enumerated() {
            expected.replaceSubrange(o ..< o + 256, with: block[k * 256 ..< k * 256 + 256])
        }
        #expect(disk.data == expected)
        let saved = disk.fileData()
        if ext == "woz" { #expect(WOZ.isWOZ(saved)) }
        if ext == "nib" { #expect(saved.count == DiskImage.nibImageSize) }
        if ext == "po" { #expect(saved != expected) }
        #expect(try DiskSectors(name: "disk.\(ext)", data: saved).data == expected)
    }

    @Test func writeProtected() throws {
        var disk = try DiskSectors(name: "disk.woz", data: WOZTests.woz2(writeProtected: true))
        #expect(disk.isWriteProtected)
        let wrote = disk.write([UInt8](repeating: 0, count: 256), track: 0, physical: 0)
        #expect(!wrote)
        #expect(disk.data == Self.sectors)
        #expect(!disk.isModified)
    }

    @Test func noSuchSector() throws {
        var disk = DiskSectors(DiskImage.blank())
        let wrote = disk.write([UInt8](repeating: 0, count: 256), track: 3, physical: 2)
        #expect(!wrote)
        #expect(!disk.isModified)
    }

    static func file(_ ext: String) -> [UInt8] {
        switch ext {
        case "po": prodosOrder
        case "nib": (0 ..< DiskImage.tracks).flatMap { DiskImage.nibblize(track: $0, of: sectors, order: .dos) }
        case "woz": WOZTests.woz2()
        default: sectors
        }
    }
}
