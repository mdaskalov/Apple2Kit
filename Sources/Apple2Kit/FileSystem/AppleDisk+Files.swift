import Foundation

/// A disk's files as a Mac's (or an iPad's) files, in a folder the host
/// may write in – in its sandbox or out of it, as it likes:
///
/// | On the disk | File |
/// |---|---|
/// | B, BIN | `NAME#06XXXX.bin`, XXXX the load address (`Apple2.loadAddress(in:)`) |
/// | A, BAS | `NAME.bas`, the program as text (`Applesoft.listing(program:)`) |
/// | T, TXT (sequential) | `NAME.txt`: ASCII, lines ending in LF; a name with an extension too (`CLOCK.S.txt`) |
/// | ProDOS directory | a folder, its files in it |
/// | anything else | `NAME#TTAAAA.bin` (CiderPress's tag: type, aux type), the bytes as they are |
///
/// A name the same as another's (in any case) gets a number: `HELLO 2.bas`.
/// A locked file (DOS 3.3) or one not to be written (ProDOS's access) is
/// read-only (`r--r--r--`); a ProDOS file has its modification date.
public nonisolated extension AppleDisk {
    /// The disk's files in a new folder in `parent`, named after the disk:
    /// its ProDOS volume's name, else the image's without its extension
    /// (`NAME 2` if `parent` has one).  The folder, and how many files are
    /// in it (not counting directories).  Nothing is left when it fails.
    func extract(into parent: URL) throws -> (folder: URL, files: Int) {
        let name = Self.fileName(volumeName ?? (self.name as NSString).deletingPathExtension)
        let taken = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        var names = Set(taken.map { $0.lowercased() })
        let folder = parent.appending(path: Self.unique(name, taken: &names))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            return (folder, try Self.write(files, to: folder))
        } catch {
            try? Self.removeExtracted(folder)
            throw error
        }
    }

    /// A folder `extract(into:)` made deleted, its read-only files too.
    static func removeExtracted(_ folder: URL) throws {
        makeRemovable(folder)
        try FileManager.default.removeItem(at: folder)
    }

    /// Files 0644, folders 0755: a folder without its x bit can't be
    /// looked in, nor what is in it deleted (in the Files app neither).
    /// The folder's own mode first, then what is in it (an enumerator
    /// reads a folder before its mode is put right).
    private static func makeRemovable(_ url: URL) {
        let fm = FileManager.default
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        try? fm.setAttributes([.posixPermissions: isFolder ? 0o755 : 0o644], ofItemAtPath: url.path)
        guard isFolder else { return }
        for item in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            makeRemovable(item)
        }
    }

    /// `files` written in `folder`; how many (not counting directories).
    private static func write(_ files: [File], to folder: URL) throws -> Int {
        let planned = files.map { file -> (name: String, bytes: [UInt8]?) in
            switch file.content {
            case .directory: (fileName(file.name), nil)
            case .data: file.macFile!
            }
        }
        // The names as they are on the disk first, then the ones made here:
        // the folder HELLO.BAS keeps its name, the program HELLO is HELLO 2.bas.
        var names = [String](repeating: "", count: files.count)
        var taken = Set<String>()
        for asIs in [true, false] {
            for (i, file) in files.enumerated() where (planned[i].name == fileName(file.name)) == asIs {
                names[i] = unique(planned[i].name, taken: &taken)
            }
        }
        var count = 0
        let fm = FileManager.default
        for (i, file) in files.enumerated() {
            let url = folder.appending(path: names[i])
            switch file.content {
            case .directory(let inside):
                try fm.createDirectory(at: url, withIntermediateDirectories: false)
                count += try write(inside, to: url)
            case .data:
                try Data(planned[i].bytes ?? []).write(to: url)
                if file.locked { try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path) }
                count += 1
            }
            if let date = file.modified {
                try? fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path)
            }
        }
        return count
    }

    /// An Apple's file name as a Mac's: `/` as `:` (the Finder shows it as `/`), nothing empty.
    static func fileName(_ name: String) -> String {
        let n = name.replacingOccurrences(of: "/", with: ":").trimmingCharacters(in: .whitespaces)
        return n.isEmpty || n == "." || n == ".." ? "UNTITLED" : n
    }

    /// `name`, or `name 2`, `name 3`… if `taken` has it (in lower case);
    /// then `taken` has it.  The number goes before the CiderPress tag and
    /// the extension given here (`PROG 2#061000.bin`, `DATA 2#F10000.bin`,
    /// `HELLO 2.bas`), so the tag stays where CiderPress and `BRUN` look for it.
    private static func unique(_ name: String, taken: inout Set<String>) -> String {
        var base = name, suffix = ""
        let ext = (name as NSString).pathExtension
        if ["bin", "bas", "txt"].contains(ext.lowercased()) {
            base = (name as NSString).deletingPathExtension
            suffix = "." + ext
        }
        if let tag = base.firstMatch(of: #/#[0-9A-Fa-f]{6}$/#) {
            suffix = base[tag.range] + suffix
            base = String(base[..<tag.range.lowerBound])
        }
        var candidate = name, n = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(n)\(suffix)"
            n += 1
        }
        taken.insert(candidate.lowercased())
        return candidate
    }
}

public nonisolated extension AppleDisk.File {
    /// The file's name and bytes as a Mac's (the table at `AppleDisk`'s
    /// `extract(into:)`); nil: a directory.
    var macFile: (name: String, bytes: [UInt8])? {
        guard case .data(let data) = content else { return nil }
        let name = AppleDisk.fileName(self.name)
        switch type {
        case 0x06:
            return (name + String(format: "#06%04X.bin", aux), data)
        case 0xFC:
            return (name + ".bas", Array(Applesoft.listing(program: data).map { $0 + "\n" }.joined().utf8))
        case 0x04 where aux == 0:
            return (name + ".txt", data.compactMap { b in
                let c = b & 0x7F
                return c == 0x0D ? 0x0A : c == 0 ? nil : c
            })
        default:
            return (name + String(format: "#%02X%04X.bin", type, aux), data)
        }
    }
}
