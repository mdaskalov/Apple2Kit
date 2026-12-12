import Foundation

/// The files on a DOS 3.3 or ProDOS disk image: a 140K floppy
/// (`.dsk`/`.do`/`.po`, either sector order, or a `.2mg` of one) or a
/// ProDOS hard disk (`.hdv`/`.po`/`.2mg`, up to 32 MB).  Read only; what
/// `Data/dsk.py` reads, the same way.  `extract(into:)` writes them out
/// as a Mac's files.
public nonisolated struct AppleDisk: Sendable {
    public enum System: String, Sendable { case dos33 = "DOS 3.3", prodos = "ProDOS" }

    /// A file or a directory (ProDOS), with what it holds.
    public struct File: Sendable {
        public enum Content: Sendable {
            case directory([File])
            /// Its data: DOS 3.3's without the length (A, I) or address
            /// and length (B) at the front; ProDOS's data fork.
            case data([UInt8])
        }
        public let name: String
        /// ProDOS's file type; DOS 3.3's as ProDOS has it (T $04, I $FA, A $FC, B $06…).
        public let type: UInt8
        /// ProDOS's auxiliary type: a BIN's load address (DOS 3.3: B's), a BAS's $0801.
        public let aux: UInt16
        /// DOS 3.3 locked, ProDOS not to be written (its access byte).
        public let locked: Bool
        /// ProDOS's dates; nil on DOS 3.3 (it keeps none).
        public var created: Date? = nil
        public let modified: Date?
        public let content: Content
    }

    /// Why an image's files can't be read.
    public enum Problem: LocalizedError {
        case size(Int), nibbles, twoMG, unknown
        public var errorDescription: String? {
            switch self {
            case .size(let n): "\(n) bytes: not a 140K disk or a hard disk image"
            case .nibbles: "a nibble image (.nib, .woz): not yet"
            case .twoMG: "a .2mg of nibbles, or a bad header"
            case .unknown: "no DOS 3.3 or ProDOS on it"
            }
        }
    }

    /// The image's file name.
    public let name: String
    public let system: System
    /// ProDOS's volume name; DOS 3.3 has none.
    public let volumeName: String?
    /// The files in the catalog, or in the volume directory (its
    /// subdirectories' in theirs), in their order there.
    public let files: [File]

    // MARK: the image

    private static let blockSize = HardDiskImage.blockSize

    /// The bytes, and how to find a sector or a block in them.
    private struct Image {
        let data: [UInt8]
        /// A hard disk's: blocks in order.
        let blocks: Bool
        /// A floppy's sector order.
        var order: SectorOrder

        /// Physical sector `p` of `track` (zeros past the end).
        func physical(_ track: Int, _ p: Int) -> ArraySlice<UInt8> {
            let size = DiskImage.sectorSize
            let o = track * DiskImage.trackSize + Int(order.imageSector[p]) * size
            return o + size <= data.count ? data[o ..< o + size] : ArraySlice(repeating: 0, count: size)
        }

        /// DOS 3.3's logical sector `s` of `track`.
        func sector(_ track: Int, _ s: Int) -> ArraySlice<UInt8> {
            physical(track, SectorOrder.dosToPhysical[s & 15])
        }

        /// ProDOS's block `n` (zeros past the end).
        func block(_ n: Int) -> [UInt8] {
            guard n < blockCount else { return [UInt8](repeating: 0, count: AppleDisk.blockSize) }
            if blocks {
                let o = n * AppleDisk.blockSize
                return Array(data[o ..< o + AppleDisk.blockSize])
            }
            return SectorOrder.block(data, n, order: order)
        }

        var blockCount: Int { data.count / AppleDisk.blockSize }

        var hasVTOC: Bool { !blocks && SectorOrder.hasDOSCatalog(data) }
    }

    /// The image file `data`, named `name` (its extension: `.po`, `.do`,
    /// `.hdv` decide the layout as in `dsk.py`).  Without `contents` only
    /// the names (the files' data empty, a B file's address 0).
    public init(name: String, data bytes: [UInt8], contents: Bool = true) throws {
        try self.init(name: name, data: bytes, extension: (name as NSString).pathExtension.lowercased(),
                      contents: contents)
    }

    /// The disk in a Disk II drive as it is now, what was written to it
    /// too (a `.nib`'s and a `.woz`'s sectors decoded from its tracks).
    public init(_ disk: DiskImage, contents: Bool = true) throws {
        let (data, format) = disk.currentSectors()
        try self.init(name: disk.name, data: data, extension: format == .prodos ? "po" : "do", contents: contents)
    }

    /// A hard disk's image as it is now.
    public init(_ disk: HardDiskImage, contents: Bool = true) throws {
        try self.init(name: disk.name, data: disk.blocks, extension: "hdv", contents: contents)
    }

    private init(name: String, data bytes: [UInt8], extension ext: String, contents: Bool) throws {
        guard !["nib", "woz"].contains(ext) else { throw Problem.nibbles }
        var data = bytes
        var twoMG: Int?
        if let header = TwoMG(data) {
            guard header.format <= TwoMG.prodosOrder, header.fits(data.count) else { throw Problem.twoMG }
            data = Array(data[header.offset ..< header.offset + header.length])
            twoMG = header.format
        }
        let floppy = DiskImage.sectorImageSize
        let blocks = ext == "hdv" || twoMG == TwoMG.prodosOrder || (twoMG == nil && data.count != floppy)
        var image: Image
        if blocks {
            let n = data.count / Self.blockSize
            guard (1 ... HardDiskImage.maxBlocks).contains(n) else { throw Problem.size(bytes.count) }
            image = Image(data: Array(data[0 ..< n * Self.blockSize]), blocks: true, order: .prodos)
        } else {
            guard data.count == floppy else { throw Problem.size(bytes.count) }
            let format = twoMG != nil ? .dos : SectorOrder.detect(data, extension: ext)
            image = Image(data: data, blocks: false, order: SectorOrder(format))
        }
        self.name = name
        if image.hasVTOC {
            system = .dos33
            volumeName = nil
            files = Self.dosFiles(image, contents: contents)
        } else if SectorOrder.isVolumeDirectory(image.block(2)) {
            system = .prodos
            let header = image.block(2)
            volumeName = String(decoding: header[5 ..< 5 + Int(header[4] & 0xF)], as: UTF8.self)
            var seen = Set<Int>()
            files = Self.prodosFiles(image, key: 2, contents: contents, seen: &seen)
        } else {
            throw Problem.unknown
        }
    }

    // MARK: DOS 3.3

    /// DOS 3.3's types as ProDOS's (CiderPress's mapping).
    private static let dosTypes: [UInt8: UInt8] = [0x00: 0x04, 0x01: 0xFA, 0x02: 0xFC, 0x04: 0x06,
                                                   0x08: 0xF2, 0x10: 0xFE, 0x20: 0xF3, 0x40: 0xF4]

    private static func dosFiles(_ image: Image, contents: Bool) -> [File] {
        var files: [File] = []
        let vtoc = image.sector(17, 0)
        var (t, s) = (Int(vtoc[vtoc.startIndex + 1]), Int(vtoc[vtoc.startIndex + 2]))
        var seen = Set<Int>()
        while t != 0, t < 35, seen.insert(t * 16 + s).inserted {
            let c = Array(image.sector(t, s))
            for i in 0 ..< 7 {
                let e = Array(c[0x0B + i * 35 ..< 0x0B + (i + 1) * 35])
                guard e[0] != 0, e[0] != 0xFF else { continue }
                let name = String(e[3 ..< 33].compactMap { b -> Character? in
                    let c = b & 0x7F
                    return c >= 0x20 ? Character(UnicodeScalar(c)) : nil
                }).trimmingCharacters(in: .whitespaces)
                let dosType = e[2] & 0x7F
                let type = dosTypes[dosType] ?? 0x00
                var data = contents ? dosData(image, track: Int(e[0]), sector: Int(e[1])) : []
                var aux: UInt16 = 0
                switch dosType {
                case 0x00:                                  // text: up to its first 0
                    data = Array(data.prefix { $0 != 0 })
                case 0x01, 0x02:                            // Integer BASIC, Applesoft: a length first
                    let n = data.count >= 2 ? Int(data[0]) | Int(data[1]) << 8 : 0
                    data = Array(data.dropFirst(2).prefix(n))
                    aux = dosType == 0x02 ? 0x0801 : 0
                case 0x04:                                  // binary: its address and length first
                    let n = data.count >= 4 ? Int(data[2]) | Int(data[3]) << 8 : 0
                    aux = data.count >= 2 ? UInt16(data[0]) | UInt16(data[1]) << 8 : 0
                    data = Array(data.dropFirst(4).prefix(n))
                default:
                    break
                }
                files.append(File(name: name, type: type, aux: aux, locked: e[2] & 0x80 != 0,
                                  modified: nil, content: .data(data)))
            }
            (t, s) = (Int(c[1]), Int(c[2]))
        }
        return files
    }

    /// A DOS 3.3 file's sectors, from its track/sector list at `track`, `sector`.
    private static func dosData(_ image: Image, track: Int, sector: Int) -> [UInt8] {
        var data: [UInt8] = []
        var (t, s) = (track, sector)
        var seen = Set<Int>()
        while t != 0, t < 35, seen.insert(t * 16 + s).inserted {
            let ts = Array(image.sector(t, s))
            for i in 0 ..< 122 {
                let (dt, ds) = (Int(ts[0x0C + 2 * i]), Int(ts[0x0D + 2 * i]))
                data += dt == 0 && ds == 0 || dt >= 35 ? [UInt8](repeating: 0, count: 256) : Array(image.sector(dt, ds))
            }
            (t, s) = (Int(ts[1]), Int(ts[2]))
        }
        return data
    }

    // MARK: ProDOS

    /// The directory whose key block is `key`, with its subdirectories.
    private static func prodosFiles(_ image: Image, key: Int, contents: Bool, seen: inout Set<Int>) -> [File] {
        var files: [File] = []
        var b = key, first = true
        while b != 0, b < image.blockCount, seen.insert(b).inserted {   // a damaged chain may loop
            let block = image.block(b)
            for i in 0 ..< 13 {
                let e = Array(block[4 + i * 0x27 ..< 4 + (i + 1) * 0x27])
                let storage = e[0] >> 4
                guard !(first && i == 0), storage != 0 else { continue }
                let name = String(decoding: e[1 ..< 1 + Int(e[0] & 0xF)], as: UTF8.self)
                let fileKey = Int(e[0x11]) | Int(e[0x12]) << 8
                let eof = Int(e[0x15]) | Int(e[0x16]) << 8 | Int(e[0x17]) << 16
                let content: File.Content = storage == 0xD
                    ? .directory(prodosFiles(image, key: fileKey, contents: contents, seen: &seen))
                    : .data(contents ? prodosData(image, storage: storage, key: fileKey, eof: eof) : [])
                files.append(File(name: name, type: e[0x10], aux: UInt16(e[0x1F]) | UInt16(e[0x20]) << 8,
                                  locked: e[0x1E] & 0x02 == 0, created: date(e[0x18 ... 0x1B]), modified: date(e[0x21 ... 0x24]),
                                  content: content))
            }
            first = false
            b = Int(block[2]) | Int(block[3]) << 8
        }
        return files
    }

    /// A file's data fork: a seedling (1), sapling (2) or tree (3), or an
    /// extended file's (5).
    private static func prodosData(_ image: Image, storage: UInt8, key: Int, eof: Int) -> [UInt8] {
        func index(_ b: Int) -> [Int] {
            let i = image.block(b)
            return (0 ..< 256).map { Int(i[$0]) | Int(i[256 + $0]) << 8 }
        }
        let blocks: [Int]
        switch storage {
        case 1: blocks = [key]
        case 2: blocks = index(key)
        case 3: blocks = index(key).flatMap { $0 == 0 ? [Int](repeating: 0, count: 256) : index($0) }
        case 5:                                         // the data fork's entry, at the key block's start
            let k = image.block(key)
            return prodosData(image, storage: k[0] & 0xF, key: Int(k[1]) | Int(k[2]) << 8,
                              eof: Int(k[5]) | Int(k[6]) << 8 | Int(k[7]) << 16)
        default: return []
        }
        var data: [UInt8] = []
        data.reserveCapacity(min(eof, blocks.count * blockSize))
        for b in blocks where data.count < eof {
            data += b == 0 ? [UInt8](repeating: 0, count: blockSize) : image.block(b)   // 0: sparse
        }
        return Array(data.prefix(eof))
    }

    /// ProDOS's date and time (yyyyyyym mmmddddd, then the minute and the
    /// hour); years 40-99 are 1900's, 0-39 2000's.  Nil: none.
    private static func date(_ b: ArraySlice<UInt8>) -> Date? {
        let d = Int(b[b.startIndex]) | Int(b[b.startIndex + 1]) << 8
        let (minute, hour) = (Int(b[b.startIndex + 2]) & 0x3F, Int(b[b.startIndex + 3]) & 0x1F)
        let (year, month, day) = (d >> 9, d >> 5 & 0xF, d & 0x1F)
        guard d != 0, (1 ... 12).contains(month), (1 ... 31).contains(day) else { return nil }
        let components = DateComponents(year: year < 40 ? 2000 + year : 1900 + year, month: month, day: day,
                                        hour: hour < 24 ? hour : 0, minute: minute < 60 ? minute : 0)
        return Calendar.current.date(from: components)
    }
}
