import Foundation

extension Apple2Machine {
    /// The machine's state, to keep beyond the app's run (`state`,
    /// `restore`; `Apple2.savedState()` has it as data): what `copy` copies
    /// but the host's – memory, the switches, the CPU's registers and
    /// cycles, the devices, the drives and their disks with what was written
    /// to them, which cards are in, the clocks' chips.  Not the hard disk's images (their files
    /// are written as they go), the host's cards, the hooks, `ioHook`, `onTrap`, `host`, the
    /// CPU's traps and watches; keys held are let go (their key-up would
    /// never come).
    public nonisolated struct State: Codable {
        /// The format's version: a state of another isn't restored.
        static let currentVersion = 1

        var version = State.currentVersion
        /// `Model`'s raw value.
        var model: String
        var a: UInt8, x: UInt8, y: UInt8, sp: UInt8, p: UInt8
        var pc: UInt16
        var cycles: UInt64
        var stopsAtBRK: Bool
        var memory: Data
        var ioPages: [Bool], ioWritePages: [Bool]
        var banks: Data
        var auxInMemory: [Bool]
        var otherLanguageCardRAM: Data
        var languageCard: LanguageCard
        /// Nil in a state saved before it could be taken out: in.
        var languageCardEnabled: Bool?
        /// Nil in a state saved before it could be taken out: in.
        var diskIIEnabled: Bool?
        var mappedBank2: Bool?
        var iie: IIeSwitches
        var video: VideoMode
        /// Nil in a state saved before they were kept.
        var annunciators: UInt8?
        var diskROMHidden: Bool
        var disk: DiskII.State
        var keyboard: Keyboard
        var typeAhead: Data
        var nextTypedKey: UInt64
        var gamePort: GamePort
        var mouseEnabled: Bool
        var mouse: MouseCard
        /// Nil in a state saved before the card was there.
        var hardDiskEnabled: Bool?
        /// Nil in a state saved before the clocks were there (and so the
        /// `expansionSlot`): out, none.
        var thunderClockEnabled: Bool?
        var thunderClock: UPD1990AC?
        var noSlotClockEnabled: Bool?
        var noSlotClock: NoSlotClock?
        var expansionSlot: Int?
        var verticalBlanks: UInt64
        var speakerClicks: Int
        /// Nil in a state saved before the card was there: out.
        var mockingboardEnabled: Bool?
        var mockingboard: MockingboardCard?
        /// The slots of the cards that move (`Apple2Machine.put`); nil in a
        /// state saved before they could: the Disk II's 6, the ThunderClock's
        /// 5, the Mockingboard's the first of 4, 5 and 2 the others left free.
        var diskIISlot: Int?
        var thunderClockSlot: Int?
        var mockingboardSlot: Int?
        /// Nil in a state saved before there were two: out.
        var secondMockingboardEnabled: Bool?
        var secondMockingboard: MockingboardCard?
        var secondMockingboardSlot: Int?
        /// Nil in a state saved before the Phasor was there: out.
        var phasorEnabled: Bool?
        var phasor: PhasorCard?
        var phasorSlot: Int?
        /// The //e's extended 80-column card; nil in a state saved before it
        /// could be taken out: in.
        var auxCardEnabled: Bool?
        /// A machine's without ROM: the RAM in the ROM's place ($D000-$FFFF);
        /// nil: one with its ROM, or a state saved before it was kept (as it is).
        var romRAM: Data?

        /// Why a state can't be restored.
        public enum Problem: LocalizedError {
            /// Saved in another version of the format.
            case otherVersion(Int)
            /// The state of another model (its name).
            case otherModel(String)
            /// Its memory, or a drive, doesn't add up.
            case damaged

            public var errorDescription: String? {
                switch self {
                case let .otherVersion(version): "The saved state is of another version (\(version))."
                case let .otherModel(name): "The saved state is of another machine (\(name))."
                case .damaged: "The saved state is damaged."
                }
            }
        }

        /// The model it was saved from.
        public var savedModel: Model? { Model(rawValue: model) }
    }
}
