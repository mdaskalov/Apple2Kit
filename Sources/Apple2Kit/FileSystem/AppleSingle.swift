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
/// type), 8 the file's dates (created, modified: seconds from 2000-01-01
/// GMT, signed; $80000000 none), 11 version 2's ProDOS file info (access,
/// type, aux type).  The others are skipped.  `bytes` writes version 2
/// with entries 3, 8, 11, 2 and 1, as far as the file has them.
public nonisolated struct AppleSingle: Equatable, Sendable {
    /// The name the file had (the Real Name entry), nil without one.
    public var name: String?
    /// ProDOS's file type, aux type and access, nil without a ProDOS file info entry.
    public var fileType: UInt8?
    public var auxType: UInt16?
    public var access: UInt8?
    /// The File Dates Info entry's creation and modification dates, nil without them.
    public var created: Date?
    public var modified: Date?
    /// The data fork, empty without one.
    public var data: [UInt8] = []
    /// The resource fork, nil without one.
    public var resourceFork: [UInt8]?

    public init(name: String? = nil, fileType: UInt8? = nil, auxType: UInt16? = nil, access: UInt8? = nil,
                created: Date? = nil, modified: Date? = nil, data: [UInt8] = [], resourceFork: [UInt8]? = nil) {
        self.name = name
        self.fileType = fileType
        self.auxType = auxType
        self.access = access
        self.created = created
        self.modified = modified
        self.data = data
        self.resourceFork = resourceFork
    }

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
            case 8 where length >= 8:
                created = Self.date(Self.long(entry, 0))
                modified = Self.date(Self.long(entry, 4))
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

    /// The file as AppleSingle's version 2 (home file system zeros): its
    /// real name (ASCII), dates, ProDOS file info (access $C3 if not
    /// given), resource fork and data fork, the ones it has; the data fork always.
    public var bytes: [UInt8] {
        func long(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(v >> $0 & 0xFF) } }
        var entries: [(id: UInt32, bytes: [UInt8])] = []
        if let name { entries.append((3, name.unicodeScalars.map { $0.isASCII ? UInt8($0.value) : 0x3F })) }
        if created != nil || modified != nil {
            entries.append((8, long(Self.seconds(created)) + long(Self.seconds(modified)) + long(0x8000_0000) + long(0x8000_0000)))
        }
        if let fileType {
            let access = UInt16(access ?? 0xC3)
            entries.append((11, [UInt8(access >> 8), UInt8(access & 0xFF), 0, fileType] + long(UInt32(auxType ?? 0))))
        }
        if let resourceFork { entries.append((2, resourceFork)) }
        entries.append((1, data))
        var out = long(0x0005_1600) + long(0x0002_0000) + [UInt8](repeating: 0, count: 16)
        out += [UInt8(entries.count >> 8), UInt8(entries.count & 0xFF)]
        var offset = Self.headerSize + entries.count * 12
        for entry in entries {
            out += long(entry.id) + long(UInt32(offset)) + long(UInt32(entry.bytes.count))
            offset += entry.bytes.count
        }
        return entries.reduce(out) { $0 + $1.bytes }
    }

    /// AppleSingle's dates: seconds from 2000-01-01 00:00 GMT.
    private static let epoch = Date(timeIntervalSinceReferenceDate: -366 * 86400)       // 2000 a leap year

    private static func date(_ seconds: UInt32) -> Date? {
        seconds == 0x8000_0000 ? nil : epoch.addingTimeInterval(TimeInterval(Int32(bitPattern: seconds)))
    }

    private static func seconds(_ date: Date?) -> UInt32 {
        guard let date else { return 0x8000_0000 }
        let s = date.timeIntervalSince(epoch).rounded(.down)
        return s > -0x7FFF_FFFF && s < 0x7FFF_FFFF ? UInt32(bitPattern: Int32(s)) : 0x8000_0000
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
