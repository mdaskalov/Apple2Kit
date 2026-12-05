import Foundation
import MOS6502

/// A card in a slot of an `Apple2Machine` (`Apple2Machine.slots`): the
/// language card in slot 0 (`LanguageCard`), the Disk II in slot 6
/// (`DiskII`), the mouse card in slot 4 (`MouseCard`), the ThunderClock in
/// slot 5 (`ThunderClockCard`), the hard disk controller in slot 7
/// (`HardDiskCard`) and the Mockingboard in the first free of 4, 5 and 2
/// (`MockingboardCard`) while they are in, and a host's own cards
/// (`Apple2Machine.insert`).  A card is a subclass; what the machine asks
/// of it (all optional):
///
/// * `romPage`: the 256 bytes at $Cn00-$CnFF (slots 1-7), seen while
///   `romShown`; `expansionROM`, its 2K at $C800-$CFFF;
/// * `hasPageRegisters`, `pageAccess`: registers at $Cn00-$CnFF in place
///   of a ROM page (the Mockingboard's VIAs);
/// * `access`: its 16 switches at $C080 + slot × 16 ($C0n0-$C0nF, n =
///   slot + 8);
/// * `firmwareEntries`, `runFirmware`: firmware the machine runs in Swift
///   where the CPU gets to one of these addresses (a trap of the CPU's,
///   before the hooks), as the mouse card's and the hard disk's;
/// * `isServed`, `serve`: asked before each instruction, for the IRQ line
///   (the mouse card's vertical blank interrupt);
/// * `powerOn`, `reset`: the power switched off and on (the card keeps its
///   disks), the RESET key;
/// * `copy`: for `Apple2Machine.copy`.
///
/// Every card the machine has is in `Apple2Machine.cards`, plugged into its
/// slot or not (`isPlugged`, `Apple2Machine.plug`): out, the machine keeps
/// it as it is (its disks, its images) and the slot is empty – a host makes
/// its menu of switches from the list.
///
/// The machine reads `romPage` as the card goes in (and at a power cycle or
/// a restore): a ROM that changes is put in again with
/// `Apple2Machine.refreshROMPage`.  Likewise `firmwareEntries` and
/// `isServed`, which are the card's for good.
open nonisolated class PeripheralCard {
    public init() {}

    /// Its slot (0-7): the machine's cards' own, a host's as it goes in
    /// (`Apple2Machine.insert`); the Mockingboard's, the first of its slots
    /// the others leave free.
    public internal(set) var slot = 0
    /// It is in its slot (`Apple2Machine.plug`).
    @exclusivity(unchecked) public internal(set) var isPlugged = false

    /// What it is, for a host's menu: "Disk II".
    open var name: String { "Card" }

    /// A key for it that stays the same, for a host to keep which cards are
    /// in (`Apple2.pluggedCards`): its class's name.
    open var id: String { String(describing: type(of: self)) }

    /// The 256 bytes at $Cn00-$CnFF; nil: none (they read 0).
    open var romPage: [UInt8]? { nil }

    /// `romPage` is seen now (the Disk II's only with a disk in).
    open var romShown: Bool { true }

    /// The 2K at $C800-$CFFF, seen from the time the CPU reads or writes the
    /// card's $Cn00-$CnFF until it touches $CFFF (as each card switches its
    /// own in and out); nil: none.
    open var expansionROM: [UInt8]? { nil }

    /// It is a disk to boot: `Apple2Machine.startBASIC` keeps its ROM page
    /// out until the code reads the keyboard, so the autostart ROM boots
    /// none.
    open var isBootDevice: Bool { false }

    /// Switch `n` (0-15, $C080 + slot × 16 + n) read, or written with
    /// `value`, at CPU cycle `cycles`; the byte read (a write's is dropped).
    open func access(_ n: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 { 0 }

    /// Its $Cn00-$CnFF are registers (`pageAccess`), not a ROM page: the
    /// Mockingboard's VIAs.
    open var hasPageRegisters: Bool { false }

    /// $Cn00 + `offset` (0-255) read, or written with `value`, by the
    /// instruction that started at CPU cycle `cycles` (while
    /// `hasPageRegisters`); the byte read.
    open func pageAccess(_ offset: Int, write: Bool, value: UInt8, cycles: UInt64) -> UInt8 { 0 }

    /// The addresses (in its ROM page) where the machine runs the card's
    /// firmware (`runFirmware`) instead of the code there.
    open var firmwareEntries: [UInt16] { [] }

    /// Runs the firmware at `pc` (one of `firmwareEntries`) on `machine`:
    /// true, done – the CPU's registers and PC as it leaves them (an RTS
    /// is `cpu.returnFromSubroutine()`); false, the CPU runs the code there.
    open func runFirmware(at pc: UInt16, in machine: Apple2Machine) -> Bool { false }

    /// `serve` is asked before each instruction.
    open var isServed: Bool { false }

    /// Before an instruction (while `isServed`): true, the card holds the
    /// IRQ line (the CPU takes it unless I is set).
    open func serve(_ machine: Apple2Machine) -> Bool { false }

    /// The power switched off and on: as the card starts (its disks stay).
    open func powerOn() {}

    /// The RESET key.
    open func reset() {}

    /// For `Apple2Machine.copy`: an independent card in the same state,
    /// or (this one's) the card itself – a host's card is shared by the
    /// copies and keeps its own state.
    open func copy() -> PeripheralCard { self }
}

nonisolated extension CPU6502 {
    /// The carry set or clear, as a routine returns it.
    func setCarry(_ on: Bool) {
        p = on ? p | Flag.carry : p & ~Flag.carry
    }
}
