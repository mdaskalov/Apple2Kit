import Foundation
import MOS6502

/// A hard disk controller in slot 7, a ProDOS block device with one drive
/// (`HardDiskImage`), always in the machine, seen by the code while
/// `Apple2Machine.hardDiskEnabled` (else the slot is empty).  Like the mouse
/// card it has no 6502 firmware or I/O switches: its ROM page has what the
/// autostart ROM's slot scan and ProDOS look for, and an RTS at the boot
/// code and at the driver, where the machine runs them (`Entry`) – a read
/// or a write of a block takes no time (Docs/HardDisk.md).
///
/// The ROM page: $Cn01 $20, $Cn03 $00, $Cn05 $03, $Cn07 $3C (a disk to
/// boot, ProDOS's block device – not a SmartPort, so the ][+ and the
/// unenhanced //e boot it too); $CnFC-$CnFD the blocks, 0 (ask STATUS);
/// $CnFE the device's bits (`deviceBits`), $CnFF the driver's offset ($0A).
public nonisolated struct HardDiskCard: Sendable {
    public static let slot = 7
    /// The card's ROM page, $C700.
    static let rom = 0xC000 | slot << 8

    /// Where the machine runs the card's code.
    public enum Entry {
        /// $Cn00: the boot, from the autostart ROM's slot scan, `C700G` or `PR#7`.
        public static let boot = UInt16(rom)
        /// $Cn0A: ProDOS's block driver, called with its parameters at $42-$47.
        public static let driver = UInt16(rom + 0x0A)
    }

    /// ProDOS's block driver: its parameters in the zero page.
    public enum Parameter {
        public static let command = 0x42, unit = 0x43, buffer = 0x44, block = 0x46
    }

    /// ProDOS's block driver: its commands ($42).
    public enum Command: UInt8, Sendable {
        case status, read, write, format
    }

    /// ProDOS's block driver: its errors (A, carry set), 0 none.
    public enum Error {
        public static let io: UInt8 = 0x27, noDevice: UInt8 = 0x28, writeProtected: UInt8 = 0x2B
    }

    /// $CnFE: the medium removable (bit 7), one volume (bits 4-5 0), and
    /// FORMAT, write, read and STATUS (bits 3-0).
    static let deviceBits: UInt8 = 0x8F

    static let romPage: [UInt8] = {
        var page = [UInt8](repeating: 0, count: 256)
        // LDX #$20, LDY #$00, LDX #$03, STX $3C: the bytes looked for at $Cn01, 03, 05, 07
        page.replaceSubrange(0 ..< 8, with: [0xA2, 0x20, 0xA0, 0x00, 0xA2, 0x03, 0x86, 0x3C])
        page[Int(Entry.driver) - rom] = 0x60       // the boot's LDX at $Cn00 never runs either: the trap's first
        page[0xFE] = deviceBits
        page[0xFF] = UInt8(Int(Entry.driver) - rom)
        return page
    }()

    /// The drive's image; nil: none (ProDOS's "no device").
    public internal(set) var image: HardDiskImage?
    /// The CPU cycle of the last read or write (a host's activity light).
    public private(set) var lastAccess: UInt64?

    public init() {}

    /// Runs the block driver as ProDOS calls it: the command, unit, buffer
    /// and block at $42-$47, the buffer read and written as the CPU's
    /// stores and loads would (the //e's banks as switched); returns the
    /// error, 0 for none.  STATUS puts the blocks in X (low) and Y (high).
    /// Drive 2 of the unit ($43 bit 7) isn't there; a buffer reaching into
    /// $C000-$CFFF fails, as the I/O switches would be thrown.
    mutating func run(_ cpu: CPU6502) -> UInt8 {
        let command = cpu.read(UInt16(Parameter.command)), unit = cpu.read(UInt16(Parameter.unit))
        let buffer = cpu.readWord(UInt16(Parameter.buffer)), block = Int(cpu.readWord(UInt16(Parameter.block)))
        guard unit & 0x80 == 0, var image else { return Error.noDevice }
        self.image = nil                        // the blocks' one owner while written: no copy of them
        defer { self.image = image }
        let size = HardDiskImage.blockSize
        let addresses = (0 ..< size).lazy.map { buffer &+ UInt16($0) }
        switch Command(rawValue: command) {
        case .status:
            cpu.x = UInt8(image.blockCount & 0xFF)
            cpu.y = UInt8(image.blockCount >> 8)
        case .read:
            guard block < image.blockCount, !addresses.contains(where: Self.isIO) else { return Error.io }
            for (address, byte) in zip(addresses, image.block(block)) { cpu.write(address, byte) }
            lastAccess = cpu.cycles
        case .write:
            guard !image.writeProtected else { return Error.writeProtected }
            guard block < image.blockCount, !addresses.contains(where: Self.isIO) else { return Error.io }
            image.write(block: block, addresses.map { cpu.read($0) })
            lastAccess = cpu.cycles
        case .format:
            // the blocks are all there already: a formatter writes the volume next
            guard !image.writeProtected else { return Error.writeProtected }
        case nil:
            return Error.io
        }
        return 0
    }

    /// The boot, as a ProDOS card's: block 0 read into $0800 (the driver's
    /// parameters left at $42-$47) and run at $0801 with X = $n0 – true;
    /// false with no image, button 0 held (as for a Disk II to boot) or a
    /// read failed: the machine goes on to the next slot.
    mutating func boot(_ cpu: CPU6502, buttonDown: Bool) -> Bool {
        guard image != nil, !buttonDown else { return false }
        for (i, byte) in [Command.read.rawValue, UInt8(Self.slot << 4), 0x00, 0x08, 0x00, 0x00].enumerated() {
            cpu.write(UInt16(Parameter.command + i), byte)
        }
        guard run(cpu) == 0 else { return false }
        cpu.x = UInt8(Self.slot << 4)
        cpu.pc = 0x0801
        return true
    }

    /// The drive's image in or out.
    mutating func attach(_ image: HardDiskImage?) {
        self.image = image
        lastAccess = nil
    }

    /// The blocks written since the last call (`HardDiskImage.takeWritten`).
    mutating func takeWritten() -> [Int] {
        image?.takeWritten() ?? []
    }

    private static func isIO(_ address: UInt16) -> Bool { address & 0xF000 == 0xC000 }
}
