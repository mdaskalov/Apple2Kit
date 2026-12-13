import Foundation
import MOS6502

/// An Apple ][ or ][+ with 48K and a 16K language card in slot 0 (to take
/// out: `languageCardEnabled`), or an Apple //e (unenhanced, or enhanced
/// with a 65C02) with 128K: an extended 80-column card in its aux slot (to
/// take out: `auxCardEnabled`), the language card built in; and a Disk II card in slot 6, on the `MOS6502`
/// CPU.  A mouse card (slot 4), a ThunderClock (with its ROM), a hard disk
/// controller with two drives (slot 7) and two Mockingboards are there to
/// put in (`put`, by kind: `CardKind`; or switched on in their usual slots:
/// `mouseEnabled`, `thunderClockEnabled`, `hardDiskEnabled`,
/// `mockingboardEnabled`), and a No-Slot Clock under the ROM
/// (`noSlotClockEnabled`); a host puts its own cards in slots too
/// (`insert`).  The cards are `PeripheralCard`s (`slots`), in Peripheral/.
///
/// $0000-$BFFF is the CPU's own flat memory (`cpu.mem`); $C000-$CFFF goes
/// through `read`/`write` (the CPU's I/O pages): the soft switches and the
/// slot ROMs; $D000-$FFFF too while the ROM is read there or the language
/// card's RAM is write-protected – while that RAM is read and written, it
/// lies in `cpu.mem` (`mapLanguageCard`), as fast as the rest.  On the //e
/// each page of `cpu.mem` holds the bank (main or aux) the CPU reads there,
/// and its writes go through `write` when they go to the other
/// (`mapAuxMemory`; Docs/Hardware.md).  `run` runs the CPU; the display is
/// drawn from memory when asked (`Screen`).
///
/// Without ROMs (`init` with nil) the machine is a host's: RAM in the
/// ROM's place at $D000-$FFFF, read and written where the ROM would be read
/// (the language card, if it's in, switching as usual over it; `writeROM`
/// fills it), kept through power-on and RESET as a ROM would be; the
/// slots' ROM pages are empty but the cards' (`insert`), nothing
/// boots – the host loads memory (`load`) and sets the CPU going.  The
/// text page starts blank (spaces), not as zeros (inverse `@`).
///
/// This is the hardware alone, without a clock, sound or UI (headless:
/// `Data/headless.sh`).  An app holds an `Apple2`, which runs one of these
/// in real time (`Apple2.machine`).
public nonisolated final class Apple2Machine {
    public enum Model: String, CaseIterable, Identifiable, Sendable {
        /// Integer BASIC and the original monitor: no autostart, RESET goes
        /// to the monitor (`*`); boot a disk with `C600G` or `6` Ctrl-P.
        case apple2 = "Apple ]["
        /// Applesoft and the autostart monitor: boots the disk in slot 6, or
        /// starts Applesoft (`]`) when there is none.
        case apple2Plus = "Apple ][+"

        /// The unenhanced //e (6502): Applesoft, lower case, its own
        /// firmware at $C100-$CFFF; 128K, 80 columns, double hi-res.
        case apple2e = "Apple //e"
        /// The enhanced //e: the //e with a 65C02 and its ROM (MouseText in
        /// the alternate character set, lower case in Applesoft).
        case apple2eEnhanced = "Apple //e Enhanced"

        public var id: String { rawValue }
        /// Its ROM file (`ROMs`): `romName`.rom.
        public var romName: String {
            switch self {
            case .apple2: "apple2"
            case .apple2Plus: "apple2plus"
            case .apple2e: "apple2e"
            case .apple2eEnhanced: "apple2ee"
            }
        }
        /// The ROM's size: 12K for $D000-$FFFF, the //e's 16K for $C000-$FFFF.
        public var romSize: Int { isIIe ? 0x4000 : 0x3000 }
        /// A //e: lower case, 128K, 80 columns.
        public var isIIe: Bool { self == .apple2e || self == .apple2eEnhanced }
        /// Its CPU: the enhanced //e's is a 65C02.
        public var cpuVariant: CPU6502.Variant { self == .apple2eEnhanced ? .cmos65C02 : .nmos6502 }
    }

    /// CPU cycles a second (NTSC: 14.31818 MHz × 65 / 912).
    public static let clock = 1_020_484.0
    /// Cycles of one video frame: 65 a line, 262 lines.
    public static let cyclesPerFrame = 65 * 262

    public let model: Model
    public let cpu: CPU6502
    public private(set) var disk = DiskII()
    public private(set) var video = VideoMode()
    /// Annunciators 0-2 on ($C058-$C05D, off at even addresses): bits 0-2.
    /// The 4th is `video.dhires` (on: DHIRES off).
    public private(set) var annunciators: UInt8 = 0
    /// The model's ROM; without one (`romIsRAM`) RAM of its size: 12K for
    /// $D000-$FFFF (the //e: 16K for $C000-$FFFF, its $C100-$CFFF filled
    /// only by `writeROM`).
    private var rom: [UInt8]
    /// No ROM: `rom` is RAM, written where it is read (`writeROM`).
    private let romIsRAM: Bool
    /// A //e without ROM has its internal $C100-$CFFF (`writeROM` put
    /// bytes there): until then the slots' show in its place.
    private var internalROMLoaded = false
    private let diskROM: [UInt8]?
    /// The language card (slot 0): its switches, and its RAM while that
    /// isn't in `cpu.mem` (`mapLanguageCard`).  Kept while it's out.
    public private(set) var languageCard: LanguageCard
    /// The $D000 bank of the language card's RAM that lies in `cpu.mem`
    /// with $E000-$FFFF (true: bank 2); nil: none, `languageCard.ram` holds
    /// it all and the CPU reaches $D000-$FFFF through `read`/`write`.
    private var mappedBank2: Bool?
    /// `languageCard.readsRAM` and `writesRAM` as `mapLanguageCard` last
    /// saw them: here for `read` and `write` at $D000-$FFFF (code running in
    /// the ROM reads its every instruction through `read`).
    private var cardReadsRAM = false, cardWritesRAM = false
    /// The cards in slots 0-7 as they are in: the language card (slot 0),
    /// the mouse card (4), the Disk II (6), the hard disk controller (7), the
    /// host's (`insert`); nil: an empty slot.
    public private(set) var slots = [PeripheralCard?](repeating: nil, count: 8)
    /// The host's cards (`insert`), by slot.
    private var hostCards = [PeripheralCard?](repeating: nil, count: 8)
    /// The host's cards in that are `PeripheralCard.serve`d before each
    /// instruction (the mouse card and the Mockingboard are served straight,
    /// final classes).
    @exclusivity(unchecked) private var servedHostCards: [PeripheralCard] = []
    /// A card is served: the mouse card's in, a Mockingboard, or a host's.
    @exclusivity(unchecked) private var servesCards = false
    /// The Mockingboards in (`servesMockingboards`: none, one or both), as
    /// `serveCards` asks them before each instruction: not retained
    /// (`mockingboards` keeps them), as retaining one there made each
    /// instruction a fifth slower.
    @exclusivity(unchecked) private unowned(unsafe) var servedMockingboard: MockingboardCard
    @exclusivity(unchecked) private unowned(unsafe) var servedSecondMockingboard: MockingboardCard
    @exclusivity(unchecked) private var servesMockingboards = 0
    /// The Phasor, as `serveCards` asks it while it is in (`servesPhasor`).
    @exclusivity(unchecked) private unowned(unsafe) var servedPhasor: PhasorCard
    @exclusivity(unchecked) private var servesPhasor = false
    /// The Disk II's row of switches ($C0n0-$C0nF: 8 + its slot) while it is
    /// in, else -1: `io` goes to it straight.
    @exclusivity(unchecked) private var diskSwitches = 8 + DiskII.slot
    /// The slots (bits 1-7) whose card has registers at $Cn00-$CnFF
    /// (`PeripheralCard.hasPageRegisters`).
    private var pageRegisterSlots: UInt8 = 0
    /// The slots (bits 1-7) whose card has an expansion ROM
    /// (`PeripheralCard.expansionROM`).
    private var expansionSlots: UInt8 = 0
    /// The slot whose card's expansion ROM is at $C800-$CFFF (its $Cn00-$CnFF
    /// touched since $CFFF was); 0: none.
    private var expansionSlot = 0
    /// The host's own soft switches (`io`): called at every access to
    /// $C000-$C0FF before the machine's own handling, with the address,
    /// whether it writes, and the value written.  A value: the access is the
    /// host's, a read returns it and the machine does nothing; nil: the
    /// machine's.
    public var ioHook: ((_ address: UInt16, _ write: Bool, _ value: UInt8) -> UInt8?)?
    /// The //e's memory and ROM switches.
    private var iie = IIeSwitches()
    /// The //e (`Model.isIIe`): aux memory, 80 columns.
    let isIIe: Bool
    /// The //e's two banks below $C000, main at 0, aux at $C000 (`mapAuxMemory`):
    /// the bank of a page that `cpu.mem` holds is stale here.
    private var banks: [UInt8]
    /// For each page below $C000, the bank `cpu.mem` holds: aux (true) or main.
    private var auxInMemory = [Bool](repeating: false, count: 0xC0)
    /// The //e without its extended 80-column card (`auxCardEnabled`): aux
    /// memory reads `Self.noAuxByte` (in `banks`), its writes go nowhere.
    private var noAuxCard = false
    /// What the CPU reads of aux memory with no card in the aux slot: the
    /// real //e's floating bus gives the byte the video last fetched, as
    /// often as not a space of the text page – any value but the one
    /// written makes a program's test for aux memory fail, as it should.
    static let noAuxByte: UInt8 = 0xA0
    /// The language card's RAM of the bank ALTZP doesn't pick (aux while it is
    /// off, main while on): `languageCard.ram` is the one used.
    private var otherLanguageCardRAM = [UInt8](repeating: 0, count: 0x4000)

    /// The keyboard: its latch, the keys held, the //e's repeat (`keyDown`).
    public private(set) var keyboard: Keyboard
    /// Keys to type (`type`), one each time the latch is clear.
    private var typeAhead: [UInt8] = []
    private var nextTypedKey: UInt64 = 0
    /// Keys the host's keyboard typed too soon after the one in the latch
    /// (`keyDown`), each typed once the code has taken the one before it.
    private var heldBack: [HeldBackKey] = []
    /// The cycle the last key went into the latch (`keyDown`, `type`).
    private var lastKeyCycle: UInt64 = 0

    private struct HeldBackKey {
        let ascii: UInt8, id: Int
        /// It went up before it was typed: it is typed as a key let go at once.
        var up = false
    }
    /// The paddles, the push buttons and a joystick (`GamePort`).
    public var gamePort = GamePort()
    /// The mouse card in slot 4 (`MouseCard`), there while `mouseEnabled`.
    @exclusivity(unchecked) public private(set) var mouse = MouseCard()
    /// The mouse card is in slot 4 (`put`; a card there comes out): its ROM
    /// page there, its firmware run.  Put in, it starts afresh (as at power-on).
    public var mouseEnabled: Bool {
        get { mouse.isPlugged }
        set { put(.mouse, on: newValue) }
    }
    /// The hard disk controller in slot 7 (`HardDiskCard`), there while
    /// `hardDiskEnabled`; its images (`attachHardDisk`) stay when it's out.
    public private(set) var hardDisk = HardDiskCard()
    /// The hard disk controller is in slot 7 (`put`): its ROM page there,
    /// its firmware run.  The autostart ROM boots drive 1 before the Disk II
    /// (it scans from slot 7 down); with no image there it goes on to the
    /// Disk II's slot.
    public var hardDiskEnabled: Bool {
        get { hardDisk.isPlugged }
        set { put(.hardDisk, on: newValue) }
    }
    /// The ThunderClock Plus (`ThunderClockCard`), in slot 5 while
    /// `thunderClockEnabled`, or where it is `put`; one of the `cards` only
    /// with its ROM (`init`'s `clockROM`).
    public private(set) var thunderClock: ThunderClockCard
    /// The ThunderClock is in (in slot 5, `put`; without its ROM it stays
    /// out): ProDOS finds it as it starts and dates its files.
    public var thunderClockEnabled: Bool {
        get { thunderClock.isPlugged }
        set { put(.thunderClock, on: newValue) }
    }
    /// The two Mockingboards (`MockingboardCard`), each in a slot it was
    /// `put` in, or out: the first's sound chips are 0 and 1 of
    /// `takePSGWrites`, the second's 2 and 3.
    @exclusivity(unchecked) public private(set) var mockingboards: [MockingboardCard]
    /// The first Mockingboard: the one `mockingboardEnabled` puts in.
    public var mockingboard: MockingboardCard { mockingboards[0] }
    /// A Mockingboard is in (`put`): switched on, the first goes in the first
    /// of slots 4, 5 and 2 no card is in (with none free it stays out);
    /// off, both come out.  Put in, it starts afresh, silent.
    public var mockingboardEnabled: Bool {
        get { mockingboards.contains { $0.isPlugged } }
        set { put(.mockingboard, on: newValue) }
    }
    /// The Phasor (`PhasorCard`), in the slot it was `put` in, or out: its
    /// sound chips are 4-7 of `takePSGWrites`.
    @exclusivity(unchecked) public private(set) var phasor = PhasorCard()
    /// The No-Slot Clock under the ROM (`NoSlotClock`): its state.
    public private(set) var noSlotClock = NoSlotClock()
    /// The No-Slot Clock is there (under the //e's internal ROM, the
    /// ][/][+'s $F800 ROM).  A program finds it with its own driver.
    public var noSlotClockEnabled = false {
        didSet { noSlotClock.reset() }
    }
    /// The time the clocks keep (the ThunderClock's, the No-Slot Clock's):
    /// the host's; a test sets its own.
    public var clockTime: () -> Date = { Date() } {
        didSet { thunderClock.now = clockTime }
    }
    /// The Disk II card is in (`put`: in slot 6 as at first, or where it
    /// was put).  Out: the slot is empty – nothing boots from it, its
    /// switches read 0 – and the disks stay in its drives (`disk`) for when
    /// it goes back in; switched on, it goes in slot 6.
    public var diskIIEnabled: Bool {
        get { disk.isPlugged }
        set { put(.diskII, on: newValue) }
    }
    /// The language card is in slot 0 (`plug`; as it is at first).  Out
    /// (the ][ and ][+ only: the //e's is built in, and a machine without
    /// ROM keeps it): 48K, the ROM at $D000-$FFFF, $C080-$C08F do nothing –
    /// DOS 3.3 runs, ProDOS asks for 64K.  Its RAM is cleared as it goes in
    /// or out.
    public var languageCardEnabled: Bool {
        get { languageCard.isPlugged }
        set { plug(languageCard, newValue) }
    }
    /// The //e's extended 80-column card is in its aux slot (as it is at
    /// first): 128K, 80 columns, double hi-res.  Out: 64K – the 80COL, RAMRD,
    /// RAMWRT, ALTZP and 80STORE switches still switch, but aux memory (and
    /// the language card's aux banks) reads `noAuxByte` and isn't written:
    /// the firmware's 80 columns and ProDOS find no card, a program needing
    /// 128K says so.  Aux memory is cleared as it goes in or out.  Always
    /// false on the ][ and ][+ (no aux slot; setting it does nothing).
    public var auxCardEnabled: Bool {
        get { isIIe && !noAuxCard }
        set {
            guard isIIe, newValue == noAuxCard else { return }
            unmapLanguageCard()
            syncBanks()
            noAuxCard = !newValue
            clearAuxMemory()
            mapLanguageCard()
            mapAuxMemory()
        }
    }
    /// The hooks (`addHook`, Hooks.swift): Swift where the CPU reaches an
    /// address, and the natives (`addNative`, Natives.swift) where a JSR
    /// calls one, each with a switch if it has a name.
    var hooks = Hooks()
    /// The natives running (`NativeCall.depth`).
    var nativeCalls = 0
    /// The layer of each byte of $2000-$5FFF, byte 0 $2000 (`layer(at:)`,
    /// Layers.swift); `layersUsed`: one may be another's than 0.
    var byteLayers = [UInt8](repeating: 0, count: Apple2Machine.hiresSize)
    var layersUsed = false
    /// The bits of each byte of $2000-$5FFF shown otherwise than memory has
    /// them, byte 0 $2000: the dots a hidden layer lit (`hiddenLayers`,
    /// `hiddenDots(at:)`), and those a see-through one cleared, its palette
    /// bit if it changed it (`seeThroughLayers`, `restoredBits(at:)`).
    var hiddenBits = [UInt8](repeating: 0, count: Apple2Machine.hiresSize)
    /// `hiddenLayers` and `seeThroughLayers` by layer number.
    var layerHidden = [Bool](repeating: false, count: 256)
    var layerSeeThrough = [Bool](repeating: false, count: 256)
    /// The dots (bits 0-6) of each byte of $2000-$5FFF its layer's code
    /// passed through as they were (`passedDots(at:)`, BitFlow.swift).
    var passedDots = [UInt8](repeating: 0, count: Apple2Machine.hiresSize)
    /// Which bits of the registers are a page byte's as they were
    /// (BitFlow.swift), followed while `flowTracking`: a byte may be another
    /// layer's than 0 (`layersUsed`), and the code isn't drawing a hidden
    /// layer's (`flowSuspended`: that or a `.discard`'s).
    var flow = BitFlow()
    var flowTracking = false
    var flowSuspended = false
    /// The CPU's opcodes, to decode the instructions followed.
    let opcodes: [Opcode]
    /// The layer the CPU's writes there are now (`DrawTarget`).
    var drawLayer: UInt8 = 0
    /// The natives' code drawing on their targets, the innermost last;
    /// `drawingPool` keeps them for the next.
    var drawings: [LayerDrawing] = []
    var drawingPool: [LayerDrawing] = []
    /// The CPU's I/O pages $20-$5F before `.discard` took them.
    var pagesBeforeDrawing: [Bool] = []
    /// Called with the address of every write to main memory's hi-res
    /// pages ($2000-$5FFF), when set: a host following what the code draws
    /// there (PageWrites.swift).
    public var onPageWrite: ((Int) -> Void)? {
        didSet {
            if (onPageWrite == nil) != (oldValue == nil) { updateWatchedPages() }
        }
    }
    /// The host's object, for its hooks: a host keeping its own state with
    /// the machine (its devices, what its natives found) sets itself here,
    /// and its hooks find it (`machine.host as? MyHost`).  Not copied: a
    /// host's copy sets itself on the machine's copy.  Not kept either: the
    /// host keeps the machine, and must outlive it or set this to nil.  (A
    /// weak reference would move the host's reference counts to a side
    /// table and make each retain of it several times slower.)
    public unowned(unsafe) var host: AnyObject?
    /// The host's traps it sets itself (`CPU6502.traps`), asked where the
    /// CPU reaches one that no hook took: true, it handled the instruction
    /// there.  A hook put in or taken out at the same address sets the trap
    /// as the hooks need it.
    public var onTrap: ((UInt16) -> Bool)?
    /// Speaker clicks ($C030) so far.
    private(set) var speakerClicks = 0
    /// The CPU cycle of every click since the last `takeClicks`, when not
    /// nil (the app's sound: `SpeakerStream`).
    public var clicks: [UInt64]?
    /// The boot devices' ROM pages (`PeripheralCard.isBootDevice`: the Disk
    /// II's at $C600, the hard disk's at $C700) stay out until the code reads
    /// the keyboard (`startBASIC`), so the autostart ROM finds no disk to boot.
    private var diskROMHidden = false

    /// A machine of `model`; `rom` nil: none, RAM in its place (the host's
    /// machine, see above); `diskROM` nil: the Disk II
    /// doesn't boot; `clockROM` (the ThunderClock Plus's 2K) nil: no
    /// ThunderClock.
    public init(model: Model, rom: [UInt8]?, diskROM: [UInt8]?, clockROM: [UInt8]? = nil) {
        precondition(rom.map { $0.count == model.romSize } ?? true,
                     "a 12K ROM for $D000-$FFFF (the //e: 16K for $C000-$FFFF)")
        precondition(diskROM.map { $0.count == 0x100 } ?? true, "the 256-byte Disk II boot ROM")
        self.model = model
        self.rom = rom ?? [UInt8](repeating: 0, count: model.romSize)
        romIsRAM = rom == nil
        self.diskROM = diskROM
        thunderClock = ThunderClockCard(rom: clockROM)
        mockingboards = (0 ..< CardKind.mockingboard.count).map { _ in MockingboardCard() }
        (servedMockingboard, servedSecondMockingboard) = (mockingboards[0], mockingboards[1])
        servedPhasor = phasor
        isIIe = model.isIIe
        opcodes = Opcode.table(for: model.cpuVariant)
        banks = [UInt8](repeating: 0, count: model.isIIe ? 0x18000 : 0)
        languageCard = LanguageCard()
        disk.bootROM = diskROM
        keyboard = Keyboard(repeats: model.isIIe)
        cpu = CPU6502(memory: [UInt8](repeating: 0, count: 0x10000), variant: model.cpuVariant)
        for page in 0xC0 ... 0xFF { cpu.ioPages[page] = true }
        cpu.ioRead = { [unowned self] in read($0) }
        cpu.ioWrite = { [unowned self] in write($0, $1) }
        cpu.onTrap = { [unowned self] pc in runCardFirmware(at: pc) || runHooks(at: pc) || onTrap?(pc) == true }
        cpu.onCall = { [unowned self] in runNative(at: $0) }
        // The kit's: `onPageWrite`'s (it watches $20-$5F).
        cpu.onWrite = { [unowned self] a, old, new in pageWritten(a, old: old, new: new) }
        for (card, slot) in [(languageCard, LanguageCard.slot), (mouse, MouseCard.slot), (disk, DiskII.slot),
                             (hardDisk, HardDiskCard.slot), (thunderClock, ThunderClockCard.slot)] as [(PeripheralCard, Int)] {
            card.slot = slot
        }
        languageCard.isPlugged = true
        disk.isPlugged = true
        placeCards()
        powerOn()
    }

    // MARK: power and reset

    /// Switches the machine off and on: RAM cleared (not the RAM in the
    /// ROM's place of a machine without ROM), switches as at power-up, the
    /// CPU through the RESET vector (the ][+ boots the disk in drive 1).
    public func powerOn() {
        unmapLanguageCard()
        cpu.mem.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        clearLayers()
        banks.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        auxInMemory = [Bool](repeating: false, count: 0xC0)
        for page in 0 ..< 0xC0 { cpu.ioWritePages[page] = false }
        iie = IIeSwitches()
        otherLanguageCardRAM = [UInt8](repeating: 0, count: 0x4000)
        clearAuxMemory()
        if romIsRAM { cls() }                 // no ROM clears the screen
        languageCard.powerOn()
        if !languageCardEnabled { languageCard.pullOut() }
        mapLanguageCard()
        for slot in 1 ... 7 {
            slots[slot]?.powerOn()
            putROMPage(slot)
        }
        expansionSlot = 0
        noSlotClock.reset()
        video = VideoMode()
        annunciators = 0
        keyboard = Keyboard(repeats: isIIe)
        typeAhead = []
        heldBack = []
        diskROMHidden = false
        (cpu.a, cpu.x, cpu.y, cpu.sp, cpu.p) = (0, 0, 0, 0xFF, 0x34)
        cpu.reset()
    }

    /// Power cycle into BASIC, whatever is in the drives: the ][+'s Applesoft
    /// (`]`), the ]['s monitor (`*`, Ctrl-B for Integer BASIC).
    public func startBASIC() {
        powerOn()
        diskROMHidden = true
    }

    /// The RESET key (Ctrl-RESET on the ][+): memory stays, the language card
    /// goes back to ROM; on the //e main memory, 40 columns, the first
    /// character set.
    public func reset() {
        for card in slots { card?.reset() }     // the language card's, if it's in
        mapLanguageCard()
        setIIeSwitches(IIeSwitches())
        video.altCharset = false
        video.col80 = false
        video.resetRGB()
        cpu.reset()
    }

    /// RESET into the monitor (`*`), as CALL -151 just after one: `reset`,
    /// then what the autostart RESET does before it goes on (the
    /// annunciators, the expansion ROM let go, the key strobe cleared),
    /// then the CPU at OLDRST ($FF59, in every model's monitor): SETNORM,
    /// INIT, SETVID, SETKBD (text, the full window, PR#0, IN#0), the beep.
    /// The soft-reset vector ($3F2) isn't used or changed: a program's
    /// can't make it reboot.
    ///
    /// The PC is left in PCL/PCH ($3A): L with no address lists where the
    /// RESET stopped the program, G goes on there – with luck: the
    /// registers and the stack are the monitor's, the switches as RESET
    /// left them.
    public func resetToMonitor() {
        let pc = cpu.pc
        reset()
        if model != .apple2 {
            for address: UInt16 in [0xC058, 0xC05A, 0xC05D, 0xC05F] { throwSwitch(address) }
        }
        expansionSlot = 0
        throwSwitch(0xC010)
        writeMain([UInt8(pc & 0xFF), UInt8(pc >> 8)], at: 0x3A)
        cpu.pc = 0xFF59
    }

    // MARK: running

    /// Runs `cycles` CPU cycles (to the end of the instruction they end in).
    /// Throws when the CPU jams (`CPU6502.CPUError`).
    public func run(cycles: Int) throws {
        let end = cpu.cycles + UInt64(cycles)
        while true {
            let now = cpu.cycles                // read once: each read of it is checked (another module's)
            guard now < end else { break }
            if !heldBack.isEmpty { typeHeldBackKey() }
            if !typeAhead.isEmpty { typeNextKey() }
            if servesCards { serveCards(at: now) }
            try stepCPU()
        }
    }

    /// One instruction, an interrupt first if one is waiting: the IRQ line
    /// (the mouse card's) taken unless I is set.  A host running the CPU
    /// itself steps here, not `cpu.step`, for the interrupts and for the
    /// keys held back (`keyDown`) and typed (`type`), as `run` does.
    @inline(__always) public func step() throws {
        if !heldBack.isEmpty { typeHeldBackKey() }
        if !typeAhead.isEmpty { typeNextKey() }
        if servesCards { serveCards(at: cpu.cycles) }
        try stepCPU()
    }

    @inline(__always) private func stepCPU() throws {
        if flowTracking { trackFlow() }
        try cpu.step()
    }

    /// `cpu.call`, the machine's way: JSR to `address` and run until it
    /// returns or PC reaches one of `stopAt` (the address it stopped at),
    /// instruction by instruction as `step` does it, the bits of the hidden
    /// dots followed (`BitFlow`), but the interrupt line not served, as
    /// `cpu.call` doesn't.  A host steps the machine with `step` or `call`,
    /// not `cpu.step` or `cpu.call`, to have them followed.
    @discardableResult
    public func call(_ address: UInt16, stopAt: Set<UInt16> = [], maxSteps: Int = 5_000_000) throws -> UInt16 {
        cpu.push(0xFF)                          // RTS lands on $FFFF: the end
        cpu.push(0xFE)
        cpu.pc = address
        for _ in 0 ..< maxSteps {
            if cpu.pc == 0xFFFF || stopAt.contains(cpu.pc) { return cpu.pc }
            try stepCPU()
        }
        throw CPU6502.CPUError.tooManySteps(pc: cpu.pc)
    }

    /// The cards that are served (`PeripheralCard.serve`) at cycle `now`
    /// (the CPU's): the IRQ line taken if one holds it.
    private func serveCards(at now: UInt64) {
        var irq = mouse.isPlugged && mouse.serve(self)
        if servesMockingboards > 0 {
            // both asked: each brings its timers up to date
            if servedMockingboard.holdsIRQ(at: now) { irq = true }
            if servesMockingboards > 1 && servedSecondMockingboard.holdsIRQ(at: now) { irq = true }
        }
        if servesPhasor && servedPhasor.holdsIRQ(at: now) { irq = true }
        for card in servedHostCards where card.serve(self) { irq = true }
        if irq { cpu.irq() }
    }

    // MARK: the mouse card

    /// The mouse moved by (dx, dy) of the card's counts, y down.
    public func moveMouse(dx: Int, dy: Int) {
        mouse.move(dx: dx, dy: dy)
    }

    /// The mouse's button pressed or let go.
    public func mouseButton(down: Bool) {
        mouse.set(button: down)
    }

    /// A program's own way with the mouse's button (`MouseCard.reportsClickOnce`).
    public var mouseReportsClickOnce: Bool {
        get { mouse.reportsClickOnce }
        set { mouse.reportsClickOnce = newValue }
    }

    // MARK: the hard disk

    /// Puts `image` in drive `drive` (0: drive 1, 1: drive 2) of the hard
    /// disk controller, or takes the one there out (nil): ProDOS sees it at
    /// its next call (a STATUS, a read); a boot needs drive 1's in first.
    /// The blocks written to the one taken out that the host hasn't taken
    /// (`takeHardDiskWrites`) go with it.
    public func attachHardDisk(_ image: HardDiskImage?, drive: Int = 0) {
        hardDisk.attach(image, drive: drive)
    }

    /// Drive `drive`'s blocks written since the last call, in order, for
    /// the host to put in its file (they are in `hardDisk.images[drive]`).
    public func takeHardDiskWrites(drive: Int = 0) -> [Int] {
        hardDisk.takeWritten(drive: drive)
    }

    /// Drive `drive`'s image write-protected (WRITE fails, ProDOS's $2B) or not.
    public func setHardDiskWriteProtected(_ on: Bool, drive: Int) {
        hardDisk.setWriteProtected(on, drive: drive)
    }

    // MARK: the cards

    /// The firmware at `pc` of the card whose ROM page it is in (a trap):
    /// true, run.
    @inline(__always) private func runCardFirmware(at pc: UInt16) -> Bool {
        guard pc >= 0xC100, pc < 0xC800, let card = slots[Int(pc >> 8) & 7] else { return false }
        return card.runFirmware(at: pc, in: self)
    }

    /// `address` is where the card whose ROM page it is in runs its firmware.
    func isFirmwareEntry(_ address: UInt16) -> Bool {
        guard address >= 0xC100, address < 0xC800, let card = slots[Int(address >> 8) & 7] else { return false }
        return card.firmwareEntries.contains(address)
    }

    /// Every card the machine has, plugged in or not (`PeripheralCard.isPlugged`),
    /// by slot (one out: the slot it was in last, or its usual one): the
    /// language card (0), the mouse card (4), the ThunderClock (5, with its
    /// ROM), the Disk II (6), the hard disk controller (7), the two
    /// Mockingboards and the Phasor (4 at first) and the host's (`insert`).
    public var cards: [PeripheralCard] {
        let clock: [PeripheralCard] = thunderClock.rom == nil ? [] : [thunderClock]
        // by slot, in this order where two say the same (all but one of them out)
        return ([languageCard, mouse] + mockingboards + [phasor, disk, hardDisk] + clock + hostCards.compactMap { $0 })
            .enumerated().sorted { ($0.element.slot, $0.offset) < ($1.element.slot, $1.offset) }.map(\.element)
    }

    /// The kind of `card`, one of the machine's own (`cards`); nil: the
    /// language card, or a host's.
    public func kind(of card: PeripheralCard) -> CardKind? {
        if card === disk { return .diskII }
        if card === hardDisk { return .hardDisk }
        if card === mouse { return .mouse }
        if card === thunderClock { return .thunderClock }
        if mockingboards.contains(where: { $0 === card }) { return .mockingboard }
        if card === phasor { return .phasor }
        return nil
    }

    /// The machine's cards of `kind` (the ThunderClock: none without its ROM).
    private func cards(of kind: CardKind) -> [PeripheralCard] {
        switch kind {
        case .diskII: [disk]
        case .hardDisk: [hardDisk]
        case .mouse: [mouse]
        case .thunderClock: thunderClock.rom == nil ? [] : [thunderClock]
        case .mockingboard: mockingboards
        case .phasor: [phasor]
        }
    }

    /// The kind of card in each slot, 0-7 (nil: empty, the language card in
    /// 0, or a host's card): what a host's menu shows, and keeps (`put`).
    public var slotKinds: [CardKind?] { slots.map { $0.flatMap(kind(of:)) } }

    /// A card of `kind` can go in `slot` (1-7, `put`): it is one of its
    /// slots (`CardKind.slots`), no host's card is in it, and the machine
    /// has a card of the kind – one not in yet, else the one in the lowest
    /// slot, which moves (`put`).  None for the ThunderClock without its ROM.
    public func canPut(_ kind: CardKind, inSlot slot: Int) -> Bool {
        guard kind.slots.contains(slot), hostCards[slot]?.isPlugged != true else { return false }
        return !cards(of: kind).isEmpty
    }

    /// Puts a card of `kind` in `slot` (1-7), or (nil) takes the machine's
    /// card there out: the card in it comes out (a host's stays: then
    /// nothing happens, false), and the card of the kind leaves the slot it
    /// was in (it moves) – of the Mockingboards, one not in, else the one in
    /// the lowest slot.  As `plug` does, a card starts
    /// afresh, its disks and images staying.  Programs look for cards as
    /// they start: put before booting (or restart).  False: it can't go
    /// there (`canPut`); a card of the kind there already stays as it is.
    @discardableResult
    public func put(_ kind: CardKind?, inSlot slot: Int) -> Bool {
        precondition((1 ... 7).contains(slot), "slots 1-7")
        guard let kind else {
            guard let card = slots[slot] else { return true }
            guard self.kind(of: card) != nil else { return false }
            plug(card, false)
            return true
        }
        guard canPut(kind, inSlot: slot) else { return false }
        if slotKinds[slot] == kind { return true }
        let all = cards(of: kind)
        guard let card = all.first(where: { !$0.isPlugged })
                ?? all.filter(\.isPlugged).min(by: { $0.slot < $1.slot }) else { return false }
        if card.isPlugged { plug(card, false) }
        card.slot = slot
        plug(card, true)
        return true
    }

    /// The switches' `put` (`mouseEnabled`, …): on, a card of `kind` in its
    /// usual slot (`CardKind.usualSlot`) unless one is in – a Mockingboard in
    /// the first of `MockingboardCard.slots` no card is in, else none; a
    /// Mockingboard in the way moves to the first other one of those that is
    /// free (else it comes out), as before slots could be chosen.  Off,
    /// every one of the kind out.
    func put(_ kind: CardKind, on: Bool) {
        let all = cards(of: kind)
        guard on else {
            for card in all where card.isPlugged { plug(card, false) }
            return
        }
        guard !all.contains(where: \.isPlugged) else { return }
        guard let slot = kind == .mockingboard ? MockingboardCard.slots.first(where: { slots[$0] == nil }) : kind.usualSlot
        else { return }
        if let board = slots[slot], self.kind(of: board) == .mockingboard,
           let other = MockingboardCard.slots.first(where: { $0 != slot && slots[$0] == nil }) {
            plug(board, false)
            board.slot = other
            plug(board, true)
        }
        put(kind, inSlot: slot)
    }

    /// `card` can be taken out: all but the //e's language card (built in).
    public func canUnplug(_ card: PeripheralCard) -> Bool {
        !(card === languageCard && isIIe)
    }

    /// Plugs `card` (one of `cards`) into its slot, or takes it out (if it
    /// `canUnplug`): its ROM page, switches and firmware come and go.  One
    /// of the machine's cards in the slot comes out (a host's stays: `card`
    /// stays out).  The machine's own cards start afresh as they go in or
    /// out (as at power-on: the language card's RAM cleared, the mouse's
    /// state), their disks staying; a host's goes as it is.  Programs look
    /// for cards as they start: plug before booting (or restart).
    public func plug(_ card: PeripheralCard, _ on: Bool) {
        guard on != card.isPlugged, on || canUnplug(card) else { return }
        precondition(cards.contains { $0 === card }, "one of the machine's cards")
        if card === languageCard {
            unmapLanguageCard()
            languageCard.powerOn()
            if !on { languageCard.pullOut() }
            card.isPlugged = on
            mapLanguageCard()
        } else {
            if on, let other = slots[card.slot], other !== card {
                guard kind(of: other) != nil else { return }
                plug(other, false)
            }
            if kind(of: card) != nil { card.powerOn() }
            card.isPlugged = on
        }
        placeCards()
    }

    /// `copy`, the copy of a card in the same slot, plugged in as `card` is.
    private func adopt<Card: PeripheralCard>(_ copy: Card, like card: PeripheralCard) -> Card {
        (copy.slot, copy.isPlugged) = (card.slot, card.isPlugged)
        return copy
    }

    /// `slots` as the cards are in, their ROM pages in `cpu.mem`, the
    /// traps of their firmware (and of those taken out) as they need them.
    private func placeCards() {
        let old = slots
        var new = [PeripheralCard?](repeating: nil, count: 8)
        for card in cards where card.isPlugged { new[card.slot] = card }
        slots = new
        servedHostCards = new.compactMap { $0 }.filter { $0.isServed && kind(of: $0) == nil }
        let boards = mockingboards.filter(\.isPlugged)
        servesMockingboards = boards.count
        servedMockingboard = boards.first ?? mockingboards[0]
        servedSecondMockingboard = boards.count > 1 ? boards[1] : mockingboards[1]
        (servedPhasor, servesPhasor) = (phasor, phasor.isPlugged)
        diskSwitches = disk.isPlugged ? 8 + disk.slot : -1
        servesCards = mouse.isPlugged || !boards.isEmpty || servesPhasor || !servedHostCards.isEmpty
        expansionSlots = 0
        for slot in 1 ... 7 where new[slot]?.expansionROM != nil { expansionSlots |= 1 << slot }
        pageRegisterSlots = 0
        for slot in 1 ... 7 where new[slot]?.hasPageRegisters == true { pageRegisterSlots |= 1 << slot }
        if expansionSlots & 1 << expansionSlot == 0 { expansionSlot = 0 }
        for slot in 1 ... 7 { putROMPage(slot) }
        for card in old + new { for entry in card?.firmwareEntries ?? [] { refreshTrap(entry) } }
    }

    // MARK: keyboard

    /// A key typed: its ASCII code (0-127) in the latch, as from a key
    /// pressed and let go at once (it doesn't repeat).
    public func press(_ ascii: UInt8) {
        keyboard.press(ascii)
    }

    /// Key `id` (the host's own number for it) went down, typing `ascii`
    /// (0-127).  It is down until `keyUp`: the //e's any-key-down, and its
    /// repeat (`Keyboard`).  The host's own repeats are left out.
    ///
    /// The latch holds one key, and the CPU runs in bursts (a frame's
    /// cycles at a time), so two keys typed between two bursts would be
    /// one: the first never read.  A key typed while the latch still has
    /// one that went in less than a frame's cycles ago is held back
    /// (`typeHeldBackKey`) – and any after it, in order: typed once the
    /// code takes the one before it, as fast typing on the real machine
    /// is.  A program that doesn't read the keyboard for a frame loses the
    /// key there as it would.
    public func keyDown(_ ascii: UInt8, id: Int) {
        let now = cpu.cycles
        guard heldBack.isEmpty, !keyInLatchIsNew(at: now) else {
            heldBack.append(HeldBackKey(ascii: ascii & 0x7F, id: id))
            return
        }
        keyboard.keyDown(ascii, id: id, at: now)
        lastKeyCycle = now
    }

    /// Key `id` went up.
    public func keyUp(id: Int) {
        if let i = heldBack.firstIndex(where: { $0.id == id && !$0.up }) {
            heldBack[i].up = true
        } else {
            keyboard.keyUp(id: id)
        }
    }

    /// Every key up: the host lost the keyboard (keys held back are still typed).
    public func releaseKeys() {
        keyboard.releaseAll()
        for i in heldBack.indices { heldBack[i].up = true }
    }

    /// The latch has a key not read yet that went in less than a frame's cycles before `cycle`.
    private func keyInLatchIsNew(at cycle: UInt64) -> Bool {
        keyboard.latch & 0x80 != 0 && cycle &- lastKeyCycle < UInt64(Self.cyclesPerFrame)
    }

    /// The first key held back (`keyDown`): once the code has taken the
    /// key in the latch and had a moment (2000 cycles) for it, as `type`'s
    /// keys; or a frame's cycles after that key went in, read or not.
    private func typeHeldBackKey() {
        let now = cpu.cycles
        guard keyboard.latch & 0x80 == 0 ? now >= nextTypedKey : !keyInLatchIsNew(at: now) else { return }
        let key = heldBack.removeFirst()
        keyboard.keyDown(key.ascii, id: key.id, at: now)
        if key.up { keyboard.keyUp(id: key.id) }
        lastKeyCycle = now
    }

    /// $C000 read at `cycle` (by a host's routine in place of the code):
    /// the latch, a held key typed again if it repeated.
    public func readKeyboard(at cycle: UInt64) -> UInt8 {
        keyboard.update(at: cycle)
        return keyboard.latch
    }

    /// $C010 at `cycle`: the strobe cleared.  The //e reads any-key-down in
    /// bit 7 and the key below.
    @discardableResult
    public func clearKeyStrobe(at cycle: UInt64) -> UInt8 {
        keyboard.update(at: cycle)
        if keyboard.latch & 0x80 != 0 { nextTypedKey = cycle + 2000 }
        keyboard.latch &= 0x7F
        return (isIIe && keyboard.anyKeyDown ? 0x80 : 0) | keyboard.latch
    }

    // MARK: game port

    /// $C070 at `cycle` (by a host's routine in place of the code): the
    /// paddles' timers start (`GamePort`).
    public func triggerPaddles(at cycle: UInt64) {
        gamePort.trigger(at: cycle)
    }

    /// Paddle `n`'s timer runs at `cycle` ($C064 + n, bit 7).
    public func paddleRunning(_ n: Int, at cycle: UInt64) -> Bool {
        gamePort.running(n, at: cycle)
    }

    /// Types `text` key by key, as fast as the code takes them.  Newlines are
    /// RETURN; the ][ and ][+ have no lower case (the //e has).
    public func type(_ text: String) {
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            guard var c = scalar.isASCII ? UInt8(scalar.value) : nil else { continue }
            if c == 0x0A { c = 0x0D }
            if c == 0x09 { c = 0x20 }
            if !isIIe, (0x61 ... 0x7A).contains(c) { c -= 0x20 }
            typeAhead.append(c)
        }
    }

    public var isTyping: Bool { !typeAhead.isEmpty }

    /// Keys the code hasn't read yet: one in the latch, keys typed fast
    /// held back (`keyDown`), `type`'s.
    public var hasUnreadKeys: Bool { keyboard.latch & 0x80 != 0 || !heldBack.isEmpty || !typeAhead.isEmpty }

    // MARK: speaker

    /// The clicks since the last call, in order (empty unless `clicks` is set).
    public func takeClicks() -> [UInt64] {
        guard let taken = clicks else { return [] }
        clicks = []
        return taken
    }

    /// The Mockingboards and the Phasor keep their writes to their sound
    /// chips for the sound (`MockingboardCard.writes`, `takePSGWrites`), as
    /// `clicks` the speaker's clicks.
    public var recordsPSGWrites: Bool {
        get { mockingboard.writes != nil }
        set {
            for card in mockingboards { card.writes = newValue ? [] : nil }
            phasor.writes = newValue ? [] : nil
        }
    }

    /// A Mockingboard or the Phasor has writes not yet taken (`takePSGWrites`).
    public var hasPSGWrites: Bool {
        mockingboards.contains { $0.writes?.isEmpty == false } || phasor.writes?.isEmpty == false
    }

    /// The Mockingboards' and the Phasor's writes to their sound chips since
    /// the last call, in order (empty unless `recordsPSGWrites`): the first
    /// Mockingboard's chips 0 and 1, the second's 2 and 3, the Phasor's 4-7
    /// (`PSGWrite.chip`).
    public func takePSGWrites() -> [PSGWrite] {
        var second = mockingboards[1].takeWrites()
        for i in second.indices { second[i].chip += 2 }
        var third = phasor.takeWrites()
        for i in third.indices { third[i].chip += 4 }
        return Self.merge(Self.merge(mockingboards[0].takeWrites(), second), third)
    }

    /// `first` and `second`, each in order of their cycles, merged.
    private static func merge(_ first: [PSGWrite], _ second: [PSGWrite]) -> [PSGWrite] {
        guard !second.isEmpty else { return first }
        guard !first.isEmpty else { return second }
        var merged: [PSGWrite] = []
        merged.reserveCapacity(first.count + second.count)
        var (i, j) = (0, 0)
        while i < first.count || j < second.count {
            if j == second.count || i < first.count && first[i].cycle <= second[j].cycle {
                merged.append(first[i])
                i += 1
            } else {
                merged.append(second[j])
                j += 1
            }
        }
        return merged
    }

    /// The next key of `typeAhead` once the code has taken the last one and
    /// had a moment (2000 cycles) for it.
    private func typeNextKey() {
        guard keyboard.latch & 0x80 == 0, cpu.cycles >= nextTypedKey else { return }
        keyboard.press(typeAhead.removeFirst())
        lastKeyCycle = cpu.cycles
    }

    // MARK: memory map

    private func read(_ a: UInt16) -> UInt8 {
        if a >= 0xD000 {
            guard !cardReadsRAM else {
                return auxLanguageCardMissing ? Self.noAuxByte : languageCard.ram[languageCard.offset(a)]
            }
            let byte = rom[Int(a) - 0xD000 + romOffset]
            return noSlotClockEnabled && a >= 0xF800 && !isIIe && !cardWritesRAM
                ? noSlotClock.access(a, byte: byte, now: clockTime) : byte
        }
        if a < 0xC000 {                                                // a host's I/O page; a native's layer
            return discards && a >= 0x2000 && a < 0x6000 ? drawnRead(a) : cpu.mem[Int(a)]
        }
        if a < 0xC100 { return io(a, write: false, value: 0) }
        if isIIe, let byte = internalROM(a) {
            if a == 0xCFFF { expansionSlot = 0 }
            return noSlotClockEnabled && isUnderNoSlotClock(a) ? noSlotClock.access(a, byte: byte, now: clockTime) : byte
        }
        let slot = Int(a >> 8) - 0xC0
        if slot < 8 {
            if expansionSlots & 1 << slot != 0 { expansionSlot = slot }
            guard let card = slots[slot] else { return 0 }
            if pageRegisterSlots & 1 << slot != 0 {
                return card.pageAccess(Int(a & 0xFF), write: false, value: 0, cycles: cpu.cycles)
            }
            // its ROM page (`putROMPage`)
            return card.romShown && !(diskROMHidden && card.isBootDevice) ? cpu.mem[Int(a)] : 0
        }
        defer { if a == 0xCFFF { expansionSlot = 0 } }
        guard expansionSlot != 0, let rom = slots[expansionSlot]?.expansionROM else { return 0 }
        return rom[Int(a) - 0xC800]
    }

    /// `a` is where the No-Slot Clock is on the //e: its internal ROM at
    /// $C300-$C3FF (`internalROM` has it there) and $C800-$C8FF with INTCXROM.
    private func isUnderNoSlotClock(_ a: UInt16) -> Bool {
        let page = a >> 8
        return page == 0xC3 || page == 0xC8 && iie.intCXROM
    }

    private func write(_ a: UInt16, _ value: UInt8) {
        if a >= 0xD000 {
            if cardWritesRAM, !auxLanguageCardMissing { languageCard.ram[languageCard.offset(a)] = value }
            if romIsRAM {
                if !cardReadsRAM { rom[Int(a) - 0xD000 + romOffset] = value }   // where it is read
            } else if noSlotClockEnabled && a >= 0xF800 && !isIIe && !cardReadsRAM && !cardWritesRAM {
                _ = noSlotClock.access(a, byte: 0, now: clockTime)
            }
        } else if a < 0xC000 {
            if discards && a >= 0x2000 && a < 0x6000 { return drawnWrite(a, value) }
            let page = Int(a >> 8)
            let aux = isIIe && banks(of: page).write
            if aux && noAuxCard { return }                              // no card: nowhere
            if aux == (isIIe && auxInMemory[page]) {                    // a host's I/O page
                let old = cpu.mem[Int(a)]
                cpu.mem[Int(a)] = value
                if cpu.watchedPages[page] { pageWritten(a, old: old, new: value) }
            } else {
                banks[(aux ? 0xC000 : 0) + Int(a)] = value                // the //e: the bank not in `cpu.mem`
            }
        } else if a < 0xC100 {
            _ = io(a, write: true, value: value)
        } else {
            if isIIe && noSlotClockEnabled && isUnderNoSlotClock(a) && internalROMShown(a) {
                _ = noSlotClock.access(a, byte: 0, now: clockTime)
            }
            if a < 0xC800 {
                let slot = Int(a >> 8) & 7
                let cardShown = !(isIIe && internalROMShown(a))
                if expansionSlots & 1 << slot != 0 && cardShown { expansionSlot = slot }
                if pageRegisterSlots & 1 << slot != 0 && cardShown, let card = slots[slot] {
                    _ = card.pageAccess(Int(a & 0xFF), write: true, value: value, cycles: cpu.cycles)
                }
            } else if a == 0xCFFF {
                iie.intC8ROM = false
                expansionSlot = 0
            }
        }
    }

    /// The //e's internal ROM is the one at `a` ($C100-$CFFF), as `internalROM` has it.
    private func internalROMShown(_ a: UInt16) -> Bool {
        let page = a >> 8
        return iie.intCXROM || page == 0xC3 && !iie.slotC3ROM || page >= 0xC8 && iie.intC8ROM
    }

    /// Where the $D000-$FFFF ROM starts in `rom` (the //e's has $C000-$CFFF first).
    private var romOffset: Int { rom.count - 0x3000 }

    /// The //e's own ROM at $C100-$CFFF, where it is switched in: all of it
    /// (INTCXROM); $C300 (the 80-column firmware) unless SLOTC3ROM, which
    /// also brings in its $C800-$CFFF until $CFFF is touched.  Nil: the slots'.
    private func internalROM(_ a: UInt16) -> UInt8? {
        guard !romIsRAM || internalROMLoaded else { return nil }
        let byte = rom[Int(a) - 0xC000]
        let page = a >> 8
        defer { if a == 0xCFFF { iie.intC8ROM = false } }
        if iie.intCXROM { return byte }
        if page == 0xC3 {
            guard !iie.slotC3ROM else { return nil }
            iie.intC8ROM = true
            return byte
        }
        return page >= 0xC8 && iie.intC8ROM ? byte : nil
    }

    /// The //e's switches as `new`, memory mapped by them: ALTZP swaps the
    /// language card's RAM for the other bank's.
    private func setIIeSwitches(_ new: IIeSwitches) {
        let swapsCard = new.altZP != iie.altZP
        if swapsCard { unmapLanguageCard() }
        iie = new
        if swapsCard {
            swap(&languageCard.ram, &otherLanguageCardRAM)
            mapLanguageCard()
        }
        mapAuxMemory()
    }

    // MARK: the //e's aux memory

    /// The banks page `page` (below $C0) is read from and written to, aux
    /// (true) or main: the zero page and the stack by ALTZP; with 80STORE the
    /// text page 1 ($04-$07), and hi-res page 1 ($20-$3F) while HIRES is on,
    /// by PAGE2; the rest by RAMRD and RAMWRT.
    @inline(__always) private func banks(of page: Int) -> (read: Bool, write: Bool) {
        if page < 0x02 { return (iie.altZP, iie.altZP) }
        if iie.store80, page >= 0x04 && page < 0x08 || video.hires && page >= 0x20 && page < 0x40 {
            return (video.page2, video.page2)
        }
        return (iie.ramRead, iie.ramWrite)
    }

    /// After a switch of the //e's memory: each page of `cpu.mem` below $C000
    /// holds the bank the CPU reads there (a page whose bank changed swapped
    /// with `banks`), and its writes go through `write` when they go to the
    /// other bank (the CPU's `ioWritePages`), or to aux with no card (they
    /// go nowhere).  Code reading main memory and writing aux runs as fast
    /// as any.
    private func mapAuxMemory() {
        guard isIIe else { return }
        cpu.mem.withUnsafeMutableBufferPointer { mem in
            banks.withUnsafeMutableBufferPointer { stored in
                for page in 0 ..< 0xC0 {
                    let (read, write) = banks(of: page)
                    if read != auxInMemory[page] {
                        let a = page << 8, inMemory = mem.baseAddress! + a
                        (stored.baseAddress! + (read ? 0 : 0xC000) + a).update(from: inMemory, count: 0x100)
                        inMemory.update(from: stored.baseAddress! + (read ? 0xC000 : 0) + a, count: 0x100)
                        auxInMemory[page] = read
                    }
                    cpu.ioWritePages[page] = read != write || write && noAuxCard
                }
            }
        }
    }

    /// Aux memory as the card goes in (zeros) or out, or at power-on: the
    /// bank below $C000, with the pages of it `cpu.mem` holds, `noAuxByte`
    /// without the card; the language card's aux RAM cleared (unmapped:
    /// `unmapLanguageCard`).
    private func clearAuxMemory() {
        guard isIIe else { return }
        let fill = noAuxCard ? Self.noAuxByte : 0
        banks.withUnsafeMutableBufferPointer { UnsafeMutableBufferPointer(rebasing: $0[0xC000...]).update(repeating: fill) }
        for page in 0 ..< 0xC0 where auxInMemory[page] {
            cpu.mem.replaceSubrange(page << 8 ..< page << 8 + 0x100, with: repeatElement(fill, count: 0x100))
        }
        if iie.altZP {
            languageCard.ram = [UInt8](repeating: 0, count: 0x4000)
        } else {
            otherLanguageCardRAM = [UInt8](repeating: 0, count: 0x4000)
        }
    }

    /// The language card's RAM the CPU switched to is the aux bank (ALTZP)
    /// and there's no card there: it reads `noAuxByte`, isn't written.
    @inline(__always) private var auxLanguageCardMissing: Bool { noAuxCard && iie.altZP }

    /// The display switches as the screen shows them: with 80STORE on, page 1
    /// (PAGE2 picks a bank then).
    public var displayMode: VideoMode {
        var mode = video
        if iie.store80 { mode.page2 = false }
        return mode
    }

    /// Main memory (`aux` false) or aux memory below $C000 as it is: 48K.
    /// Aux is the //e's only (else empty).
    public func ram(aux: Bool = false) -> [UInt8] {
        guard isIIe else { return aux ? [] : Array(cpu.mem[0 ..< 0xC000]) }
        syncBanks()
        return Array(banks[aux ? 0xC000 ..< 0x18000 : 0 ..< 0xC000])
    }

    /// Puts `bytes` in main memory from `address` (cut off at $C000),
    /// whichever bank the CPU sees there.
    public func writeMain(_ bytes: some Collection<UInt8>, at address: Int) {
        for (i, byte) in zip(address ..< 0xC000, bytes) {
            if isIIe && auxInMemory[i >> 8] { banks[i] = byte } else { cpu.mem[i] = byte }
        }
    }

    /// `cpu.mem` holds aux memory's `page` (main memory's is in `banks`).
    @inline(__always) func isAuxInMemory(_ page: Int) -> Bool { auxInMemory[page] }

    /// Main memory's `page` where `cpu.mem` holds aux memory's.
    func mainBankPage(_ page: Int) -> ArraySlice<UInt8> { banks[page << 8 ..< page << 8 + 0x100] }

    /// `banks` up to date: the pages `cpu.mem` holds copied there (they
    /// stay in `cpu.mem`).
    private func syncBanks() {
        cpu.mem.withUnsafeBufferPointer { mem in
            banks.withUnsafeMutableBufferPointer { stored in
                for page in 0 ..< 0xC0 {
                    let a = page << 8
                    (stored.baseAddress! + (auxInMemory[page] ? 0xC000 : 0) + a).update(from: mem.baseAddress! + a, count: 0x100)
                }
            }
        }
    }

    /// Runs `body` on main and aux memory as they are (aux nil but on the
    /// //e), for the display.
    func withMemory<R>(_ body: (_ main: UnsafePointer<UInt8>, _ aux: UnsafePointer<UInt8>?) -> R) -> R {
        guard isIIe else { return cpu.mem.withUnsafeBufferPointer { body($0.baseAddress!, nil) } }
        syncBanks()
        return banks.withUnsafeBufferPointer { body($0.baseAddress!, $0.baseAddress! + 0xC000) }
    }

    /// $C000-$C00F written on the //e: switch n/2 off (even) or on (odd).
    private func setIIeSwitch(_ n: Int) {
        let on = n & 1 != 0
        var s = iie
        switch n >> 1 {
        case 0: s.store80 = on
        case 1: s.ramRead = on
        case 2: s.ramWrite = on
        case 3: s.intCXROM = on
        case 4: s.altZP = on
        case 5: s.slotC3ROM = on
        case 6: video.col80 = on
        default: video.altCharset = on
        }
        if s != iie { setIIeSwitches(s) }
    }

    /// $C011-$C01F on the //e: a switch in bit 7, the last key below.
    private func iieStatus(_ n: Int) -> UInt8 {
        let on: Bool
        switch n {
        case 0x1: on = languageCard.bank2
        case 0x2: on = languageCard.readsRAM
        case 0x3: on = iie.ramRead
        case 0x4: on = iie.ramWrite
        case 0x5: on = iie.intCXROM
        case 0x6: on = iie.altZP
        case 0x7: on = iie.slotC3ROM
        case 0x8: on = iie.store80
        case 0x9: on = cpu.cycles % UInt64(Apple2Machine.cyclesPerFrame) < 192 * 65    // not in the vertical blank
        case 0xA: on = video.text
        case 0xB: on = video.mixed
        case 0xC: on = video.page2
        case 0xD: on = video.hires
        case 0xE: on = video.altCharset
        default: on = video.col80
        }
        return (on ? 0x80 : 0) | keyboard.latch & 0x7F
    }

    /// $C000-$C0FF: a read, or a write of `value`; both throw the switches.
    private func io(_ a: UInt16, write: Bool, value: UInt8) -> UInt8 {
        if let ioHook, let byte = ioHook(a, write, value) { return byte }
        let low = Int(a & 0xFF)
        switch low >> 4 {
        case 0x0:
            if write && isIIe { setIIeSwitch(low) }
            let latch = readKeyboard(at: cpu.cycles)
            // BASIC waits for a key: the slot scan is over (a read: the //e's
            // reset writes here, to its memory switches, before the scan)
            if !write, latch & 0x80 == 0 { diskROMHidden = false }
            return latch
        case 0x1:
            if isIIe && low != 0x10 { return write ? 0 : iieStatus(low & 0xF) }
            return clearKeyStrobe(at: cpu.cycles)
        case 0x3:
            speakerClicks += 1
            clicks?.append(cpu.cycles)
        case 0x5:
            let was = video
            video.set(low & 0xF)
            if case 8 ... 0xD = low & 0xF {
                let bit: UInt8 = 1 << ((low & 7) >> 1)
                annunciators = low & 1 != 0 ? annunciators | bit : annunciators & ~bit
            }
            // the //e's 80STORE: PAGE2 (and HIRES) pick the bank of the text and hi-res page 1
            if iie.store80, video.page2 != was.page2 || video.hires != was.hires { mapAuxMemory() }
        case 0x6:
            switch low & 7 {
            case 1 ... 3: return gamePort.button((low & 7) - 1) ? 0x80 : 0
            case 4 ... 7: return paddleRunning((low & 7) - 4, at: cpu.cycles) ? 0x80 : 0
            default: return 0                   // cassette in
            }
        case 0x7:
            if isIIe && low == 0x7F && !write { return video.dhires ? 0x80 : 0 }   // RDDHIRES
            triggerPaddles(at: cpu.cycles)
        case 0x8:
            if let card = slots[LanguageCard.slot] {
                _ = card.access(low & 0xF, write: write, value: value, cycles: cpu.cycles)
                mapLanguageCard()
            }
        case diskSwitches:
            // the Disk II straight (a final class): disk code reads $C0EC tens of thousands of times a second
            return disk.access(low & 0xF, write: write, value: value, cycles: cpu.cycles)
        case 0x9 ... 0xF:
            return slots[(low >> 4) - 8]?.access(low & 0xF, write: write, value: value, cycles: cpu.cycles) ?? 0
        default:
            break                               // cassette out, strobe
        }
        return 0
    }

    // MARK: inspecting

    /// The 16K of the language card: $D000 bank 1, $D000 bank 2, $E000-$FFFF
    /// (the //e's main bank, whatever ALTZP picks).
    public var languageCardRAM: [UInt8] {
        if iie.altZP { return otherLanguageCardRAM }
        guard let bank2 = mappedBank2 else { return languageCard.ram }
        var ram = languageCard.ram
        ram.replaceSubrange(bank2 ? 0x1000 ..< 0x2000 : 0 ..< 0x1000, with: cpu.mem[0xD000 ..< 0xE000])
        ram.replaceSubrange(0x2000 ..< 0x4000, with: cpu.mem[0xE000 ..< 0x10000])
        return ram
    }

    /// The language card's $D000 bank selected: 1 or 2.
    public var languageCardBank: Int { languageCard.bank2 ? 2 : 1 }

    /// The language card's RAM is read at $D000-$FFFF (not the ROM).
    public var readsLanguageCardRAM: Bool { languageCard.readsRAM }

    /// What the CPU reads at `address`, without throwing a switch ($C0xx
    /// reads as 0).
    public func peek(_ address: UInt16) -> UInt8 {
        address >= 0xD000 ? (cpu.ioPages[Int(address >> 8)] ? read(address) : cpu.mem[Int(address)])
            : address >= 0xC000 ? 0 : cpu.mem[Int(address)]
    }

    var languageCardState: String { languageCard.description }

    /// The soft switches as they are, for a debugger's view.
    public var switches: Switches {
        Switches(video: video, annunciators: (0 ..< 4).map { $0 == 3 ? !video.dhires : annunciators >> $0 & 1 != 0 },
                 store80: iie.store80, ramRead: iie.ramRead, ramWrite: iie.ramWrite, intCXROM: iie.intCXROM,
                 altZP: iie.altZP, slotC3ROM: iie.slotC3ROM, languageCardBank2: languageCard.bank2,
                 languageCardReadsRAM: languageCard.readsRAM, languageCardWritesRAM: languageCard.writesRAM)
    }

    /// Throws the soft switch at `address` ($C000-$C0FF) as a program does:
    /// the //e's $C000-$C00F written (with 0), the others read – a language
    /// card's odd switch twice, which enables writing to its RAM.  A slot's
    /// switches ($C090-$C0FF) are left alone.
    public func throwSwitch(_ address: UInt16) {
        let low = Int(address & 0xFF)
        guard address & 0xFF00 == 0xC000, low < 0x90 else { return }
        if low < 0x10 {
            if isIIe { _ = io(address, write: true, value: 0) }
        } else {
            _ = io(address, write: false, value: 0)
            if low >> 4 == 0x8, low & 1 != 0 { _ = io(address, write: false, value: 0) }
        }
    }

    /// The //e's switches that are on: "RAMWRT 80STORE INTCXROM".
    var iieState: String {
        let on = [("80STORE", iie.store80), ("RAMRD", iie.ramRead), ("RAMWRT", iie.ramWrite), ("ALTZP", iie.altZP),
                  ("INTCXROM", iie.intCXROM), ("SLOTC3ROM", iie.slotC3ROM), ("PAGE2", video.page2),
                  ("80COL", video.col80), ("DHIRES", video.dhires), ("ALTCHARSET", video.altCharset)]
        return on.filter(\.1).map(\.0).joined(separator: " ")
    }

    /// It has its model's ROM (else it's a host's machine, see above).
    public var hasROM: Bool { !romIsRAM }

    /// What is at $D000-$FFFF in the ROM's place: the ROM, or the RAM there
    /// without one (`writeROM`), whatever the language card shows.
    public var romContents: [UInt8] { Array(rom[romOffset...]) }

    /// Where `writeROM` can start: $D000 (the //e: $C100, its internal ROM).
    public var romRAMStart: Int { isIIe ? 0xC100 : 0xD000 }

    /// Puts `bytes` in the RAM in the ROM's place of a machine without ROM,
    /// from `address` ($D000-$FFFF, the //e's from $C100; cut off at $FFFF),
    /// whatever the language card (or INTCXROM) shows there: a ROM's image
    /// loaded to run as the ROM, and ($D000-$FFFF) changed as it runs.  A
    /// machine with its ROM: nothing.
    public func writeROM(_ bytes: some Collection<UInt8>, at address: Int) {
        guard romIsRAM else { return }
        precondition(address >= romRAMStart, isIIe ? "the ROM's place: $C100-$FFFF" : "the ROM's place: $D000-$FFFF")
        for (a, byte) in zip(address ..< 0x10000, bytes) { rom[a - 0xD000 + romOffset] = byte }
        if address < 0xD000 && !bytes.isEmpty { internalROMLoaded = true }
    }

    // MARK: the host's

    /// Puts `memory` in main RAM ($0000-$BFFF; a 64K image's rest is left
    /// out) and `languageCard` (16K, as `languageCardRAM`) in the language
    /// card's RAM (the //e's main bank); the switches stay.
    public func load(memory: [UInt8], languageCard ram: [UInt8]) {
        precondition(memory.count >= 0xC000 && ram.count == 0x4000, "48K (or 64K) of main RAM and the card's 16K")
        writeMain(memory[0 ..< 0xC000], at: 0)
        if iie.altZP {
            otherLanguageCardRAM = ram
        } else {
            unmapLanguageCard()
            languageCard.ram = ram
            mapLanguageCard()
        }
    }

    /// Puts `card` in `slot` (1-7), or takes the host's card there out
    /// (nil): its ROM page is read at $Cn00-$CnFF, its switches are $C080 +
    /// slot × 16 on, its firmware runs where it says (`PeripheralCard`).  The
    /// machine's card in the slot comes out, and none goes in while it is
    /// there (`canPut`).  Not powered on: it goes in as it is.
    public func insert(_ card: PeripheralCard?, slot: Int) {
        precondition((1 ... 7).contains(slot), "slots 1-7")
        hostCards[slot]?.isPlugged = false
        if card != nil, let own = slots[slot], kind(of: own) != nil { plug(own, false) }
        card?.slot = slot
        card?.isPlugged = true
        hostCards[slot] = card
        placeCards()
    }

    /// The card in `slot` (1-7) has another ROM page (`PeripheralCard.romPage`): put it in.
    public func refreshROMPage(slot: Int) {
        precondition((1 ... 7).contains(slot), "slots 1-7")
        putROMPage(slot)
    }

    /// A card's ROM page lies in `cpu.mem` at $Cn00 (the CPU reads it
    /// through `read`, a host's code there as on the Apple): an empty slot's
    /// is zeros.
    private func putROMPage(_ slot: Int) {
        let page = 0xC000 | slot << 8
        let bytes = slots[slot]?.romPage ?? []
        precondition(bytes.isEmpty || bytes.count == 0x100, "a card's ROM page is 256 bytes")
        cpu.mem.replaceSubrange(page ..< page + 0x100, with: bytes.isEmpty ? [UInt8](repeating: 0, count: 0x100) : bytes)
    }

    /// An independent machine in the same state: memory, the switches, the
    /// devices, the drives and their disks, the CPU's registers and cycles,
    /// the hooks, natives and their switches, the layers of the hi-res
    /// pages' bytes (`layer(at:)`) with their hidden and passed dots, and
    /// the bits the registers hold of them (`BitFlow`).  The cards are
    /// copied as they copy themselves (`PeripheralCard.copy`: a host's is
    /// the same card, keeping its own state); the host's `ioHook`, `onTrap`,
    /// `onPageWrite` and `host`, and the CPU's traps it set
    /// itself and its watches, aren't copied.
    public func copy() -> Apple2Machine {
        let c = Apple2Machine(model: model, rom: romIsRAM ? nil : rom, diskROM: diskROM, clockROM: thunderClock.rom)
        c.rom = rom
        c.internalROMLoaded = internalROMLoaded
        c.cpu.mem = cpu.mem
        c.cpu.ioPages = restingIOPages            // a copy made inside a native's drawing isn't in it
        c.byteLayers = byteLayers
        c.layersUsed = layersUsed
        c.hiddenBits = hiddenBits
        c.passedDots = passedDots
        c.layerHidden = layerHidden
        c.layerSeeThrough = layerSeeThrough
        c.updateFlowTracking()
        // Between a load and its store, the bits the registers hold go on in the copy.
        if flowTracking && c.flowTracking {
            c.flow = flow
            c.flow.store = .init()
        }
        c.updateWatchedPages()
        c.cpu.ioWritePages = cpu.ioWritePages
        c.banks = banks
        c.auxInMemory = auxInMemory
        c.otherLanguageCardRAM = otherLanguageCardRAM
        (c.cpu.a, c.cpu.x, c.cpu.y, c.cpu.sp, c.cpu.p, c.cpu.pc, c.cpu.cycles) = (cpu.a, cpu.x, cpu.y, cpu.sp, cpu.p, cpu.pc, cpu.cycles)
        c.cpu.stopsAtBRK = cpu.stopsAtBRK
        c.languageCard = adopt(languageCard.copy(), like: languageCard)
        c.mappedBank2 = mappedBank2
        c.noAuxCard = noAuxCard
        c.iie = iie
        c.mapLanguageCard()                     // as it is: only its flags
        c.hostCards = hostCards.map { $0.map { adopt($0.copy(), like: $0) } }
        c.disk = adopt(disk.copy(), like: disk)
        c.mouse = adopt(mouse.copy(), like: mouse)
        c.hardDisk = adopt(hardDisk.copy(), like: hardDisk)
        c.thunderClock = adopt(thunderClock.copy(), like: thunderClock)
        c.mockingboards = mockingboards.map { adopt($0.copy(), like: $0) }
        c.phasor = adopt(phasor.copy(), like: phasor)
        c.placeCards()
        c.expansionSlot = expansionSlot
        (c.noSlotClockEnabled, c.noSlotClock) = (noSlotClockEnabled, noSlotClock)
        c.clockTime = clockTime
        c.video = video
        c.annunciators = annunciators
        c.keyboard = keyboard
        c.typeAhead = typeAhead
        c.nextTypedKey = nextTypedKey
        c.heldBack = heldBack
        c.lastKeyCycle = lastKeyCycle
        c.gamePort = gamePort
        c.hooks = hooks
        for address in hooks.hooked { c.refreshTrap(address) }
        c.speakerClicks = speakerClicks
        c.clicks = clicks
        c.diskROMHidden = diskROMHidden
        return c
    }

    /// The machine as it is, to put back later (`restore`), in this run of
    /// the app or a later one (`State`).
    public var state: State {
        var keys = keyboard
        keys.releaseAll()
        return State(model: model.rawValue, a: cpu.a, x: cpu.x, y: cpu.y, sp: cpu.sp, p: cpu.p, pc: cpu.pc,
                     cycles: cpu.cycles, stopsAtBRK: cpu.stopsAtBRK, memory: Data(cpu.mem),
                     ioPages: restingIOPages, ioWritePages: cpu.ioWritePages, banks: Data(banks),
                     auxInMemory: auxInMemory, otherLanguageCardRAM: Data(otherLanguageCardRAM),
                     languageCard: languageCard.copy(), languageCardEnabled: languageCardEnabled, diskIIEnabled: diskIIEnabled,
                     mappedBank2: mappedBank2, iie: iie, video: video,
                     annunciators: annunciators, diskROMHidden: diskROMHidden, disk: disk.state, keyboard: keys, typeAhead: Data(typeAhead),
                     nextTypedKey: nextTypedKey, gamePort: gamePort, mouseEnabled: mouseEnabled, mouse: mouse.copy(),
                     hardDiskEnabled: hardDiskEnabled, thunderClockEnabled: thunderClockEnabled, thunderClock: thunderClock.chip,
                     noSlotClockEnabled: noSlotClockEnabled, noSlotClock: noSlotClock, expansionSlot: expansionSlot,
                     verticalBlanks: mouse.verticalBlanks, speakerClicks: speakerClicks,
                     mockingboardEnabled: mockingboards[0].isPlugged, mockingboard: mockingboards[0].copy(),
                     diskIISlot: disk.slot, thunderClockSlot: thunderClock.slot, mockingboardSlot: mockingboards[0].slot,
                     secondMockingboardEnabled: mockingboards[1].isPlugged, secondMockingboard: mockingboards[1].copy(),
                     secondMockingboardSlot: mockingboards[1].slot,
                     phasorEnabled: phasor.isPlugged, phasor: phasor.copy(), phasorSlot: phasor.slot,
                     auxCardEnabled: auxCardEnabled,
                     romRAM: romIsRAM ? Data(rom) : nil)
    }

    /// Puts the machine in `state`, one of a machine of this model; throws
    /// (`State.Problem`), the machine as it was, for another version, model,
    /// or a state that doesn't add up.  The host's cards, hooks and traps
    /// stay as they are, and the hard disk's images (the state has none);
    /// `clicks` starts again (empty, if it was there).
    public func restore(_ state: State) throws {
        guard state.version == State.currentVersion else { throw State.Problem.otherVersion(state.version) }
        guard state.model == model.rawValue else { throw State.Problem.otherModel(state.model) }
        guard state.memory.count == cpu.mem.count, state.banks.count == banks.count,
              state.ioPages.count == cpu.ioPages.count, state.ioWritePages.count == cpu.ioWritePages.count,
              state.auxInMemory.count == auxInMemory.count, state.otherLanguageCardRAM.count == 0x4000,
              state.languageCard.ram.count == 0x4000, [nil, 0x3000, rom.count].contains(state.romRAM?.count),
              state.disk.isValid
        else { throw State.Problem.damaged }
        cpu.mem = [UInt8](state.memory)
        if romIsRAM, let ram = state.romRAM {           // a //e's saved before it had $C000-$CFFF: 12K
            rom.replaceSubrange((rom.count - ram.count)..., with: ram)
            internalROMLoaded = romOffset > 0 && rom[0x100 ..< romOffset].contains { $0 != 0 }
        }
        cpu.ioPages = state.ioPages
        cpu.ioWritePages = state.ioWritePages
        (cpu.a, cpu.x, cpu.y, cpu.sp, cpu.p, cpu.pc) = (state.a, state.x, state.y, state.sp, state.p, state.pc)
        cpu.cycles = state.cycles
        cpu.stopsAtBRK = state.stopsAtBRK
        banks = [UInt8](state.banks)
        auxInMemory = state.auxInMemory
        otherLanguageCardRAM = [UInt8](state.otherLanguageCardRAM)
        languageCard = adopt(state.languageCard.copy(), like: languageCard)
        languageCard.isPlugged = state.languageCardEnabled ?? true
        mappedBank2 = state.mappedBank2
        noAuxCard = isIIe && state.auxCardEnabled == false
        iie = state.iie
        mapLanguageCard()                       // as it is: only its flags
        video = state.video
        annunciators = state.annunciators ?? 0
        diskROMHidden = state.diskROMHidden
        disk.restore(state.disk)
        disk.isPlugged = state.diskIIEnabled ?? true
        disk.slot = state.diskIISlot ?? DiskII.slot
        hardDisk.isPlugged = state.hardDiskEnabled ?? false
        keyboard = state.keyboard
        typeAhead = [UInt8](state.typeAhead)
        nextTypedKey = state.nextTypedKey
        heldBack = []
        lastKeyCycle = 0
        gamePort = state.gamePort
        mouse = adopt(state.mouse.copy(), like: mouse)
        mouse.isPlugged = state.mouseEnabled
        mouse.verticalBlanks = state.verticalBlanks
        thunderClock.isPlugged = thunderClock.rom != nil && state.thunderClockEnabled == true
        thunderClock.slot = state.thunderClockSlot ?? ThunderClockCard.slot
        thunderClock.chip = state.thunderClock ?? UPD1990AC(offset: thunderClock.chip.offset)
        noSlotClockEnabled = state.noSlotClockEnabled ?? false
        noSlotClock = state.noSlotClock ?? NoSlotClock()
        let recordsPSG = recordsPSGWrites
        let boards = [(state.mockingboard, state.mockingboardEnabled, state.mockingboardSlot),
                      (state.secondMockingboard, state.secondMockingboardEnabled, state.secondMockingboardSlot)]
        mockingboards = zip(mockingboards, boards).map { card, saved in
            let restored = adopt(saved.0?.copy() ?? MockingboardCard(), like: card)
            restored.isPlugged = saved.1 ?? false
            restored.slot = saved.2 ?? MockingboardCard.slots[0]
            return restored
        }
        phasor = adopt(state.phasor?.copy() ?? PhasorCard(), like: phasor)
        phasor.isPlugged = state.phasorEnabled ?? false
        phasor.slot = state.phasorSlot ?? PhasorCard.slot
        if state.mockingboardSlot == nil {
            // saved before the cards moved: the first free of 4, 5, 2, else out
            let taken = Set(([mouse, disk, hardDisk, thunderClock] + hostCards.compactMap { $0 }).filter(\.isPlugged).map(\.slot))
            if let free = MockingboardCard.slots.first(where: { !taken.contains($0) }) {
                mockingboards[0].slot = free
            } else {
                mockingboards[0].isPlugged = false
            }
        }
        // a host's card keeps its slot
        for card in [disk, hardDisk, mouse, thunderClock, phasor] + mockingboards where hostCards[card.slot]?.isPlugged == true {
            card.isPlugged = false
        }
        recordsPSGWrites = recordsPSG
        placeCards()                            // this machine's cards, with the state's
        expansionSlot = expansionSlots & 1 << (state.expansionSlot ?? 0) != 0 ? state.expansionSlot! : 0
        speakerClicks = state.speakerClicks
        if clicks != nil { clicks = [] }
        clearLayers()
    }

    // MARK: the language card in flat memory

    /// The language card's RAM in `cpu.mem` while it is read and written
    /// (the selected $D000 bank and $E000-$FFFF; $D0-$FF no I/O pages) and
    /// is there (not the //e's aux bank without the card): the CPU reaches
    /// it at full speed, and a host reads it there like the rest
    /// of memory.  Otherwise `languageCard.ram` holds it and the CPU goes
    /// through `read`/`write` (the ROM, or RAM write-protected).  Called after
    /// every switch of the card; a bank switch swaps $D000-$DFFF.
    private func mapLanguageCard() {
        (cardReadsRAM, cardWritesRAM) = (languageCard.readsRAM, languageCard.writesRAM)
        let flat = cardReadsRAM && cardWritesRAM && !auxLanguageCardMissing
        let bank2 = languageCard.bank2
        if let mapped = mappedBank2 {
            if flat && mapped == bank2 { return }
            languageCard.ram.replaceSubrange(mapped ? 0x1000 ..< 0x2000 : 0 ..< 0x1000, with: cpu.mem[0xD000 ..< 0xE000])
            if !flat { unmapLanguageCard() }
        }
        guard flat else { return }
        cpu.mem.replaceSubrange(0xD000 ..< 0xE000, with: languageCard.ram[bank2 ? 0x1000 ..< 0x2000 : 0 ..< 0x1000])
        if mappedBank2 == nil {
            cpu.mem.replaceSubrange(0xE000 ..< 0x10000, with: languageCard.ram[0x2000 ..< 0x4000])
            for page in 0xD0 ... 0xFF { cpu.ioPages[page] = false }
        }
        mappedBank2 = bank2
    }

    /// The language card's RAM back from `cpu.mem` into `languageCard.ram`,
    /// $D0-$FF I/O pages again.
    private func unmapLanguageCard() {
        guard let bank2 = mappedBank2 else { return }
        languageCard.ram.replaceSubrange(bank2 ? 0x1000 ..< 0x2000 : 0 ..< 0x1000, with: cpu.mem[0xD000 ..< 0xE000])
        languageCard.ram.replaceSubrange(0x2000 ..< 0x4000, with: cpu.mem[0xE000 ..< 0x10000])
        for page in 0xD0 ... 0xFF { cpu.ioPages[page] = true }
        mappedBank2 = nil
    }

    // MARK: text on the screen

    /// Fills text page 1 ($0400-$07FF, main memory) with spaces.
    public func cls() {
        writeMain(repeatElement(0xA0, count: 0x400), at: 0x400)
    }

    /// Writes `text` on text page 1, row `y` (0-23) from column `x` (nil:
    /// centred), cut off at the row's ends; a character past ASCII (or a
    /// control character) as `?`.  `uppercased` nil: on the ][ and ][+,
    /// which have no lower case.  `cls`: the screen cleared first.  It shows
    /// while the screen is in text mode (as at power-on).
    public func print(_ text: String, atX x: Int? = nil, y: Int = 12, uppercased: Bool? = nil, cls: Bool = true) {
        if cls { self.cls() }
        guard (0 ..< 24).contains(y) else { return }
        let text = (uppercased ?? !isIIe) ? text.uppercased() : text
        var bytes = text.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 ? UInt8($0.value) | 0x80 : 0xBF }
        let x = x ?? (40 - bytes.count) / 2
        if x < 0 { bytes.removeFirst(min(-x, bytes.count)) }
        let column = max(x, 0)
        let count = min(bytes.count, 40 - column)
        guard count > 0 else { return }
        writeMain(bytes.prefix(count), at: Screen.textAddress(row: y, page2: false) + column)
    }
}

/// The display switches $C050-$C057 (and the //e's ALTCHARSET, 80COL and
/// DHIRES).
public nonisolated struct VideoMode: Equatable, Sendable, Codable, CustomStringConvertible {
    public var text = true
    public var mixed = false
    /// PAGE2.  With the //e's 80STORE on it picks the bank of page 1 and page
    /// 1 is shown (`Apple2Machine.displayMode`).
    public var page2 = false
    public var hires = false
    /// The //e's second character set: inverse lower case for flashing.
    public var altCharset = false
    /// The //e's 80 columns ($C00D): 80-column text, and with `dhires` double
    /// hi-res or double lo-res.
    public var col80 = false
    /// The //e's DHIRES (annunciator 3 off, $C05E; on $C05F).
    public var dhires = false
    /// How an RGB card (the Video-7 kind: Apple's Extended 80-Column
    /// Text/AppleColor card, Le Chat Mauve) shows double hi-res on an RGB
    /// monitor (`Screen.Style.filled`).
    public var rgb = RGBMode.color
    /// The RGB card's two flags, clocked in by `set`.
    private var rgbFlags = 0, an3Off = false

    /// An RGB card's double hi-res modes.  A program picks one turning
    /// annunciator 3 off then on ($C05E, $C05F) twice, each time with 80COL
    /// off for a 1, on for a 0: 00 colour, 11 monochrome, 10 mixed (01, 160
    /// pixels a line on some cards, shows as colour).
    public enum RGBMode: Sendable, Codable {
        /// 140 pixels a line of 4 dots each.
        case color
        /// The 560 dots in black and white.
        case monochrome
        /// A byte with bit 7 set in colour, else its dots in black and white.
        case mixed
    }

    /// What the screen shows: "Hi-res mixed", "80-column text", "Double hi-res".
    public var description: String {
        let graphics = (col80 && dhires ? "Double " : "") + (hires ? "hi-res" : "lo-res")
        let name = text ? (col80 ? "80-column text" : "Text") : graphics.prefix(1).uppercased() + graphics.dropFirst()
        return name + (mixed && !text ? " mixed" : "")
    }

    /// The RGB card back to colour, as RESET leaves it.
    mutating func resetRGB() { (rgb, rgbFlags, an3Off) = (.color, 0, false) }

    mutating func set(_ n: Int) {
        switch n {
        case 0: text = false
        case 1: text = true
        case 2: mixed = false
        case 3: mixed = true
        case 4: page2 = false
        case 5: page2 = true
        case 6: hires = false
        case 7: hires = true
        case 0xE: dhires = true
        case 0xF:
            dhires = false
            if an3Off {                         // the RGB card clocks in !80COL
                rgbFlags = (rgbFlags << 1 & 3) | (col80 ? 0 : 1)
                rgb = [.color, .color, .mixed, .monochrome][rgbFlags]
            }
        default: break                          // the other annunciators
        }
        if n & 0xE == 0xE { an3Off = n == 0xE }
    }
}

/// The soft switches at a moment (`Apple2Machine.switches`): the display's,
/// the annunciators, the //e's for memory and ROM, the language card's.
public nonisolated struct Switches: Equatable, Sendable {
    /// $C050-$C057, $C05E/F, and the //e's 80COL ($C00C/D) and ALTCHARSET
    /// ($C00E/F) – PAGE2 as set (with 80STORE on, page 1 is shown).
    public var video = VideoMode()
    /// Annunciators 0-3 on ($C058-$C05F); the 4th is DHIRES off.
    public var annunciators = [false, false, false, true]
    /// The //e's: 80STORE ($C000/1), RAMRD (aux read, $C002/3), RAMWRT (aux
    /// written, $C004/5), INTCXROM ($C006/7), ALTZP ($C008/9), SLOTC3ROM ($C00A/B).
    public var store80 = false, ramRead = false, ramWrite = false, intCXROM = false
    public var altZP = false, slotC3ROM = false
    /// The language card ($C080-$C08F): $D000 bank 2 (else 1), RAM read at
    /// $D000-$FFFF (else ROM), RAM written.
    public var languageCardBank2 = true, languageCardReadsRAM = false, languageCardWritesRAM = true

    public init() {}

    init(video: VideoMode, annunciators: [Bool], store80: Bool, ramRead: Bool, ramWrite: Bool, intCXROM: Bool,
         altZP: Bool, slotC3ROM: Bool, languageCardBank2: Bool, languageCardReadsRAM: Bool,
         languageCardWritesRAM: Bool) {
        (self.video, self.annunciators) = (video, annunciators)
        (self.store80, self.ramRead, self.ramWrite, self.intCXROM) = (store80, ramRead, ramWrite, intCXROM)
        (self.altZP, self.slotC3ROM) = (altZP, slotC3ROM)
        (self.languageCardBank2, self.languageCardReadsRAM, self.languageCardWritesRAM)
            = (languageCardBank2, languageCardReadsRAM, languageCardWritesRAM)
    }

    /// The language card's switch for a bank and what is read and written:
    /// $C080-$C08F (an odd one is thrown twice to enable writing).
    public static func languageCardAddress(bank2: Bool, readsRAM: Bool, writesRAM: Bool) -> UInt16 {
        let n = writesRAM ? (readsRAM ? 3 : 1) : (readsRAM ? 0 : 2)
        return 0xC080 | UInt16(n | (bank2 ? 0 : 8))
    }
}

/// The //e's switches for memory and ROM ($C000-$C00B written, read at
/// $C013-$C018): which bank the CPU reads and writes (`Apple2Machine.banks(of:)`),
/// which ROM is at $C100-$CFFF.
nonisolated struct IIeSwitches: Equatable, Codable {
    var store80 = false, ramRead = false, ramWrite = false, altZP = false
    var intCXROM = false, slotC3ROM = false
    /// $C800-$CFFF is the internal ROM's (since $C3xx was read), until $CFFF.
    var intC8ROM = false
}
