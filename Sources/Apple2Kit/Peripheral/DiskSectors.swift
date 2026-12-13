import Foundation

/// A 140K disk by sector and by ProDOS block, as a program's own RWTS or
/// block driver reads and writes it when native code stands in for it: no
/// Disk II, no timing.  Made from any image the kit reads (`DiskImage`:
/// `.dsk`/`.do`/`.po`, `.nib`, `.woz`), its sectors decoded once
/// (`DiskImage.currentSectors`).  A sector is addressed by its track and
/// its physical sector, the number in its address field; how a program
/// numbers its sectors (DOS 3.3's or its own interleave) is the program's.
/// What is written goes into the image too, as the Disk II would have
/// written it, so `fileData()` is the disk in its file's own format.
public nonisolated struct DiskSectors {
    public static let tracks = DiskImage.tracks                     // 35
    public static let sectorsPerTrack = DiskImage.sectors           // 16
    public static let sectorSize = DiskImage.sectorSize             // 256
    public static let size = DiskImage.sectorImageSize              // 143360, a .dsk
    public static let blockSize = 2 * sectorSize                    // 512
    public static let blocks = size / blockSize                     // 280

    /// The image the sectors are read from and written to.
    public private(set) var image: DiskImage
    /// The sectors in DOS 3.3 order, as a `.dsk`/`.do` file has them,
    /// whatever the image's format; a sector that can't be read is zeros.
    public private(set) var data: [UInt8]

    /// The image's file name.
    public var name: String { image.name }
    /// The image says so (a `.woz` can): nothing can be written.
    public var isWriteProtected: Bool { image.isWriteProtected }
    /// Written since made or last saved (`fileData`).
    public var isModified: Bool { image.isModified }

    public init(_ image: DiskImage) {
        self.image = image
        let (sectors, format) = image.currentSectors()
        guard format == .prodos else {
            data = sectors
            return
        }
        var dos = [UInt8](repeating: 0, count: DiskSectors.size)
        for track in 0 ..< DiskSectors.tracks {
            for physical in 0 ..< DiskSectors.sectorsPerTrack {
                let from = track * DiskImage.trackSize + Int(SectorOrder.prodos.imageSector[physical]) * DiskSectors.sectorSize
                let to = DiskSectors.offset(track: track, physical: physical)
                dos.replaceSubrange(to ..< to + DiskSectors.sectorSize, with: sectors[from ..< from + DiskSectors.sectorSize])
            }
        }
        data = dos
    }

    /// The disk in a file's bytes (`name`'s extension tells a 140K image's
    /// sector order, as for `DiskImage`).
    public init(name: String, data: [UInt8]) throws {
        try self.init(DiskImage(name: name, data: data))
    }

    /// Where physical sector `physical` of track `track` is in `data`.
    public static func offset(track: Int, physical: Int) -> Int {
        track * DiskImage.trackSize + Int(SectorOrder.dos.imageSector[physical & 15]) * sectorSize
    }

    /// Where ProDOS block `n`'s two halves are in `data`: on track n / 8,
    /// two physical sectors as ProDOS interleaves them (block 0: 0 and 2,
    /// block 1: 4 and 6 … block 4: 1 and 3 …).
    public static func offsets(block n: Int) -> [Int] {
        let k = n % 8 * 2
        return [k, k + 1].map { offset(track: n / 8, physical: SectorOrder.prodosToPhysical[$0]) }
    }

    /// Physical sector `physical` of track `track`.
    public func sector(track: Int, physical: Int) -> ArraySlice<UInt8> {
        let offset = DiskSectors.offset(track: track, physical: physical)
        return data[offset ..< offset + DiskSectors.sectorSize]
    }

    /// Writes physical sector `physical` of track `track` (256 bytes).
    /// False if the disk is write protected or has no such sector (a track
    /// not formatted, a sector the image lacks): nothing is written.
    @discardableResult
    public mutating func write<C: Collection<UInt8>>(_ bytes: C, track: Int, physical: Int) -> Bool {
        let bytes = Array(bytes)
        guard (0 ..< DiskSectors.tracks).contains(track), image.write(sector: bytes, track: track, physical: physical & 15)
        else { return false }
        let offset = DiskSectors.offset(track: track, physical: physical)
        data.replaceSubrange(offset ..< offset + DiskSectors.sectorSize, with: bytes)
        return true
    }

    /// ProDOS block `n` (512 bytes).
    public func block(_ n: Int) -> [UInt8] {
        DiskSectors.offsets(block: n).flatMap { data[$0 ..< $0 + DiskSectors.sectorSize] }
    }

    /// `length` bytes of the blocks from `first` on, as a file whose blocks follow each other.
    public func read(block first: Int, length: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(length + DiskSectors.blockSize)
        var n = first
        while out.count < length, n < DiskSectors.blocks {
            out += block(n)
            n += 1
        }
        return Array(out.prefix(length))
    }

    /// Writes ProDOS block `n` (512 bytes); false as `write(_:track:physical:)`
    /// (a half may be written).
    @discardableResult
    public mutating func write<C: Collection<UInt8>>(block n: Int, _ bytes: C) -> Bool {
        let bytes = Array(bytes)
        guard (0 ..< DiskSectors.blocks).contains(n), bytes.count == DiskSectors.blockSize else { return false }
        let k = n % 8 * 2
        return [k, k + 1].enumerated().allSatisfy { half, s in
            write(bytes[half * DiskSectors.sectorSize ..< (half + 1) * DiskSectors.sectorSize],
                  track: n / 8, physical: SectorOrder.prodosToPhysical[s])
        }
    }

    /// The disk as its file, in the image's format, with what was written
    /// (`DiskImage.fileData`).
    public mutating func fileData() -> [UInt8] {
        image.fileData()
    }
}
