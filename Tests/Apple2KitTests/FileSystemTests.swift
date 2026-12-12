import Foundation
import Testing
@testable import Apple2Kit

/// `AppleDisk` reading DOS 3.3 and ProDOS images made here, its files
/// written out (`extract(into:)`), and `Applesoft`'s listing and tokenizing.
struct FileSystemTests {
    // MARK: images

    /// A DOS 3.3 disk (DOS order): the catalog at T17 S15, a file's T/S list
    /// at T18 S`n`, its data from T19 on.
    struct DOSDisk {
        var data = [UInt8](repeating: 0, count: DiskImage.sectorImageSize)
        private var files = 0

        init() {
            put([0x04, 17, 15, 3] + [UInt8](repeating: 0, count: 0x23) + [122], 17, 0)
            data[17 * 4096 + 0x34] = 35
            data[17 * 4096 + 0x35] = 16
            data[17 * 4096 + 0x37] = 1
        }

        mutating func put(_ bytes: [UInt8], _ track: Int, _ sector: Int) {
            data.replaceSubrange(track * 4096 + sector * 256 ..< track * 4096 + sector * 256 + bytes.count, with: bytes)
        }

        /// A file of `type` (DOS's: 0 T, 2 A, 4 B), its bytes as DOS keeps them.
        mutating func add(_ name: String, type: UInt8, locked: Bool = false, _ bytes: [UInt8]) {
            let n = files
            files += 1
            let sectors = (bytes.count + 255) / 256
            var list = [UInt8](repeating: 0, count: 256)
            for s in 0 ..< sectors {
                list[0x0C + 2 * s] = UInt8(19 + n)
                list[0x0D + 2 * s] = UInt8(s)
                put(Array(bytes[(s * 256)...].prefix(256)), 19 + n, s)
            }
            put(list, 18, n)
            let title = Array(name.utf8).map { $0 | 0x80 } + [UInt8](repeating: 0xA0, count: 30 - name.count)
            let entry = [18, UInt8(n), type | (locked ? 0x80 : 0)] + title + [UInt8(sectors + 1), 0]
            let o = 17 * 4096 + 15 * 256 + 0x0B + n * 35        // the catalog sector's nth entry
            data.replaceSubrange(o ..< o + 35, with: entry)
        }
    }

    /// A ProDOS volume of `blocks` blocks (ProDOS order), named `name`: its
    /// directory at block 2, files' blocks from 10 on.
    struct ProDOSDisk {
        var data: [UInt8]
        private var next = 10

        init(_ name: String, blocks: Int = 280) {
            data = [UInt8](repeating: 0, count: blocks * 512)
            data[2 * 512 + 4] = 0xF0 | UInt8(name.count)
            data.replaceSubrange(2 * 512 + 5 ..< 2 * 512 + 5 + name.count, with: name.utf8)
            data[2 * 512 + 0x23] = 0x27
            data[2 * 512 + 0x24] = 0x0D
        }

        /// A block free for a file.
        mutating func allocate() -> Int {
            defer { next += 1 }
            return next
        }

        /// An entry in the directory at `directory` (its `index`th, 1-12).
        mutating func entry(in directory: Int, _ index: Int, storage: UInt8, name: String, type: UInt8,
                            key: Int, eof: Int, aux: UInt16 = 0, locked: Bool = false, date: (Int, Int, Int)? = nil) {
            var e = [UInt8](repeating: 0, count: 0x27)
            e[0] = storage << 4 | UInt8(name.count)
            e.replaceSubrange(1 ..< 1 + name.count, with: name.utf8)
            e[0x10] = type
            (e[0x11], e[0x12]) = (UInt8(key & 0xFF), UInt8(key >> 8))
            (e[0x15], e[0x16], e[0x17]) = (UInt8(eof & 0xFF), UInt8(eof >> 8 & 0xFF), UInt8(eof >> 16))
            e[0x1E] = locked ? 0x01 : 0xC3
            (e[0x1F], e[0x20]) = (UInt8(aux & 0xFF), UInt8(aux >> 8))
            if let (y, m, d) = date {
                let w = (y % 100) << 9 | m << 5 | d
                (e[0x21], e[0x22], e[0x23], e[0x24]) = (UInt8(w & 0xFF), UInt8(w >> 8), 30, 12)
            }
            let o = directory * 512 + 4 + index * 0x27
            data.replaceSubrange(o ..< o + 0x27, with: e)
        }

        /// A file in the directory at `directory`: a seedling, or a sapling over 512 bytes.
        mutating func add(_ name: String, type: UInt8, aux: UInt16 = 0, in directory: Int = 2, _ index: Int,
                          locked: Bool = false, date: (Int, Int, Int)? = nil, _ bytes: [UInt8]) {
            let blocks = (0 ..< max(1, (bytes.count + 511) / 512)).map { _ in allocate() }
            for (i, b) in blocks.enumerated() {
                let chunk = Array(bytes[min(bytes.count, i * 512)...].prefix(512))
                data.replaceSubrange(b * 512 ..< b * 512 + chunk.count, with: chunk)
            }
            var key = blocks[0], storage: UInt8 = 1
            if blocks.count > 1 {
                key = allocate()
                storage = 2
                for (i, b) in blocks.enumerated() {
                    data[key * 512 + i] = UInt8(b & 0xFF)
                    data[key * 512 + 256 + i] = UInt8(b >> 8)
                }
            }
            entry(in: directory, index, storage: storage, name: name, type: type, key: key, eof: bytes.count,
                  aux: aux, locked: locked, date: date)
        }

        /// A subdirectory: its key block.
        mutating func addDirectory(_ name: String, in directory: Int = 2, _ index: Int) -> Int {
            let key = allocate()
            data[key * 512 + 4] = 0xE0 | UInt8(name.count)
            entry(in: directory, index, storage: 0xD, name: name, type: 0x0F, key: key, eof: 512)
            return key
        }

        /// The disk in DOS order (a `.dsk` of a ProDOS disk, as some are).
        var dosOrdered: [UInt8] {
            var out = data
            for track in 0 ..< 35 {
                for p in 0 ..< 16 {
                    let from = track * 4096 + Int(SectorOrder.prodos.imageSector[p]) * 256
                    let to = track * 4096 + Int(SectorOrder.dos.imageSector[p]) * 256
                    out.replaceSubrange(to ..< to + 256, with: data[from ..< from + 256])
                }
            }
            return out
        }
    }

    static let program: [UInt8] = {
        // 10 PRINT "HI":GOTO 10, as Applesoft keeps it at $0801
        let line = Applesoft.tokenize(Array("PRINT \"HI\":GOTO 10".utf8))
        return [0x01, 0x08, 10, 0] + line + [0, 0, 0]
    }()

    static func dosDisk() -> [UInt8] {
        var disk = DOSDisk()
        disk.add("HELLO", type: 0x02, [UInt8(program.count & 0xFF), UInt8(program.count >> 8)] + program)
        disk.add("GAME", type: 0x04, locked: true, [0x00, 0x40, 3, 0, 0xA9, 0x01, 0x60])
        disk.add("NOTES", type: 0x00, Array("ONE\rTWO\r".utf8).map { $0 | 0x80 } + [0])
        disk.add("HELLO.BAS", type: 0x00, Array("X\r".utf8).map { $0 | 0x80 } + [0])
        return disk.data
    }

    static func prodosDisk(blocks: Int = 280) -> ProDOSDisk {
        var disk = ProDOSDisk("MYVOL", blocks: blocks)
        disk.add("STARTUP", type: 0xFC, aux: 0x0801, 1, date: (2024, 3, 15), program)
        let big = (0 ..< 1500).map { UInt8($0 & 0xFF) }
        disk.add("BIG", type: 0x06, aux: 0x2000, 2, locked: true, big)
        let sub = disk.addDirectory("SUB", 3)
        disk.add("DATA", type: 0xF1, aux: 0x1234, in: sub, 1, [1, 2, 3])
        return disk
    }

    // MARK: reading

    @Test func dos33Files() throws {
        let disk = try AppleDisk(name: "Test.dsk", data: Self.dosDisk())
        #expect(disk.system == .dos33 && disk.volumeName == nil)
        #expect(disk.files.map(\.name) == ["HELLO", "GAME", "NOTES", "HELLO.BAS"])
        let game = disk.files[1]
        #expect(game.type == 0x06 && game.aux == 0x4000 && game.locked)
        guard case .data(let code) = game.content, case .data(let hello) = disk.files[0].content else {
            Issue.record("no data"); return
        }
        #expect(code == [0xA9, 0x01, 0x60])
        #expect(hello == Self.program && disk.files[0].type == 0xFC && disk.files[0].aux == 0x0801)
    }

    @Test func prodosFiles() throws {
        let disk = try AppleDisk(name: "Test.po", data: Self.prodosDisk().data)
        #expect(disk.system == .prodos && disk.volumeName == "MYVOL")
        #expect(disk.files.map(\.name) == ["STARTUP", "BIG", "SUB"])
        guard case .data(let big) = disk.files[1].content, case .directory(let sub) = disk.files[2].content else {
            Issue.record("no data"); return
        }
        #expect(big == (0 ..< 1500).map { UInt8($0 & 0xFF) } && disk.files[1].locked)
        #expect(sub.map(\.name) == ["DATA"] && sub[0].aux == 0x1234)
        let date = try #require(disk.files[0].modified)
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect((c.year, c.month, c.day, c.hour, c.minute) == (2024, 3, 15, 12, 30))
    }

    /// The same disk as a `.dsk` in DOS order, as a hard disk, as a `.2mg`.
    @Test func prodosLayouts() throws {
        let disk = Self.prodosDisk()
        #expect(try AppleDisk(name: "Test.dsk", data: disk.dosOrdered).files.count == 3)
        #expect(try AppleDisk(name: "Test.dsk", data: disk.data).files.count == 3)      // detected
        #expect(try AppleDisk(name: "Test.hdv", data: Self.prodosDisk(blocks: 1600).data).volumeName == "MYVOL")
        var header = [UInt8](repeating: 0, count: 64)
        header.replaceSubrange(0 ..< 4, with: "2IMG".utf8)
        header[12] = 1
        header[24] = 64
        (header[28], header[29], header[30]) = (0x00, 0x30, 0x02)       // 280 * 512 bytes
        #expect(try AppleDisk(name: "Test.2mg", data: header + disk.data).volumeName == "MYVOL")
        #expect(throws: AppleDisk.Problem.self) { try AppleDisk(name: "Test.woz", data: disk.data) }
        #expect(throws: AppleDisk.Problem.self) {
            try AppleDisk(name: "Blank.dsk", data: [UInt8](repeating: 0, count: DiskImage.sectorImageSize))
        }
    }

    // MARK: extracting

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func dos33Extracted() throws {
        let parent = try Self.folder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let disk = try AppleDisk(name: "My Disk.dsk", data: Self.dosDisk())
        let (folder, files) = try disk.extract(into: parent)
        #expect(folder.lastPathComponent == "My Disk" && files == 4)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["GAME.bin", "HELLO.BAS.txt", "HELLO.bas", "NOTES.txt"])
        let hello = try String(contentsOf: folder.appending(path: "HELLO.bas"), encoding: .utf8)
        #expect(hello.hasPrefix("10 ") && hello.contains("PRINT") && hello.hasSuffix("\n"))
        let notes = try #require(AppleSingle(contentsOf: folder.appending(path: "NOTES.txt")))
        #expect(notes.name == "NOTES" && notes.fileType == 0x04 && notes.data == Array("ONE\rTWO\r".utf8))
        #expect(notes.created == nil && notes.modified == nil)
        let game = folder.appending(path: "GAME.bin")
        let single = try #require(AppleSingle(contentsOf: game))
        #expect(single.name == "GAME" && single.fileType == 0x06 && single.auxType == 0x4000)
        #expect(single.data == [0xA9, 0x01, 0x60] && single.isLocked)
        let mode = try FileManager.default.attributesOfItem(atPath: game.path)[.posixPermissions] as? Int
        #expect(mode == 0o444)

        let (again, _) = try disk.extract(into: parent)
        #expect(again.lastPathComponent == "My Disk 2")
        try AppleDisk.removeExtracted(folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func prodosExtracted() throws {
        let parent = try Self.folder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let (folder, files) = try AppleDisk(name: "x.po", data: Self.prodosDisk().data).extract(into: parent)
        #expect(folder.lastPathComponent == "MYVOL" && files == 3)
        let data = try #require(AppleSingle(contentsOf: folder.appending(path: "SUB/DATA.bin")))
        #expect(data.fileType == 0xF1 && data.auxType == 0x1234)
        let big = try #require(AppleSingle(contentsOf: folder.appending(path: "BIG.bin")))
        #expect(big.fileType == 0x06 && big.auxType == 0x2000)
        let startup = try String(contentsOf: folder.appending(path: "STARTUP.bas"), encoding: .utf8)
        #expect(startup == "10 PRINT \"HI\":GOTO 10\n")
    }

    // MARK: Applesoft

    @Test func tokenizedAndListed() {
        let line = Array("10 IFA=1THENPRINT\"A B\";:REM  SO  ".utf8)
        let tokens = Applesoft.tokenize(Array(line.dropFirst(3)))
        #expect(tokens == [0xAD, 0x41, 0xD0, 0x31, 0xC4, 0xBA, 0x22, 0x41, 0x20, 0x42, 0x22, 0x3B, 0x3A, 0xB2]
            + Array("  SO  ".utf8))
        #expect(Applesoft.line(10, tokens) == "10 IF A=1 THEN PRINT \"A B\";:REM  SO  ")
        #expect(Applesoft.tokenize(Array("?X".utf8)) == [0xBA, 0x58])
        #expect(Applesoft.lines(ofText: "10 print \"hi\"\n20 end", capitals: false) == ["10 PRINT \"hi\"", "20 END"])
    }

    nonisolated static let hasROMs = [Apple2Machine.Model.apple2Plus, .apple2e, .apple2eEnhanced].allSatisfy {
        FileManager.default.fileExists(atPath: ClockTests.romDirectory.appending(path: $0.romName + ".rom").path)
    }

    /// The keywords are the ROMs' own, the same in each.
    @MainActor @Test(.enabled(if: hasROMs, "no ROMs")) func keywordsAreTheROMs() throws {
        for model in [Apple2Machine.Model.apple2Plus, .apple2e, .apple2eEnhanced] {
            let m = try ROMs.machine(model, roms: .directory(ClockTests.romDirectory))
            #expect(Applesoft.keywords(in: m) == Applesoft.keywords, "\(model)")
            #expect(AppleROM.map.restart.matches(in: m) && AppleROM.map.bell1.matches(in: m), "\(model)")
        }
    }
}
