import Foundation

/// A `.2mg` file's header: "2IMG" and 64 bytes or more, then the disk's
/// data.  `HardDiskImage` takes one of ProDOS-ordered blocks, `AppleDisk`
/// one of 140K DOS-ordered sectors too.
nonisolated struct TwoMG {
    /// The data's order: 0 DOS-ordered sectors, 1 ProDOS-ordered blocks, 2 nibbles.
    let format: Int
    /// Where the data starts in the file, and how long it is.
    let offset: Int, length: Int
    /// Not to be written (the flags' bit 31).
    let locked: Bool

    static let dosOrder = 0, prodosOrder = 1

    /// The header at the start of `data`; nil: the file isn't a `.2mg`.
    init?(_ data: [UInt8]) {
        guard data.count >= 64, data[0 ..< 4].elementsEqual("2IMG".utf8) else { return nil }
        func word(_ i: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(data[i + $1]) << (8 * $1) } }
        (format, offset, length, locked) = (word(12), word(24), word(28), word(16) & 1 << 31 != 0)
    }

    /// The data is in a file of `count` bytes, after the header.
    func fits(_ count: Int) -> Bool {
        offset >= 64 && offset + length <= count
    }
}
