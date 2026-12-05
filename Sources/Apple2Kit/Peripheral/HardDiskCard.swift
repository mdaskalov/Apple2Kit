import Foundation
import MOS6502

/// A hard disk controller in slot 7 (`PeripheralCard`), a ProDOS block
/// device with two drives (`HardDiskImage`s), in the slot while
/// `Apple2Machine.hardDiskEnabled` (else the slot is empty; the machine
/// keeps it, with its images, when it's out).  Like the mouse card it has
/// no 6502 firmware or I/O switches: its ROM page has what the autostart
/// ROM's slot scan and ProDOS look for, and an RTS at the boot code and at
/// the driver, where the machine runs them (`Entry`) – a read or a write of
/// a block takes no time (Docs/HardDisk.md).
///
/// The ROM page: $Cn01 $20, $Cn03 $00, $Cn05 $03, $Cn07 $3C (a disk to
/// boot, ProDOS's block device – not a SmartPort, so the ][+ and the
/// unenhanced //e boot it too); $CnFC-$CnFD the blocks, 0 (ask STATUS);
/// $CnFE the device's bits (`deviceBits`: two volumes), $CnFF the driver's
/// offset ($0A).  The boot reads drive 1; ProDOS finds drive 2 as slot 7,
/// drive 2.
public nonisolated final class HardDiskCard: PeripheralCard {
    public static let slot = 7
    /// The drives.
    public static let drives = 2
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

    /// $CnFE: the medium removable (bit 7), two volumes (bits 4-5: 1), and
    /// FORMAT, write, read and STATUS (bits 3-0).
    static let deviceBits: UInt8 = 0x9F

    static let romPage: [UInt8] = {
        var page = [UInt8](repeating: 0, count: 256)
        // LDX #$20, LDY #$00, LDX #$03, STX $3C: the bytes looked for at $Cn01, 03, 05, 07
        page.replaceSubrange(0 ..< 8, with: [0xA2, 0x20, 0xA0, 0x00, 0xA2, 0x03, 0x86, 0x3C])
        page[Int(Entry.driver) - rom] = 0x60       // the boot's LDX at $Cn00 never runs either: the trap's first
        page[0xFE] = deviceBits
        page[0xFF] = UInt8(Int(Entry.driver) - rom)
        return page
    }()

    /// By drive (0: drive 1): its image; nil: none (ProDOS's "no device").
    public private(set) var images: [HardDiskImage?] = Array(repeating: nil, count: drives)
    /// By drive: the CPU cycle of its last read or write (a host's activity light).
    public private(set) var lastAccesses: [UInt64?] = Array(repeating: nil, count: drives)

    override public init() {}

    /// Drive 1's image.
    public var image: HardDiskImage? { images[0] }
    /// The CPU cycle of the last read or write of either drive.
    public var lastAccess: UInt64? { lastAccesses.compactMap { $0 }.max() }

    override public var name: String { "Hard Disk Controller" }
    override public var romPage: [UInt8]? { HardDiskCard.romPage }
    override public var isBootDevice: Bool { true }
    override public var firmwareEntries: [UInt16] { [Entry.boot, Entry.driver] }

    override public func copy() -> HardDiskCard {
        let c = HardDiskCard()
        (c.images, c.lastAccesses) = (images, lastAccesses)
        return c
    }

    /// The driver, returned from like RTS with the error in A and the carry
    /// (set: an error); or the boot, which runs the boot block, or goes on
    /// with the slot scan ($FABA, the autostart ROM's next slot down) where
    /// it came from there, else to the Disk II's slot.
    override public func runFirmware(at pc: UInt16, in machine: Apple2Machine) -> Bool {
        let cpu = machine.cpu
        if pc == Entry.driver {
            let error = run(cpu)
            cpu.a = error
            cpu.setCarry(error != 0)
            cpu.returnFromSubroutine()
        } else if pc == Entry.boot {
            if !boot(cpu, buttonDown: machine.gamePort.button(0)) {
                let scanning = machine.model != .apple2 && cpu.mem[0] == 0 && cpu.mem[1] == UInt8(Self.rom >> 8)
                cpu.pc = scanning ? 0xFABA : UInt16(0xC000 | machine.disk.slot << 8)
            }
        } else {
            return false
        }
        return true
    }

    /// Runs the block driver as ProDOS calls it: the command, unit, buffer
    /// and block at $42-$47, the buffer read and written as the CPU's
    /// stores and loads would (the //e's banks as switched); returns the
    /// error, 0 for none.  The unit's bit 7 is the drive (clear: 1, set: 2).
    /// STATUS puts the blocks in X (low) and Y (high).  A buffer reaching
    /// into $C000-$CFFF fails, as the I/O switches would be thrown.
    func run(_ cpu: CPU6502) -> UInt8 {
        let command = cpu.read(UInt16(Parameter.command)), unit = cpu.read(UInt16(Parameter.unit))
        let buffer = cpu.readWord(UInt16(Parameter.buffer)), block = Int(cpu.readWord(UInt16(Parameter.block)))
        let drive = Int(unit >> 7)
        guard var image = images[drive] else { return Error.noDevice }
        images[drive] = nil                     // the blocks' one owner while written: no copy of them
        defer { images[drive] = image }
        let size = HardDiskImage.blockSize
        let addresses = (0 ..< size).lazy.map { buffer &+ UInt16($0) }
        switch Command(rawValue: command) {
        case .status:
            cpu.x = UInt8(image.blockCount & 0xFF)
            cpu.y = UInt8(image.blockCount >> 8)
        case .read:
            guard block < image.blockCount, !addresses.contains(where: Self.isIO) else { return Error.io }
            for (address, byte) in zip(addresses, image.block(block)) { cpu.write(address, byte) }
            lastAccesses[drive] = cpu.cycles
        case .write:
            guard !image.writeProtected else { return Error.writeProtected }
            guard block < image.blockCount, !addresses.contains(where: Self.isIO) else { return Error.io }
            image.write(block: block, addresses.map { cpu.read($0) })
            lastAccesses[drive] = cpu.cycles
        case .format:
            // the blocks are all there already: a formatter writes the volume next
            guard !image.writeProtected else { return Error.writeProtected }
        case nil:
            return Error.io
        }
        return 0
    }

    /// The boot, as a ProDOS card's: drive 1's block 0 read into $0800 (the
    /// driver's parameters left at $42-$47) and run at $0801 with X = $n0 –
    /// true; false with no image in drive 1, button 0 held (as for a Disk
    /// II to boot) or a read failed: the machine goes on to the next slot.
    func boot(_ cpu: CPU6502, buttonDown: Bool) -> Bool {
        guard images[0] != nil, !buttonDown else { return false }
        for (i, byte) in [Command.read.rawValue, UInt8(Self.slot << 4), 0x00, 0x08, 0x00, 0x00].enumerated() {
            cpu.write(UInt16(Parameter.command + i), byte)
        }
        guard run(cpu) == 0 else { return false }
        cpu.x = UInt8(Self.slot << 4)
        cpu.pc = 0x0801
        return true
    }

    /// Drive `drive`'s image in or out.
    func attach(_ image: HardDiskImage?, drive: Int) {
        images[drive] = image
        lastAccesses[drive] = nil
    }

    /// Drive `drive`'s image write-protected or not.
    func setWriteProtected(_ on: Bool, drive: Int) {
        images[drive]?.writeProtected = on
    }

    /// Drive `drive`'s blocks written since the last call (`HardDiskImage.takeWritten`).
    func takeWritten(drive: Int) -> [Int] {
        images[drive]?.takeWritten() ?? []
    }

    private static func isIO(_ address: UInt16) -> Bool { address & 0xF000 == 0xC000 }
}
