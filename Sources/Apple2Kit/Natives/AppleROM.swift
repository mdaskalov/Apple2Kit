import CryptoKit
import Foundation

/// The places in the ROM a host's natives use: the monitor's and
/// Applesoft's, the same in the ][+, //e and enhanced //e ROMs (a
/// `SharedSymbolMap`, Docs/Natives.md).  `cpu.withRAM(AppleROM.map) { m in
/// m.txttab }`; a routine with a fingerprint is checked (`matches(in:)`)
/// before Swift stands in for it or runs it: a program may have the
/// language card's RAM there.  The ]['s ROM (Integer BASIC) has none of
/// Applesoft's.
public nonisolated final class AppleROM: SharedSymbolMap {
    public static let map = AppleROM()

    // MARK: zero page

    /// The text window's width: 40, or 80 with the //e's 80-column firmware.
    public let wndwdth = Byte(0x21)
    /// The prompt character GETLN prints (`]` in Applesoft).
    public let prompt = Byte(0x33)
    /// The output and input hooks: COUT and RDKEY go through them; DOS
    /// and ProDOS's BASIC.SYSTEM point them at their own code.
    public let csw = Word(0x36)
    public let ksw = Word(0x38)
    /// Where the program starts ($0801), where its variables start (just after it), HIMEM.
    public let txttab = Word(0x67)
    public let vartab = Word(0x69)
    public let memsize = Word(0x73)
    /// The line number running ($FFxx: none, a line typed at ]).
    public let curlin = Word(0x75)
    /// The program's end, as the line editor keeps it.
    public let prgend = Word(0xAF)
    /// CHRGET's pointer in the line it reads.
    public let txtptr = Word(0xB8)
    /// Bit 7: ONERR GOTO is on.
    public let errflg = Byte(0xD8)

    // MARK: tables

    /// The line GETLN reads, and PARSE tokenizes in place.
    public let inputBuffer = Table(0x0200)
    /// The errors' messages, each ending in a character with bit 7 set
    /// (ERROR prints from `errorMessages[X]`).  In the ROM: read it with
    /// `peek`, not `RAM` (see `matches(in:)`).
    public let errorMessages = Table(0xD260)
    /// The keywords, token $80 (END) to $EA (MID$), each ending in a
    /// character with bit 7 set, a 0 after the last.  In the ROM: `peek`.
    public let tokenNames = Table(0xD0D0)

    // MARK: Applesoft

    /// ERROR: X the message's offset; prints `?message ERROR [IN line]`, then RESTART.
    public let error = Routine(0xD412, code: 0xD412 ..< 0xD43C, md5: "e6dd8cf1b01d4102e2cd2c5143fb2557")
    /// RESTART, the ] loop.
    public let restart = Routine(0xD43C, code: 0xD43C ..< 0xD45C, md5: "527d28ac3775cf0c9ba51c3ed79ddb1b")
    /// In RESTART, just after INLIN: the line, ASCII, a 0 after it, at
    /// `inputBuffer`; A 0, X $FF, Y $01 (TXTPTR's $01FF).
    public let restartLineRead = Routine(0xD444)
    /// In RESTART, an unnumbered line tokenized: JMP $D805 runs it.
    public let restartExecute = Routine(0xD459)
    /// INLIN: GETLN with the prompt in X, the line made ASCII.
    public let inlin = Routine(0xD52E)
    /// PARSE: the line at TXTPTR tokenized, from `inputBuffer` on, a 0
    /// after it; the ][+'s and the //e's, and the enhanced //e's (it takes
    /// lower case).
    public let parse = Routine(0xD559, code: 0xD559 ..< 0xD61A, md5: "ee86a225b5e912af2f3c45e3b4f2dd97")
    public let parseEnhanced = Routine(0xD559, code: 0xD559 ..< 0xD61A, md5: "724e5694b9fd916e442de8270d393e7b")
    /// LINGET: the line number at TXTPTR (CHRGET's character in A, carry
    /// clear for a digit) into LINNUM; over 63999 ?SYNTAX ERROR.
    public let linget = Routine(0xDA0C, code: 0xDA0B ..< 0xDA46, md5: "b890cd5d1790a96e2920d69d57ad864d")
    /// CHRGET (copied to zero page at the start): the next character at TXTPTR, carry clear for a digit.
    public let chrget = Routine(0x00B1)
    /// The line number LINGET read.
    public let linnum = Word(0x50)
    /// SCRTCH, NEW: no program, then CLEAR; returns.
    public let scrtch = Routine(0xD64B, code: 0xD64B ..< 0xD665, md5: "1122e83f628a30c65291edab0a896744")

    // MARK: the monitor

    /// BELL1: the beep (WAIT $40, then 192 clicks).
    public let bell1 = Routine(0xFBDD, code: 0xFBDD ..< 0xFBF0, md5: "9a2f7522d847c6d363e6ee5b4896ac58")
    /// RDKEY: a key, the cursor shown while it waits (through KSW).
    public let rdkey = Routine(0xFD0C)
    /// COUT: JMP (CSW).
    public let cout = Routine(0xFDED)
    /// IORTS: an RTS (output sent nowhere).
    public let iorts = Routine(0xFF58)
}

public nonisolated extension Routine {
    /// Whether the CPU reads the routine's code where it is (its
    /// fingerprint, `Code`); false: none.  Not `matches(cpu.mem)` for the
    /// ROM: with the language card's RAM write-enabled (the ][+ after a
    /// RESET) $D000-$FFFF read the ROM, but `cpu.mem` holds the card's RAM.
    func matches(in m: Apple2Machine) -> Bool {
        guard let code else { return false }
        let bytes = code.ranges.flatMap { $0.map { m.peek(UInt16($0)) } }
        return Insecure.MD5.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == code.md5
    }
}
