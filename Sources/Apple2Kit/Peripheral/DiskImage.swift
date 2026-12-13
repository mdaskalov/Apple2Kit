import Foundation

/// A 5.25" disk as the Disk II reads it: tracks of nibbles (the bytes on
/// the disk's surface, high bit set), made from an image file, and which
/// track the head finds at each quarter track.
///
/// * `.dsk`, `.do`, `.po`: 140K of sector data (35 tracks × 16 sectors × 256
///   bytes), in DOS 3.3 order (`.do`, `.dsk` usually) or ProDOS order (`.po`,
///   some `.dsk`: `SectorOrder.detect`).  Each track is nibblized as DOS 3.3
///   formats it: 16 sectors, 6-and-2 encoded, volume 254.
/// * `.nib`: 35 tracks of 6656 nibbles as they are on the disk, taken as they
///   are (copy protection that lives in the nibbles survives).
/// * `.woz` (WOZ 1 and 2): the bits of each track, read into nibbles as the
///   Disk II's latch reads them (`WOZ`), with the file's map of quarter
///   tracks: half tracks, tracks 35-39, unformatted tracks, its
///   write protection.
///
/// What the Disk II writes goes into the nibble tracks; `fileData()` decodes
/// them back into the image's own format (Docs/DiskII.md).
public nonisolated struct DiskImage {
    static let tracks = 35                                 // of a .dsk/.nib
    static let maxTracks = 40                              // the head's range, a .woz's
    static let quarterTracks = maxTracks * 4               // 160
    static let sectors = 16
    static let sectorSize = 256
    static let trackSize = sectors * sectorSize            // 4096
    static let sectorImageSize = tracks * trackSize        // 143360
    static let nibblesPerTrack = 6656                      // $1A00, a .nib track
    static let nibImageSize = tracks * nibblesPerTrack     // 232960
    static let volume: UInt8 = 254

    /// The file name extensions of the images it reads (`init`).
    public static let fileExtensions = ["dsk", "do", "po", "nib", "woz"]

    public enum Format: String, Sendable, Codable {
        case dos = "DOS order"
        case prodos = "ProDOS order"
        case nib = "Nibbles"
        case woz = "WOZ"
    }

    public enum ImageError: LocalizedError {
        case badSize(String, Int)

        public var errorDescription: String? {
            switch self {
            case .badSize(let name, let size):
                "\(name) is \(size) bytes: not a 140K .dsk/.do/.po (143360), a .nib (232960) or a .woz image."
            }
        }
    }

    let name: String
    let format: Format
    /// The disk is write protected (a `.woz` says so).
    public let isWriteProtected: Bool
    /// The nibbles of each track on the disk (`trackMap` says where they are).
    private(set) var nibbles: [[UInt8]]
    /// By quarter track (0-159): the index in `nibbles` of the track the head
    /// reads there, nil: none (unformatted).  A `.dsk`/`.nib` track t is at
    /// quarter tracks 4t to 4t+3 (odd half tracks read as the track below).
    private(set) var trackMap: [Int?]
    /// Tracks (`nibbles` indices) written since the image was made or saved.
    private(set) var dirtyTracks = Set<Int>()
    /// The sector data the image was made from (empty for `.nib`, `.woz`):
    /// sectors that can't be decoded from a written track keep theirs.
    private var sectorData: [UInt8]
    /// The `.woz` file: its tracks' bits as they were read or last saved.
    private var woz: WOZ?
    /// For a `.woz`, by track as `nibbles`: each nibble's length in bits (8,
    /// 10 for a self-sync FF), as read or as written.
    private var bitLengths: [[UInt8]] = []
    /// How long a bit takes to pass the head, in 125 ns: 32 (4 µs), or a
    /// `.woz`'s optimal bit timing.
    private(set) var bitTiming = 32

    public init(name: String, data: [UInt8]) throws {
        self.name = name
        let ext = (name as NSString).pathExtension.lowercased()
        sectorData = []
        if WOZ.isWOZ(data) {
            let woz = try WOZ(data)
            format = .woz
            isWriteProtected = woz.isWriteProtected
            let tracks = woz.tracks.map { WOZ.nibbles(bits: $0.bytes, count: $0.count) }
            nibbles = tracks.map(\.nibbles)
            bitLengths = tracks.map(\.lengths)
            bitTiming = woz.bitTiming
            let readable = nibbles.map { !$0.isEmpty }
            trackMap = woz.map.map { $0 == WOZ.noTrack || !readable[Int($0)] ? nil : Int($0) }
            self.woz = woz
            return
        }
        isWriteProtected = false
        trackMap = (0 ..< DiskImage.quarterTracks).map { $0 / 4 < DiskImage.tracks ? $0 / 4 : nil }
        switch data.count {
        case DiskImage.sectorImageSize:
            format = SectorOrder.detect(data, extension: ext)
            sectorData = data
            let order = SectorOrder(format)
            nibbles = (0 ..< DiskImage.tracks).map { DiskImage.nibblize(track: $0, of: data, order: order) }
        case DiskImage.nibImageSize:
            format = .nib
            nibbles = (0 ..< DiskImage.tracks).map {
                Array(data[$0 * DiskImage.nibblesPerTrack ..< ($0 + 1) * DiskImage.nibblesPerTrack])
            }
        default:
            throw ImageError.badSize(name, data.count)
        }
    }

    /// A new 140K disk, never formatted: each of its 35 tracks is noise
    /// (`noise`), with no sectors on it, as a `.dsk` (`.po`: ProDOS order).
    /// It boots as a blank disk does: the boot ROM looks for sector 0 for
    /// ever, the drive turning.  DOS 3.3's `INIT` or the ProDOS Filer formats
    /// it; `fileData()` is then the sectors written (zeros where none were).
    public static func blank(name: String = "Untitled.dsk") -> DiskImage {
        var image = try! DiskImage(name: name, data: [UInt8](repeating: 0, count: sectorImageSize))
        image.nibbles = Array(repeating: noise(count: nibblesPerTrack), count: tracks)
        return image
    }

    public var isModified: Bool { !dirtyTracks.isEmpty }

    /// The nibbles under the head at half track `halfTrack` (0-79): the
    /// track there, else an unformatted one (`unformatted`).
    func track(atHalfTrack halfTrack: Int) -> [UInt8] {
        trackMap[2 * halfTrack].map { nibbles[$0] } ?? DiskImage.unformatted
    }

    /// For a `.woz`, each nibble's length in bits of the track at half track
    /// `halfTrack` (as `track(atHalfTrack:)`): with them the nibbles are the
    /// track's bits.  Nil for other images and where there is no track.
    func lengths(atHalfTrack halfTrack: Int) -> [UInt8]? {
        guard format == .woz, let index = trackMap[2 * halfTrack] else { return nil }
        return bitLengths[index]
    }

    /// Writes `value` at nibble `position` of the track at half track
    /// `halfTrack` (the Disk II writing), 8 bits long (`setLength`).  Where
    /// there is no track, the head makes one, which its neighbouring quarter
    /// tracks see too (as WOZ has it).
    mutating func write(_ value: UInt8, halfTrack: Int, position: Int) {
        let q = 2 * halfTrack
        let index: Int
        if let i = trackMap[q] {
            index = i
        } else {
            index = nibbles.count
            nibbles.append(DiskImage.unformatted)
            if format == .woz { bitLengths.append([UInt8](repeating: 8, count: DiskImage.unformatted.count)) }
            for n in max(0, q - 1) ... min(DiskImage.quarterTracks - 1, q + 1) where trackMap[n] == nil {
                trackMap[n] = index
            }
        }
        let p = position % nibbles[index].count
        nibbles[index][p] = value
        if format == .woz { bitLengths[index][p] = 8 }
        dirtyTracks.insert(index)
    }

    /// The nibble written at `position` of half track `halfTrack` is `bits`
    /// long (8-10): the next one came that late (a self-sync FF is written
    /// 40 cycles before the next: 10 bits).  Kept by a `.woz`.
    mutating func setLength(_ bits: Int, halfTrack: Int, position: Int) {
        guard format == .woz, let index = trackMap[2 * halfTrack] else { return }
        let count = bitLengths[index].count
        bitLengths[index][(position % count + count) % count] = UInt8(max(8, min(10, bits)))
    }

    /// What the head reads where there is no track: noise, the same each
    /// time (a real drive's amplifier makes up bits from nothing).
    static let unformatted = noise(count: 6400)

    /// `count` nibbles of noise, the same each time.
    static func noise(count: Int) -> [UInt8] {
        var seed: UInt32 = 1
        return (0 ..< count).map { _ in
            seed = seed &* 1_103_515_245 &+ 12345
            return UInt8(truncatingIfNeeded: seed >> 16) | 0x80
        }
    }

    /// The image in its file's format, with what was written: the nibble
    /// tracks as they are for `.nib`, written tracks as bits for `.woz`
    /// (saved as WOZ2, each nibble at its length), else the sectors decoded
    /// from them.
    public mutating func fileData() -> [UInt8] {
        defer { dirtyTracks = [] }
        switch format {
        case .nib:
            return nibbles.prefix(DiskImage.tracks).flatMap { $0 }
        case .woz:
            guard var woz else { return [] }
            for index in dirtyTracks.sorted() {
                let bits = WOZ.bits(nibbles: nibbles[index], lengths: bitLengths[index])
                if index < woz.tracks.count { woz.tracks[index] = bits } else { woz.tracks.append(bits) }
            }
            woz.map = trackMap.map { i in i.flatMap { $0 < WOZ.quarterTracks ? UInt8($0) : nil } ?? WOZ.noTrack }
            self.woz = woz
            return woz.fileData()
        case .dos, .prodos:
            let order = SectorOrder(format)
            for track in dirtyTracks.sorted() where track < DiskImage.tracks {
                for (physical, bytes) in DiskImage.denibblize(nibbles[track], track: track) {
                    let offset = track * DiskImage.trackSize + Int(order.imageSector[physical]) * DiskImage.sectorSize
                    sectorData.replaceSubrange(offset ..< offset + DiskImage.sectorSize, with: bytes)
                }
            }
            return sectorData
        }
    }

    /// The disk's sectors as they are now, with what was written, and
    /// their order (`fileData` without saving): a `.dsk`'s in its own, a
    /// `.nib`'s or a `.woz`'s decoded from its tracks in DOS 3.3's (a
    /// sector that can't be read is zeros).  For `AppleDisk(_:)`.
    func currentSectors() -> (data: [UInt8], format: Format) {
        let decoded: Set<Int>, format: Format
        var data: [UInt8]
        switch self.format {
        case .dos, .prodos:
            (data, format, decoded) = (sectorData, self.format, dirtyTracks)
        case .nib, .woz:
            data = [UInt8](repeating: 0, count: DiskImage.sectorImageSize)
            (format, decoded) = (.dos, Set(0 ..< DiskImage.tracks))
        }
        let order = SectorOrder(format)
        for track in decoded.sorted() where track < DiskImage.tracks {
            guard let index = self.format == .dos || self.format == .prodos ? track : trackMap[4 * track] else { continue }
            for (physical, bytes) in DiskImage.denibblize(nibbles[index], track: track) {
                let offset = track * DiskImage.trackSize + Int(order.imageSector[physical]) * DiskImage.sectorSize
                data.replaceSubrange(offset ..< offset + DiskImage.sectorSize, with: bytes)
            }
        }
        return (data, format)
    }

    // MARK: 6-and-2 encoding

    /// The 64 disk bytes (nibbles) a 6-bit value is written as.
    static let writeTable: [UInt8] = [
        0x96, 0x97, 0x9A, 0x9B, 0x9D, 0x9E, 0x9F, 0xA6, 0xA7, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF, 0xB2, 0xB3,
        0xB4, 0xB5, 0xB6, 0xB7, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xCB, 0xCD, 0xCE, 0xCF, 0xD3,
        0xD6, 0xD7, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF, 0xE5, 0xE6, 0xE7, 0xE9, 0xEA, 0xEB, 0xEC,
        0xED, 0xEE, 0xEF, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF,
    ]

    /// Disk byte → 6-bit value; $FF: not a data nibble.
    static let readTable: [UInt8] = {
        var t = [UInt8](repeating: 0xFF, count: 256)
        for (value, nibble) in writeTable.enumerated() { t[Int(nibble)] = UInt8(value) }
        return t
    }()

    /// Gaps in self-sync bytes ($FF): before the first sector, between an
    /// address field and its data field, after each data field.  48 + 16 ×
    /// (14 + 6 + 349 + 44) = 6656, a whole track.
    static let gap1 = 48, gap2 = 6, gap3 = 44

    /// The bits of a byte's two low bits swapped, as the 6-and-2 encoding keeps them.
    @inline(__always) private static func swapLow2(_ b: UInt8) -> UInt8 {
        (b & 1) << 1 | (b & 2) >> 1
    }

    /// 4-and-4 encoding (address fields): odd bits, then even bits, each with $AA.
    private static func append44(_ v: UInt8, to out: inout [UInt8]) {
        out.append(v >> 1 | 0xAA)
        out.append(v | 0xAA)
    }

    /// One track as DOS 3.3 formats and writes it: physical sectors 0-15 in
    /// order around the track, sector `p` holding the image's sector
    /// `order.imageSector[p]`.
    static func nibblize(track: Int, of data: [UInt8], order: SectorOrder) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(nibblesPerTrack)
        out += repeatElement(0xFF, count: gap1)
        let t = UInt8(track)
        for physical in 0 ..< sectors {
            let s = UInt8(physical)
            out += [0xD5, 0xAA, 0x96]
            append44(volume, to: &out)
            append44(t, to: &out)
            append44(s, to: &out)
            append44(volume ^ t ^ s, to: &out)
            out += [0xDE, 0xAA, 0xEB]
            out += repeatElement(0xFF, count: gap2)
            out += [0xD5, 0xAA, 0xAD]
            let offset = track * trackSize + Int(order.imageSector[physical]) * sectorSize
            out += encode62(data[offset ..< offset + sectorSize])
            out += [0xDE, 0xAA, 0xEB]
            out += repeatElement(0xFF, count: gap3)
        }
        return out
    }

    /// A sector's 256 bytes as 343 nibbles: 86 values of the bytes' low two
    /// bits, then 256 of their high six, each written EOR the one before, and
    /// the last value as the checksum.
    static func encode62(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let b = Array(bytes)
        var values = [UInt8](repeating: 0, count: 342)
        for i in 0 ..< 86 {
            var v = swapLow2(b[i]) | swapLow2(b[i + 86]) << 2
            if i + 172 < 256 { v |= swapLow2(b[i + 172]) << 4 }
            values[i] = v
        }
        for i in 0 ..< 256 { values[86 + i] = b[i] >> 2 }
        var out = [UInt8]()
        out.reserveCapacity(343)
        var previous: UInt8 = 0
        for v in values {
            out.append(writeTable[Int(v ^ previous)])
            previous = v
        }
        out.append(writeTable[Int(previous)])
        return out
    }

    /// The 256 bytes of 343 nibbles; nil if one isn't a data nibble or the
    /// checksum is wrong.
    static func decode62(_ nibbles: ArraySlice<UInt8>) -> [UInt8]? {
        guard nibbles.count == 343 else { return nil }
        var values = [UInt8](repeating: 0, count: 342)
        var previous: UInt8 = 0
        for (i, n) in nibbles.prefix(342).enumerated() {
            let x = readTable[Int(n)]
            guard x != 0xFF else { return nil }
            previous ^= x
            values[i] = previous
        }
        guard readTable[Int(nibbles.last!)] == previous else { return nil }
        var out = [UInt8](repeating: 0, count: 256)
        for i in 0 ..< 256 {
            let low = values[i % 86] >> (2 * (i / 86)) & 3
            out[i] = values[86 + i] << 2 | swapLow2(low)
        }
        return out
    }

    /// The sectors of a nibble track: each address field (D5 AA 96) of this
    /// track with a good checksum, and the data field (D5 AA AD) after it,
    /// by physical sector.  The track is read twice round, so a field across
    /// its end is found too.
    static func denibblize(_ track: [UInt8], track number: Int) -> [Int: [UInt8]] {
        var found: [Int: [UInt8]] = [:]
        for field in dataFields(track, track: number) where found[field.sector] == nil {
            if let bytes = decode62(field.nibbles) { found[field.sector] = bytes }
        }
        return found
    }

    /// The data fields of a nibble track, in order round it: for each
    /// address field (D5 AA 96) of this track with a good checksum, the 343
    /// nibbles after the data field's prologue (D5 AA AD) within the next 64
    /// nibbles, and where on the track they start.  The track is read twice
    /// round, so a field across its end is found too (`start` + 343 may
    /// pass the track's end).
    static func dataFields(_ track: [UInt8], track number: Int) -> [(sector: Int, start: Int, nibbles: ArraySlice<UInt8>)] {
        let n = track.count
        let ring = track + track
        func decode44(_ i: Int) -> UInt8 { (ring[i] << 1 | 1) & ring[i + 1] }
        var fields: [(sector: Int, start: Int, nibbles: ArraySlice<UInt8>)] = []
        var i = 0
        while i < n {
            defer { i += 1 }
            guard ring[i] == 0xD5, ring[i + 1] == 0xAA, ring[i + 2] == 0x96 else { continue }
            let (v, t, s, c) = (decode44(i + 3), decode44(i + 5), decode44(i + 7), decode44(i + 9))
            guard v ^ t ^ s == c, Int(t) == number, s < 16 else { continue }
            var j = i + 11
            while j < i + 75, !(ring[j] == 0xD5 && ring[j + 1] == 0xAA && ring[j + 2] == 0xAD) { j += 1 }
            guard j < i + 75, j + 3 + 343 <= ring.count else { continue }
            fields.append((Int(s), j + 3, ring[j + 3 ..< j + 3 + 343]))
        }
        return fields
    }

    /// Writes physical sector `physical` of track `track` as the Disk II
    /// would: the data field the sector is read from (`denibblize`: the
    /// first that reads, else the first there is) gets `bytes`, 6-and-2
    /// encoded, each nibble 8 bits long.  For a program's own RWTS replaced
    /// by native code (`DiskSectors`).  False if the disk is write protected
    /// or the track has no such sector: nothing is written.
    mutating func write(sector bytes: [UInt8], track: Int, physical: Int) -> Bool {
        guard !isWriteProtected, bytes.count == DiskImage.sectorSize, (0 ..< DiskImage.tracks).contains(track),
              let index = trackMap[4 * track] else { return false }
        let fields = DiskImage.dataFields(nibbles[index], track: track).filter { $0.sector == physical }
        guard let field = fields.first(where: { DiskImage.decode62($0.nibbles) != nil }) ?? fields.first else { return false }
        let count = nibbles[index].count
        for (k, nibble) in DiskImage.encode62(bytes[...]).enumerated() {
            let p = (field.start + k) % count
            nibbles[index][p] = nibble
            if format == .woz { bitLengths[index][p] = 8 }
        }
        dirtyTracks.insert(index)
        return true
    }
}

/// For a saved state (`Apple2Machine.State`): the image as it is, with what
/// was written to it, still to be saved; the tracks as `Data`.  An image
/// whose tracks don't add up is refused.
extension DiskImage: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, format, isWriteProtected, nibbles, trackMap, dirtyTracks, sectorData, woz, bitLengths, bitTiming
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        format = try c.decode(Format.self, forKey: .format)
        isWriteProtected = try c.decode(Bool.self, forKey: .isWriteProtected)
        nibbles = try c.decode([Data].self, forKey: .nibbles).map { [UInt8]($0) }
        trackMap = try c.decode([Int].self, forKey: .trackMap).map { $0 < 0 ? nil : $0 }
        dirtyTracks = Set(try c.decode([Int].self, forKey: .dirtyTracks))
        sectorData = [UInt8](try c.decode(Data.self, forKey: .sectorData))
        woz = try c.decodeIfPresent(WOZ.self, forKey: .woz)
        bitLengths = try c.decode([Data].self, forKey: .bitLengths).map { [UInt8]($0) }
        bitTiming = try c.decode(Int.self, forKey: .bitTiming)
        let tracks = nibbles.indices
        guard trackMap.count == DiskImage.quarterTracks,
              trackMap.allSatisfy({ $0.map { tracks.contains($0) && !nibbles[$0].isEmpty } ?? true }),
              dirtyTracks.allSatisfy(tracks.contains), bitTiming > 0,
              format != .woz || woz != nil && bitLengths.map(\.count) == nibbles.map(\.count),
              format != .dos && format != .prodos || sectorData.count == DiskImage.sectorImageSize
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "a damaged disk image"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(format, forKey: .format)
        try c.encode(isWriteProtected, forKey: .isWriteProtected)
        try c.encode(nibbles.map { Data($0) }, forKey: .nibbles)
        try c.encode(trackMap.map { $0 ?? -1 }, forKey: .trackMap)
        try c.encode(dirtyTracks.sorted(), forKey: .dirtyTracks)
        try c.encode(Data(sectorData), forKey: .sectorData)
        try c.encodeIfPresent(woz, forKey: .woz)
        try c.encode(bitLengths.map { Data($0) }, forKey: .bitLengths)
        try c.encode(bitTiming, forKey: .bitTiming)
    }
}

/// Where the sectors of a track are in a 140K image.
nonisolated struct SectorOrder {
    /// By physical sector (the number in its address field): the image's
    /// sector, the 256-byte slot of the track in the file.
    let imageSector: [UInt8]

    /// DOS 3.3 order (.do, most .dsk): file sector = DOS logical sector.
    static let dos = SectorOrder(imageSector: [0x0, 0x7, 0xE, 0x6, 0xD, 0x5, 0xC, 0x4, 0xB, 0x3, 0xA, 0x2, 0x9, 0x1, 0x8, 0xF])
    /// ProDOS order (.po): file sectors 2k, 2k+1 = block k of the track.
    static let prodos = SectorOrder(imageSector: [0x0, 0x8, 0x1, 0x9, 0x2, 0xA, 0x3, 0xB, 0x4, 0xC, 0x5, 0xD, 0x6, 0xE, 0x7, 0xF])

    /// DOS 3.3's logical sector → physical sector.
    static let dosToPhysical = (0 ..< 16).map { s in dos.imageSector.firstIndex(of: UInt8(s))! }
    /// ProDOS's sector (2k, 2k+1: block k of a track) → physical sector.
    static let prodosToPhysical = [0x0, 0x2, 0x4, 0x6, 0x8, 0xA, 0xC, 0xE, 0x1, 0x3, 0x5, 0x7, 0x9, 0xB, 0xD, 0xF]

    /// The order of a 140K image named with `ext`: `.po` ProDOS, `.do`
    /// DOS, any other (`.dsk`) as `detect` finds it.
    static func detect(_ data: [UInt8], extension ext: String) -> DiskImage.Format {
        ext == "po" ? .prodos : ext == "do" ? .dos : detect(data)
    }

    /// The order of a `.dsk`: ProDOS when its block 2 is a ProDOS volume
    /// directory read in ProDOS order and isn't in DOS order, and it has no
    /// DOS 3.3 VTOC; DOS otherwise (Docs/DiskII.md).
    static func detect(_ data: [UInt8]) -> DiskImage.Format {
        if hasDOSCatalog(data) { return .dos }
        if isVolumeDirectory(data, block: 2, order: .prodos) && !isVolumeDirectory(data, block: 2, order: .dos) {
            return .prodos
        }
        return .dos
    }

    /// A DOS 3.3 VTOC at track 17 sector 0: catalog track 1-34, sector 0-15,
    /// 35 tracks of 16 sectors of 256 bytes.
    static func hasDOSCatalog(_ d: [UInt8]) -> Bool {
        let v = 17 * DiskImage.trackSize
        return (1 ... 34).contains(d[v + 1]) && d[v + 2] < 16 && d[v + 0x34] == 35 && d[v + 0x35] == 16
            && d[v + 0x36] == 0 && d[v + 0x37] == 1
    }

    /// Block `block`'s 512 bytes of a 140K image in `order`: ProDOS block k
    /// of a track is physical sectors (2k, 2k+1) under the ProDOS skew.
    static func block(_ d: [UInt8], _ block: Int, order: SectorOrder) -> [UInt8] {
        let track = block / 8, k = block % 8
        return [2 * k, 2 * k + 1].flatMap { s -> [UInt8] in
            let offset = track * DiskImage.trackSize + Int(order.imageSector[prodosToPhysical[s]]) * DiskImage.sectorSize
            return Array(d[offset ..< offset + DiskImage.sectorSize])
        }
    }

    /// A ProDOS volume directory key block: no previous block, storage type
    /// $F with a name, entries of $27 bytes, $0D a block.
    static func isVolumeDirectory(_ d: [UInt8], block n: Int, order: SectorOrder) -> Bool {
        isVolumeDirectory(block(d, n, order: order))
    }

    /// `b` (512 bytes) is a ProDOS volume directory's key block.
    static func isVolumeDirectory(_ b: [UInt8]) -> Bool {
        b[0] == 0 && b[1] == 0 && b[4] >> 4 == 0xF && b[4] & 0xF > 0 && b[0x23] == 0x27 && b[0x24] == 0x0D
    }
}

nonisolated extension SectorOrder {
    /// ProDOS's for `.prodos`, DOS's for the others.
    init(_ format: DiskImage.Format) {
        self = format == .prodos ? .prodos : .dos
    }
}
