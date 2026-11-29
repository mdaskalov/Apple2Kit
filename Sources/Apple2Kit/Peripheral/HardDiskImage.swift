import Foundation

/// A hard disk's image for the `HardDiskCard`: 512-byte blocks in ProDOS
/// order, block 0 first – a `.hdv` or `.po` file as it is, or the data of
/// a `.2mg` (ProDOS order) after its header.  Up to 65,535 blocks (32 MB,
/// ProDOS's largest volume); a file's bytes past its last whole block are
/// left out.
///
/// The blocks the code writes change here, and are noted (`written`) for
/// the host to put in the file (`Apple2.flushHardDisk`): a hard disk is
/// written in place, not saved as a copy like a floppy.
public nonisolated struct HardDiskImage: Sendable {
    public static let blockSize = 512
    /// ProDOS's largest volume.
    public static let maxBlocks = 0xFFFF

    public let name: String
    /// The blocks, `blockSize` bytes each.
    public internal(set) var blocks: [UInt8]
    /// Where the blocks start in the file: 0, or a `.2mg`'s header length.
    public let dataOffset: Int
    /// Writes fail (ProDOS's error $2B): a `.2mg` locked, or a file the
    /// host can't write.
    public var writeProtected: Bool
    /// The blocks written since the host last took them (`takeWritten`).
    public private(set) var written: Set<Int> = []

    /// Why a file isn't a hard disk image.
    public enum Problem: LocalizedError {
        /// Less than one block.
        case tooSmall
        /// More than `maxBlocks`.
        case tooLarge
        /// A `.2mg` whose header doesn't add up, or of another sector order.
        case not2MGProDOS

        public var errorDescription: String? {
            switch self {
            case .tooSmall: "The hard disk image is too small (not one block)."
            case .tooLarge: "The hard disk image is too large (over 32 MB)."
            case .not2MGProDOS: "The .2mg image isn't one of ProDOS-ordered blocks."
            }
        }
    }

    /// The image file `data`, named `name` (a `.2mg` by its header's "2IMG").
    public init(name: String, data: [UInt8]) throws {
        var offset = 0, length = data.count, locked = false
        if data.count >= 64, data[0 ..< 4].elementsEqual("2IMG".utf8) {
            func word(_ i: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(data[i + $1]) << (8 * $1) } }
            (offset, length, locked) = (word(24), word(28), word(16) & 1 << 31 != 0)
            guard word(12) == 1, offset >= 64, offset + length <= data.count else { throw Problem.not2MGProDOS }
        }
        let count = length / Self.blockSize
        guard count >= 1 else { throw Problem.tooSmall }
        guard count <= Self.maxBlocks else { throw Problem.tooLarge }
        self.name = name
        blocks = Array(data[offset ..< offset + count * Self.blockSize])
        dataOffset = offset
        writeProtected = locked
    }

    /// A hard disk never formatted: `blocks` blocks of zeros (1 to
    /// `maxBlocks`), for a formatter – ProDOS's FORMAT call, then the volume
    /// written.  Its file (`.hdv`) is the blocks: `blocks` from the start.
    public static func blank(name: String = "Untitled.hdv", blocks: Int) -> HardDiskImage {
        precondition((1 ... maxBlocks).contains(blocks), "1-\(maxBlocks) blocks")
        return try! HardDiskImage(name: name, data: [UInt8](repeating: 0, count: blocks * blockSize))
    }

    /// The sizes a blank hard disk is made in (`blank`): 32 MB (ProDOS's
    /// largest volume), 16 MB, 5 MB (a ProFile's), 800 KB (a 3.5" disk's).
    public static let blankSizes: [(name: String, blocks: Int)] = [
        ("32 MB", maxBlocks), ("16 MB", 32768), ("5 MB", 9728), ("800 KB", 1600),
    ]

    public var blockCount: Int { blocks.count / Self.blockSize }

    /// Block `n`'s bytes.
    public func block(_ n: Int) -> ArraySlice<UInt8> {
        blocks[n * Self.blockSize ..< (n + 1) * Self.blockSize]
    }

    /// Block `n` written with `bytes` (`blockSize` of them).
    mutating func write(block n: Int, _ bytes: [UInt8]) {
        blocks.replaceSubrange(n * Self.blockSize ..< (n + 1) * Self.blockSize, with: bytes)
        written.insert(n)
    }

    /// The blocks written since the last call, in order; from now on none.
    public mutating func takeWritten() -> [Int] {
        defer { written = [] }
        return written.sorted()
    }
}
