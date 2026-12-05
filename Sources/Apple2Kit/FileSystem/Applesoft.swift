import Foundation

/// Applesoft's programs as text and back: a tokenized program (in memory,
/// or a disk's A or BAS file) listed a line each (`10 PRINT "HI"`), a line
/// tokenized as PARSE does it.  The keywords are the ROM's (the same in
/// the ][+, //e and enhanced //e: `keywords`).
public nonisolated enum Applesoft {
    /// The keywords, token $80 (END) to $EA (MID$): the ROM's table at
    /// $D0D0 (`AppleROM.tokenNames`).
    public static let keywords = [
        "END", "FOR", "NEXT", "DATA", "INPUT", "DEL", "DIM", "READ",                        // $80
        "GR", "TEXT", "PR#", "IN#", "CALL", "PLOT", "HLIN", "VLIN",                          // $88
        "HGR2", "HGR", "HCOLOR=", "HPLOT", "DRAW", "XDRAW", "HTAB", "HOME",                  // $90
        "ROT=", "SCALE=", "SHLOAD", "TRACE", "NOTRACE", "NORMAL", "INVERSE", "FLASH",        // $98
        "COLOR=", "POP", "VTAB", "HIMEM:", "LOMEM:", "ONERR", "RESUME", "RECALL",            // $A0
        "STORE", "SPEED=", "LET", "GOTO", "RUN", "IF", "RESTORE", "&",                       // $A8
        "GOSUB", "RETURN", "REM", "STOP", "ON", "WAIT", "LOAD", "SAVE",                      // $B0
        "DEF", "POKE", "PRINT", "CONT", "LIST", "CLEAR", "GET", "NEW",                       // $B8
        "TAB(", "TO", "FN", "SPC(", "THEN", "AT", "NOT", "STEP",                             // $C0
        "+", "-", "*", "/", "^", "AND", "OR", ">",                                           // $C8
        "=", "<", "SGN", "INT", "ABS", "USR", "FRE", "SCRN(",                                // $D0
        "PDL", "POS", "SQR", "RND", "LOG", "EXP", "COS", "SIN",                              // $D8
        "TAN", "ATN", "PEEK", "LEN", "STR$", "VAL", "ASC", "CHR$",                           // $E0
        "LEFT$", "RIGHT$", "MID$",                                                           // $E8
    ]

    /// Tokens a host writes into a line or looks for in one.
    public nonisolated enum Token {
        public static let data: UInt8 = 0x83, rem: UInt8 = 0xB2, print: UInt8 = 0xBA
        public static let run: UInt8 = 0xAC, clear: UInt8 = 0xBD, at: UInt8 = 0xC5
        /// The statements are $80 (END) to $BF (NEW); `=` is $D0.
        public static let statements: ClosedRange<UInt8> = 0x80 ... 0xBF
        public static let equals: UInt8 = 0xD0
    }

    // MARK: listing

    /// A tokenized program as DOS and ProDOS keep it (a disk's A or BAS
    /// file, DOS's without its length) as text, as `listing(of:)` gives it:
    /// line after line up to a 0 link (not by the links, which are where it
    /// was saved from).
    public static func listing(program bytes: [UInt8]) -> [String] {
        var lines: [String] = []
        var i = 0
        while i + 4 <= bytes.count, bytes[i] != 0 || bytes[i + 1] != 0 {
            var end = i + 4
            while end < bytes.count, bytes[end] != 0 { end += 1 }
            lines.append(line(Int(bytes[i + 2]) | Int(bytes[i + 3]) << 8, Array(bytes[i + 4 ..< end])))
            i = end + 1
        }
        return lines
    }

    /// The program in `m`'s memory as text, a line each, by its links from
    /// TXTTAB.  Nil: Applesoft isn't in the ROM's place.  See `line`.
    public static func listing(of m: Apple2Machine) -> [String]? {
        let rom = AppleROM.map
        guard rom.restart.matches(in: m) else { return nil }
        return m.cpu.withRAM(rom) { ram in
            var lines: [String] = []
            var link = ram.txttab
            // a link back, or past HIMEM: not a program (any more)
            while link > 0 && link + 4 < ram.memsize && lines.count < 0x8000 {
                let next = Int(ram[link]) | Int(ram[link + 1]) << 8
                guard next != 0 else { break }
                var end = link + 4
                while end < ram.memsize, ram[end] != 0 { end += 1 }
                lines.append(line(Int(ram[link + 2]) | Int(ram[link + 3]) << 8, (link + 4 ..< end).map { ram[$0] }))
                guard next > link else { break }
                link = next
            }
            return lines
        }
    }

    /// Line `number` as text, its tokens spelled out, so that typing it in
    /// tokenizes it as it was.  PARSE kept no spaces outside quotes, REM
    /// and DATA; a keyword gets one before it after a name, a number, a
    /// quote or a `)`, and one after it before a name, a number or a quote
    /// – none after REM and DATA (what follows them is kept as typed,
    /// spaces too).
    public static func line(_ number: Int, _ body: [UInt8]) -> String {
        var text = Array(String(number).utf8) + [0x20]
        for (i, b) in body.enumerated() {
            // INLIN's characters are ASCII: the rest are tokens
            guard b >= 0x80, Int(b - 0x80) < keywords.count else {
                text.append(b)
                continue
            }
            let name = Array(keywords[Int(b - 0x80)].utf8)
            let word = name.first.map(isWordChar) ?? false
            if word, let last = text.last, isWordChar(last) || last == UInt8(ascii: "\"") || last == UInt8(ascii: ")") {
                text.append(0x20)
            }
            text += name
            // a word before a name, a number or a quote: a space (not DATA's, REM's: their text as it is)
            if isWordChar(name.last ?? 0), b != Token.rem, b != Token.data, i + 1 < body.count,
               isWordChar(body[i + 1]) || body[i + 1] == UInt8(ascii: "\"") {
                text.append(0x20)
            }
        }
        return String(decoding: text, as: UTF8.self)
    }

    /// A letter, a digit, `$`, `%` or `.`: part of a name, a number or a keyword.
    private static func isWordChar(_ c: UInt8) -> Bool {
        (0x41 ... 0x5A).contains(c) || (0x61 ... 0x7A).contains(c) || (0x30 ... 0x39).contains(c)
            || c == UInt8(ascii: "$") || c == UInt8(ascii: "%") || c == UInt8(ascii: ".")
    }

    /// A program's text as its lines, as typing them in gives them to
    /// Applesoft: in capitals with `capitals` (the ][+, caps lock), else
    /// the keywords and names in capitals – outside quotes – so they are
    /// tokenized (the enhanced //e's GETLN does that too).
    public static func lines(ofText text: String, capitals: Bool) -> [String] {
        text.split(whereSeparator: \.isNewline).map { line in
            if capitals { return line.uppercased() }
            var quoted = false
            return String(line.map { c -> Character in
                if c == "\"" { quoted.toggle() }
                return quoted ? c : Character(c.uppercased())
            })
        }
    }

    // MARK: tokenizing

    /// PARSE in Swift: the keywords as tokens (the first in the table that
    /// matches, spaces skipped in it too; `AT` not before N or O), `?` as
    /// PRINT, the spaces left out; quotes, digits, `:` and `;` as they are,
    /// and what follows REM, DATA up to a `:`.  `line` is ASCII, as INLIN
    /// leaves it (keywords in capitals).
    public static func tokenize(_ line: [UInt8]) -> [UInt8] {
        let space = UInt8(ascii: " "), quote = UInt8(ascii: "\""), colon = UInt8(ascii: ":")

        /// The keyword at `i`: its token and where the line goes on after it.
        func keyword(at i: Int) -> (UInt8, Int)? {
            for (n, word) in keywordBytes.enumerated() {
                var j = i, k = 0
                while k < word.count, j < line.count {
                    if line[j] == space { j += 1; continue }
                    guard line[j] == word[k] else { break }
                    j += 1; k += 1
                }
                guard k == word.count else { continue }
                let t = UInt8(0x80 + n)
                if t == Token.at, j < line.count, line[j] == UInt8(ascii: "N") || line[j] == UInt8(ascii: "O") { continue }
                return (t, j)
            }
            return nil
        }

        var out: [UInt8] = [], i = 0, inData = false
        while i < line.count {
            let c = line[i]
            if c == space { i += 1; continue }
            if c == quote {
                let end = line[(i + 1)...].firstIndex(of: quote).map { $0 + 1 } ?? line.count
                out += line[i ..< end]
                i = end
                continue
            }
            if inData || (UInt8(ascii: "0") ... UInt8(ascii: ";")).contains(c) {
                if c == colon { inData = false }
                out.append(c)
                i += 1
            } else if c == UInt8(ascii: "?") {
                out.append(Token.print)
                i += 1
            } else if let (t, next) = keyword(at: i) {
                out.append(t)
                i = next
                if t == Token.rem { out += line[i...]; break }
                if t == Token.data { inData = true }
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    private static let keywordBytes = keywords.map { Array($0.utf8) }

    // MARK: the ROM's

    /// The keywords in `m`'s ROM, token $80 first; nil: not Applesoft's table.
    static func keywords(in m: Apple2Machine) -> [String]? {
        let rom = AppleROM.map
        var names: [String] = [], name: [UInt8] = []
        for address in rom.tokenNames.address ..< rom.errorMessages.address {
            let b = m.peek(UInt16(address))
            if b == 0 { break }
            name.append(b & 0x7F)
            if b & 0x80 != 0 {
                names.append(String(decoding: name, as: UTF8.self))
                name = []
            }
        }
        return names.count == keywords.count && names.first == "END" ? names : nil
    }
}
