import Foundation

/// A file in AppleSingle form: Apple's header with the file's parts after
/// it, as cc65 writes an Apple II program (`cl65 -t apple2enh hello.c`).
/// Read as Apple's File Type Note for $E0/$0001 describes it, versions 1
/// and 2; every number high byte first:
///
/// | Offset | |
/// |---|---|
/// | 0 | $00051600, the magic number |
/// | 4 | the version, $00010000 or $00020000 |
/// | 8 | 16 bytes: the home file system (version 1: `ProDOS`, padded with spaces); zeros in version 2 |
/// | 24 | how many entries (2 bytes), then each one's ID, offset and length (4 bytes each) |
///
/// The entries read: 1 the data fork, 2 the resource fork, 3 the real
/// name, 7 version 1's file info (from ProDOS: dates, access, type, aux
/// type), 11 version 2's ProDOS file info (access, type, aux type).  The
/// others are skipped.
public nonisolated struct AppleSingle: Equatable, Sendable {
    /// The name the file had (the Real Name entry), nil without one.
    public var name: String?
    /// ProDOS's file type, aux type and access, nil without a ProDOS file info entry.
    public var fileType: UInt8?
    public var auxType: UInt16?
    public var access: UInt8?
    /// The data fork, empty without one.
    public var data: [UInt8] = []
    /// The resource fork, nil without one.
    public var resourceFork: [UInt8]?

    /// The header before the entries' descriptors.
    static let headerSize = 26

    /// The file in `bytes`; nil if they aren't an AppleSingle file, or an
    /// entry goes past their end.
    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.headerSize, Self.isAppleSingle(bytes) else { return nil }
        let count = Int(Self.word(bytes, 24))
        guard Self.headerSize + count * 12 <= bytes.count else { return nil }
        let home = String(decoding: bytes[8 ..< 24], as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        let prodos = Self.long(bytes, 4) == 0x0001_0000 && home == "ProDOS"
        for i in 0 ..< count {
            let at = Self.headerSize + i * 12
            let id = Self.long(bytes, at)
            let offset = Int(Self.long(bytes, at + 4)), length = Int(Self.long(bytes, at + 8))
            guard offset + length <= bytes.count else { return nil }
            let entry = Array(bytes[offset ..< offset + length])
            switch id {
            case 1: data = entry
            case 2: resourceFork = entry
            case 3:
                let text = String(decoding: entry.map { $0 & 0x7F }, as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
                name = text.isEmpty ? nil : text
            case 7 where prodos && length >= 16: readInfo(entry, at: 8)
            case 11 where length >= 8: readInfo(entry, at: 0)
            default: break
            }
        }
    }

    /// The file at `url`; nil if it isn't an AppleSingle file (only its
    /// first bytes read then) or can't be read.
    public init?(contentsOf url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 8), Self.isAppleSingle([UInt8](start)),
              let rest = try? handle.readToEnd()
        else { return nil }
        self.init([UInt8](start) + [UInt8](rest))
    }

    /// The first bytes of a file are AppleSingle's: its magic number and version 1 or 2.
    public static func isAppleSingle(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 8 && long(bytes, 0) == 0x0005_1600 && [0x0001_0000, 0x0002_0000].contains(long(bytes, 4))
    }

    /// Locked, as ProDOS has it: the access without its write bit ($02).
    public var isLocked: Bool { access.map { $0 & 0x02 == 0 } ?? false }

    /// Access, file type and aux type from `at` in a ProDOS file info entry
    /// (a word, a word, a long: only their low bytes are ProDOS 8's).
    private mutating func readInfo(_ entry: [UInt8], at: Int) {
        access = UInt8(Self.word(entry, at) & 0xFF)
        fileType = UInt8(Self.word(entry, at + 2) & 0xFF)
        auxType = UInt16(Self.long(entry, at + 4) & 0xFFFF)
    }

    private static func word(_ b: [UInt8], _ at: Int) -> UInt16 {
        UInt16(b[at]) << 8 | UInt16(b[at + 1])
    }

    private static func long(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(word(b, at)) << 16 | UInt32(word(b, at + 2))
    }
}
