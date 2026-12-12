import Foundation

/// A kind of card the machine has for slots 1-7 (`Apple2Machine.put`):
/// how many of it, and the slots it can go in.  The language card isn't one
/// (slot 0, `Apple2Machine.languageCardEnabled`), nor a host's card
/// (`Apple2Machine.insert`).
///
/// The mouse card's and the hard disk's firmware is written for their own
/// slot (4 and 7: the screen holes, the unit number), so they go there
/// only; the others go anywhere.  On the //e, slot 3's ROM page is the
/// internal 80-column firmware's unless a program switches it (SLOTC3ROM).
public nonisolated enum CardKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case diskII, hardDisk, mouse, thunderClock, mockingboard, phasor

    public var id: String { rawValue }

    /// For a menu: "Mockingboard".
    public var name: String {
        switch self {
        case .diskII: "Disk II"
        case .hardDisk: "Hard Disk Controller"
        case .mouse: "Mouse Card"
        case .thunderClock: "ThunderClock Plus"
        case .mockingboard: "Mockingboard"
        case .phasor: "Phasor"
        }
    }

    /// How many the machine has: two Mockingboards (four sound chips, 12
    /// voices – what Ultima V plays at most), one of the others (a Phasor:
    /// four sound chips of its own) (the
    /// host's drive status shows one Disk II's and one hard disk's two drives).
    public var count: Int { self == .mockingboard ? 2 : 1 }

    /// The slots it can go in.
    public var slots: ClosedRange<Int> {
        switch self {
        case .mouse: MouseCard.slot ... MouseCard.slot
        case .hardDisk: HardDiskCard.slot ... HardDiskCard.slot
        default: 1 ... 7
        }
    }

    /// Where it usually is, and goes with `Apple2Machine`'s switches
    /// (`mouseEnabled`, …): the Disk II's 6, the ThunderClock's 5; the
    /// Mockingboard's the first free of `MockingboardCard.slots`.
    public var usualSlot: Int {
        switch self {
        case .diskII: DiskII.slot
        case .hardDisk: HardDiskCard.slot
        case .mouse: MouseCard.slot
        case .thunderClock: ThunderClockCard.slot
        case .mockingboard: MockingboardCard.slots[0]
        case .phasor: PhasorCard.slot
        }
    }
}
