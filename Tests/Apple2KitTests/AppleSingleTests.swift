import Foundation
import Testing
@testable import Apple2Kit

/// AppleSingle files read: cc65's (version 2, ProDOS file info, no name),
/// one with a real name, version 1's file info, and what isn't one.
struct AppleSingleTests {
    /// An AppleSingle file: `version`, the home file system's 16 bytes, then
    /// `entries` (ID, bytes) laid out one after the other after the descriptors.
    static func file(version: UInt32 = 0x0002_0000, home: String = "",
                     _ entries: [(id: UInt32, bytes: [UInt8])]) -> [UInt8] {
        func long(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(v >> $0 & 0xFF) } }
        var out = long(0x0005_1600) + long(version)
        out += Array(home.utf8.prefix(16)) + Array(repeating: home.isEmpty ? 0 : 0x20, count: 16 - min(16, home.utf8.count))
        out += [UInt8(entries.count >> 8), UInt8(entries.count & 0xFF)]
        var offset = AppleSingle.headerSize + entries.count * 12
        for entry in entries {
            out += long(entry.id) + long(UInt32(offset)) + long(UInt32(entry.bytes.count))
            offset += entry.bytes.count
        }
        return entries.reduce(out) { $0 + $1.bytes }
    }

    /// Version 2's ProDOS file info: access, type and aux type.
    static func prodosInfo(access: UInt8 = 0xC3, type: UInt8, aux: UInt16) -> [UInt8] {
        [0, access, 0, type, 0, 0, UInt8(aux >> 8), UInt8(aux & 0xFF)]
    }

    /// What `cl65 -t apple2enh` writes: the ProDOS file info first, then the data fork.
    static let program: [UInt8] = [0xA2, 0xFF, 0x9A, 0x60]
    static let cc65 = file([(11, prodosInfo(type: 0x06, aux: 0x0803)), (1, program)])

    @Test func cc65Program() throws {
        let file = try #require(AppleSingle(Self.cc65))
        #expect(file.name == nil)
        #expect(file.fileType == 0x06 && file.auxType == 0x0803 && file.access == 0xC3)
        #expect(file.data == Self.program && file.resourceFork == nil)
        #expect(!file.isLocked)
    }

    @Test func realNameAndForks() throws {
        let bytes = Self.file([(3, Array("HELLO.WORLD".utf8)), (11, Self.prodosInfo(access: 0x01, type: 0xFF, aux: 0x2000)),
                               (2, [1, 2, 3]), (1, Self.program)])
        let file = try #require(AppleSingle(bytes))
        #expect(file.name == "HELLO.WORLD")
        #expect(file.fileType == 0xFF && file.auxType == 0x2000)
        #expect(file.resourceFork == [1, 2, 3] && file.data == Self.program)
        #expect(file.isLocked)
    }

    /// Version 1: the File Info entry is ProDOS's only with `ProDOS` as the home file system.
    @Test func version1FileInfo() throws {
        let info: [UInt8] = Array(repeating: 0, count: 8) + [0, 0xE3, 0, 0xFC, 0, 0, 0x08, 0x01]
        let prodos = try #require(AppleSingle(Self.file(version: 0x0001_0000, home: "ProDOS", [(7, info), (1, [0])])))
        #expect(prodos.fileType == 0xFC && prodos.auxType == 0x0801 && prodos.access == 0xE3)
        let mac = try #require(AppleSingle(Self.file(version: 0x0001_0000, home: "Macintosh", [(7, info), (1, [0])])))
        #expect(mac.fileType == nil && mac.auxType == nil)
    }

    /// What `bytes` writes reads back the same, dates (whole seconds) too.
    @Test func writtenAndRead() throws {
        let created = Date(timeIntervalSince1970: 1_000_000_000), modified = Date(timeIntervalSince1970: 1_700_000_000)
        let file = AppleSingle(name: "GAME", fileType: 0x06, auxType: 0x4000, access: 0x01,
                               created: created, modified: modified, data: Self.program)
        let read = try #require(AppleSingle(file.bytes))
        #expect(read == file && read.isLocked)
        let plain = try #require(AppleSingle(AppleSingle(data: [1, 2]).bytes))
        #expect(plain.name == nil && plain.fileType == nil && plain.created == nil && plain.data == [1, 2])
    }

    @Test func notAppleSingle() {
        #expect(AppleSingle(Self.program) == nil)
        #expect(AppleSingle(Array(repeating: 0, count: 64)) == nil)
        var version3 = Self.cc65
        version3[5] = 3
        #expect(AppleSingle(version3) == nil)
        // the data fork's entry past the end
        #expect(AppleSingle(Array(Self.cc65.dropLast())) == nil)
    }

    @Test func fromFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let single = folder.appending(path: "hello"), plain = folder.appending(path: "plain.bin")
        try Data(Self.cc65).write(to: single)
        try Data(Self.program).write(to: plain)
        #expect(AppleSingle(contentsOf: single)?.data == Self.program)
        #expect(AppleSingle(contentsOf: plain) == nil)
    }

    /// `Apple2.binary(_:named:)`: the data fork at the aux type; a plain file at its name's address.
    @Test func binaryToLoad() {
        let single = Apple2.binary(Self.cc65, named: "hello")
        #expect(single.bytes == Self.program && single.address == 0x0803)
        let noInfo = Apple2.binary(Self.file([(1, Self.program)]), named: "HELLO#064000")
        #expect(noInfo.bytes == Self.program && noInfo.address == 0x4000)
        let plain = Apple2.binary(Self.program, named: "GAME#066000.bin")
        #expect(plain.bytes == Self.program && plain.address == 0x6000)
        #expect(Apple2.binary(Self.program, named: "GAME.bin").address == nil)
    }
}
