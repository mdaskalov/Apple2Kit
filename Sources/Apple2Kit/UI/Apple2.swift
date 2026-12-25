import CoreGraphics
import Foundation
import MOS6502
import Observation
#if !os(watchOS)
import QuartzCore
#endif
import UniformTypeIdentifiers

/// An Apple ][, ][+ or //e as an app runs it: the hardware (`machine`) run
/// with the display's frames at the Apple's speed (faster while a disk
/// turns, `fastDisk`), its speaker, the disks in and out, binaries loaded
/// into memory, text on the screen, the keyboard, and a status of it all.
/// Show it with `Apple2View`, which runs it:
///
///     @State private var apple = Apple2(model: .apple2Plus)
///     …
///     Apple2View(apple).task {
///         apple.print("Hi!")
///         apple.load(file, at: 0x1100)
///     }
@Observable
public final class Apple2 {
    public typealias Model = Apple2Machine.Model
    /// CPU cycles a second (`Apple2Machine.clock`).
    public static let clock = Apple2Machine.clock

    /// The 6502's registers at a moment.
    public struct Registers: Equatable, Sendable {
        public var pc: UInt16 = 0
        public var a: UInt8 = 0, x: UInt8 = 0, y: UInt8 = 0, sp: UInt8 = 0xFF, p: UInt8 = 0
    }

    /// What a menu shows of a slot (`slots`).
    public struct SlotStatus: Identifiable, Equatable, Sendable {
        /// 1-7.
        public var slot: Int
        public var id: Int { slot }
        /// The machine's card in it; nil: empty, or a host's card (`hostCard`).
        public var kind: CardKind?
        /// The host's card in it (`Apple2Machine.insert`), its name: the slot is the host's.
        public var hostCard: String?
        /// The kinds that can go in (`Apple2Machine.canPut`), in `CardKind`'s
        /// order: a menu greys out the others.
        public var choices: [CardKind]
    }

    /// What a status bar shows of a hard disk drive (`hardDisks`).
    public struct HardDiskStatus: Equatable, Sendable {
        /// Its image's name; nil: none attached.
        public var name: String?
        public var blocks = 0
        /// Read or written in the last quarter of a second.
        public var active = false
        /// WRITE fails (ProDOS's $2B): `setHardDiskWriteProtected`, or `locked`.
        public var writeProtected = false
        /// It can't be written: a `.2mg` that says so, or a file that can't be.
        public var locked = false
        /// It has no file (what is written stays in memory).
        public var inMemory = false
    }

    /// What a status bar shows of a drive.
    public struct DriveStatus: Equatable, Sendable {
        public var name: String?
        public var track = 0
        public var spinning = false
        /// Written to since it was put in or saved, not yet in its file.
        public var modified = false
        public var format = ""
        /// Its write-protect switch is on: DOS says `WRITE PROTECTED`
        /// (`setWriteProtected`).
        public var writeProtected = false
        /// It can't be written: the image says so (a `.woz`), or its file
        /// can't be (the switch stays on).
        public var locked = false
    }

    /// The hardware: CPU, memory, switches, drives, cards (`Apple2Machine`).
    /// Another `model` puts in a new one.
    public private(set) var machine: Apple2Machine
    /// The machine; another one restarts with the same disks.
    public var model: Model {
        didSet { if model != machine.model { switchModel() } }
    }
    /// The speaker plays (else it is muted).  Either way what is queued goes:
    /// switched on, the next sound starts afresh.
    public var sound = true {
        didSet { if sound != oldValue { soundPlayer.stop() } }
    }
    /// The speaker's loudness, 0 (silent) to 1 (the full swing of its
    /// clicks); by default half of it, the full swing being harsh.
    public var volume = Apple2.defaultVolume {
        didSet { soundPlayer.volume = Float(volume) }
    }
    /// What `volume` starts at.
    public static let defaultVolume = 0.5
    /// Run as fast as it goes while a disk drive's motor is on.
    public var fastDisk = true
    /// What a menu shows of each slot, 1-7 (`put`), refreshed as the cards change.
    public private(set) var slots: [SlotStatus] = []
    /// The machine's cards by slot (1-7, `CardKind`), as chosen – kept when
    /// the model changes, and what a host keeps for its next launch.  A slot
    /// it doesn't name is empty; a card that can't go where it says stays
    /// out (`Apple2Machine.canPut`).  At first the Disk II in slot 6.
    /// Programs look for cards as they start: put them in before booting (or
    /// restart).
    public var cardSlots: [Int: CardKind] {
        get { layout }
        set { arrange(newValue) }
    }
    /// The machine's cards by slot as they are (`cardSlots`).
    private var layout: [Int: CardKind] = [:]
    /// A mouse card in slot 4 (`MouseCard`, `cardSlots`).  `Apple2View`
    /// moves it with the host's mouse, trackpad or touches (`moveMouse`,
    /// `mouseButton`).
    public var mouse: Bool {
        get { layout.values.contains(.mouse) }
        set { switchCard(.mouse, newValue) }
    }
    /// A hard disk controller with two drives in slot 7 (`HardDiskCard`,
    /// `cardSlots`), with its images (`attachHardDisk`).  The autostart
    /// ROM boots drive 1's image first, else the floppy as ever; ProDOS
    /// finds both drives (slot 7, drives 1 and 2).  Pulled out, its images
    /// are detached (`detachHardDisk`).
    public var hardDisk: Bool {
        get { layout.values.contains(.hardDisk) }
        set { switchCard(.hardDisk, newValue) }
    }
    /// A ThunderClock Plus (`ThunderClockCard`, `cardSlots`; switched on: in
    /// slot 5), with its ROM (`ThunderClockPlus.rom`; without it, never):
    /// ProDOS dates its files by it.
    public var thunderClock: Bool {
        get { layout.values.contains(.thunderClock) }
        set { switchCard(.thunderClock, newValue) }
    }
    /// A Mockingboard (`MockingboardCard`, `cardSlots`; switched on: in slot
    /// 4, or 5 with the mouse card in, or 2 with the ThunderClock in as
    /// well; off: both out).  Its two sound chips play in stereo with the
    /// speaker (`sound`, `volume`), a second card's with them.
    public var mockingboard: Bool {
        get { layout.values.contains(.mockingboard) }
        set { switchCard(.mockingboard, newValue) }
    }
    /// A No-Slot Clock under the ROM (`NoSlotClock`), kept when the model
    /// changes.  A program finds it with its own driver (`NS.CLOCK.SYSTEM`
    /// on the boot disk, from https://github.com/a2stuff/prodos-drivers).
    public var noSlotClock = false {
        didSet { machine.noSlotClockEnabled = noSlotClock }
    }
    /// The Disk II card (`DiskII`, `cardSlots`; switched on: in slot 6).
    /// Pulled out, its disks come out with it (`eject`).
    public var diskII: Bool {
        get { layout.values.contains(.diskII) }
        set { switchCard(.diskII, newValue) }
    }
    /// The language card in slot 0 of the ][ and ][+ (`LanguageCard`), as
    /// chosen – kept when the model changes; the //e has its own, whatever
    /// this says (`languageCardRemovable`).  Out: a 48K machine, as ProDOS
    /// won't run on.
    public var languageCard = true {
        didSet { machine.languageCardEnabled = languageCard }
    }
    /// The language card can be taken out: not the //e's, built in.
    public var languageCardRemovable: Bool { machine.canUnplug(machine.languageCard) }
    /// The //e's extended 80-column card in the aux slot
    /// (`Apple2Machine.auxCardEnabled`), as chosen – kept when the model
    /// changes; the ][ and ][+ have no aux slot, whatever this says.  Out: a
    /// 64K //e, 40 columns only.  Programs look for it as they start: switch
    /// before booting (or restart).
    public var auxCard = true {
        didSet { machine.auxCardEnabled = auxCard }
    }
    /// The hard disk drives (`HardDiskCard.drives`), refreshed with the status.
    public private(set) var hardDisks = [HardDiskStatus](repeating: HardDiskStatus(), count: HardDiskCard.drives)
    /// Drive 1's image attached: its name; nil: none.
    public var hardDiskName: String? { hardDisks[0].name }
    /// The host's pointer is captured for the mouse card (macOS: hidden and
    /// held still from a click in the screen until ⌘ is pressed or the
    /// window goes to the back).  For an app to say how to let it go.
    public internal(set) var mouseCaptured = false
    /// A joystick in the game port: a game controller's, or one let go in
    /// the middle while none is connected.  Off: nothing plugged in – a
    /// program reads the paddles as all the way right and down, and a game
    /// controller is left alone.
    public var joystick = true
    /// How the joystick moves the paddles: as a joystick (back in the
    /// middle when let go) or steering paddles that stay put.  Changed: the
    /// paddles start from the middle.
    public var joystickMode = JoystickMode.joystick {
        didSet { paddleSteering = PaddleSteering() }
    }
    /// How fast and how far the joystick steers the paddles in `JoystickMode.paddles`.
    public var paddleSettings = PaddleSettings()
    /// Caps lock on the //e's keyboard: the host's keys, `type` and the
    /// on-screen keyboard give capitals, as the unenhanced //e's Applesoft
    /// wants.  The ][ and ][+ type capitals either way.
    public var capsLock = true
    /// How a hardware keyboard's keys are read on iOS and tvOS: as the
    /// system's layout gives them, or as a US keyboard's, by key position
    /// (an English keyboard on a device set up for another language).
    public var keyboardLayout = KeyboardLayout.system
    /// The keyboard gives lower case: a //e with caps lock off.
    var typesLowercase: Bool { model.isIIe && !capsLock }
    public private(set) var paused = false
    /// Why the machine stopped, or a file that couldn't be opened.
    public var message: String?

    // status, refreshed a few times a second
    public private(set) var drives = [DriveStatus(), DriveStatus()]
    public private(set) var registers = ""
    /// The CPU's registers (`registers` as text).
    public private(set) var cpuRegisters = Registers()
    /// The soft switches (`Apple2Machine.switches`).
    public private(set) var switches = Switches()
    /// MHz, measured.
    public private(set) var speed = 0.0
    public private(set) var videoMode = ""
    /// The game controller playing as the joystick (`GameControllers`); nil: none.
    public private(set) var controllerName: String?
    /// The joystick as a program reads it now, in `JoystickMode.paddles`
    /// the paddles it steers; nil: none.  Set every display frame it moves
    /// in: read it in a small view of its own.
    public private(set) var joystickPosition: GamePort.Joystick?
    /// The Siri Remote as the joystick (tvOS: its arrows and buttons while
    /// `joystick` is on and no game controller is connected); nil: not held.
    @ObservationIgnored var remoteJoystick: GamePort.Joystick?
    /// The paddles the joystick steers in `JoystickMode.paddles`.
    @ObservationIgnored private var paddleSteering = PaddleSteering()

    @ObservationIgnored private var lastFrame: CFTimeInterval?
    /// Cycles owed to the clock, fractions included.
    @ObservationIgnored private var owed = 0.0
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var speedSample: (time: CFTimeInterval, cycles: UInt64)?
    @ObservationIgnored private let soundPlayer = SoundPlayer()
    /// The fractions of a count `moveMouse` hasn't moved yet.
    @ObservationIgnored private var mouseRemainder = (x: 0.0, y: 0.0)
    /// By hard disk drive: its image's file (`flushHardDisk` writes to
    /// it), whether its security-scoped access was started (to stop at
    /// detach), and whether the image can be written (a file that can't, or
    /// a locked `.2mg`: the protection stays on).
    @ObservationIgnored private var hardDiskFiles: [(url: URL, scoped: Bool)?] = Array(repeating: nil, count: HardDiskCard.drives)
    @ObservationIgnored private var hardDiskLocked = [Bool](repeating: false, count: HardDiskCard.drives)
    /// By drive: the file its disk came from (`flushDisks` writes to it),
    /// whether its security-scoped access was started, and whether it can
    /// be written.
    @ObservationIgnored private var diskFiles: [(url: URL, scoped: Bool, writable: Bool)?] = [nil, nil]

    /// The disk image files it takes.
    public static let diskTypes = DiskImage.fileExtensions.compactMap { UTType(filenameExtension: $0) }
    /// The hard disk image files it takes (`attachHardDisk`).
    public static let hardDiskTypes = ["hdv", "po", "2mg"].compactMap { UTType(filenameExtension: $0) }

    /// Where the ROMs come from (`ROMs.Source`).
    public let roms: ROMs.Source

    /// A machine of `model`, powered on: the ][+ starts Applesoft (there is
    /// no disk yet).  The ROMs come from `roms`: the app's bundle, a folder,
    /// or none – a blank screen, for a program the app loads (`load`).  One
    /// missing is a programming error (`fatalError`).
    public init(model: Model = .apple2Plus, roms: ROMs.Source = .bundle) {
        self.model = model
        self.roms = roms
        soundPlayer.volume = Float(Self.defaultVolume)
        do {
            machine = try ROMs.machine(model, roms: roms)
            Self.recordSound(machine)
        } catch {
            fatalError("\(error.localizedDescription)")
        }
        refreshCards()
    }

    // MARK: the cards

    /// Puts a card of `kind` in `slot` (1-7), or (nil) empties it
    /// (`Apple2Machine.put`): the card of the kind moves there – the
    /// Mockingboard in the lowest slot when both are in.  Where it can't go (not one of the slot's `choices`), nothing
    /// changes.  `cardSlots` follows.
    public func put(_ kind: CardKind?, inSlot slot: Int) {
        machine.put(kind, inSlot: slot)
        refreshCards()
    }

    /// The switches (`mouse`, …): `kind` in its usual slot, or every one of it out.
    private func switchCard(_ kind: CardKind, _ on: Bool) {
        machine.put(kind, on: on)
        refreshCards()
    }

    /// The machine's cards as `wanted` has them (`cardSlots`): out of the
    /// slots that differ first, then in, slot by slot.
    private func arrange(_ wanted: [Int: CardKind]) {
        let kinds = machine.slotKinds
        for slot in 1 ... 7 where wanted[slot] != kinds[slot] { machine.put(nil, inSlot: slot) }
        for (slot, kind) in wanted.sorted(by: { $0.key < $1.key }) where (1 ... 7).contains(slot) {
            machine.put(kind, inSlot: slot)
        }
        refreshCards()
    }

    /// `cardSlots` and `slots` as the machine's cards are.  The Disk II
    /// pulled out, its disks come out (`eject`); the hard disk controller,
    /// its images are detached (`detachHardDisk`).
    private func refreshCards() {
        if !machine.mouseEnabled { mouseRemainder = (0, 0) }
        let kinds = machine.slotKinds
        var current: [Int: CardKind] = [:]
        for slot in 1 ... 7 { current[slot] = kinds[slot] }
        let pulled = Set(layout.values).subtracting(current.values)
        if current != layout { layout = current }
        if pulled.contains(.diskII) {
            for drive in 0 ..< 2 where machine.disk.drives[drive].image != nil { eject(drive: drive) }
        }
        if pulled.contains(.hardDisk) {
            for drive in 0 ..< HardDiskCard.drives where machine.hardDisk.images[drive] != nil {
                detachHardDisk(drive: drive)
            }
        }
        let list = (1 ... 7).map { slot in
            SlotStatus(slot: slot, kind: kinds[slot],
                       hostCard: machine.slots[slot].flatMap { machine.kind(of: $0) == nil ? $0.name : nil },
                       choices: CardKind.allCases.filter { machine.canPut($0, inSlot: slot) })
        }
        if list != slots { slots = list }
    }

    // MARK: running

    /// Runs the machine up to the display frame at `time`, plays what its
    /// speaker did, and returns its screen in `style`.  At most a tenth of a
    /// second is caught up; with `fastDisk` it may run on ahead (`runAhead`).
    func frame(at time: CFTimeInterval, style: Screen.Style) -> CGImage? {
        defer { lastFrame = time }
        let controller = machine.readGameController(playing: !paused, plugged: joystick, remote: remoteJoystick)
        if controller != controllerName { controllerName = controller }
        if joystickMode == .paddles, let stick = machine.gamePort.joystick {
            let seconds = lastFrame.map { min(max(time - $0, 0), 0.1) } ?? 0
            machine.gamePort.joystick = paddleSteering.steer(by: stick, settings: paddleSettings, seconds: seconds)
        }
        if machine.gamePort.joystick != joystickPosition { joystickPosition = machine.gamePort.joystick }
        if !paused, let last = lastFrame {
            owed += min(max(time - last, 0), 0.1) * Apple2.clock
            let start = machine.cpu.cycles
            run(max(0, Int(owed)))
            // what ran, the last instruction's overrun too: else the machine,
            // and its sound, gain on the clock
            owed -= Double(machine.cpu.cycles &- start)
            playSound(quiet: false)
            if fastDisk { runAhead() }
        }
        frameCount += 1
        if frameCount % 6 == 0 {
            refreshStatus(at: time)
            flushHardDisk()
            for i in 0 ..< 2 where !(drives[i].spinning) { flushDisk(i) }
        }
        return machine.screenImage(style: style)
    }

    /// *Fast Disk*: while a drive's motor turns, runs on ahead of the clock
    /// for up to 12 ms of the Mac's time – but not while the speaker sounds
    /// (unless muted): its sound keeps the clock's time.  A click stops it
    /// there, and the next frame plays it.  (Sound made while running ahead
    /// would come too fast, chopped up, and late: queued ahead of what
    /// follows.)  Nor while a key is held: the //e's auto-repeat counts
    /// cycles, and a Return held for a moment of the Mac's time would be
    /// seconds of the Apple's, typed again and again.
    private func runAhead() {
        guard !paused, !(sound && soundPlayer.isSounding), !machine.keyboard.anyKeyDown,
              machine.disk.motorOn(at: machine.cpu.cycles) else { return }
        let deadline = mediaTime() + 0.012
        while !paused, !machine.keyboard.anyKeyDown, machine.disk.motorOn(at: machine.cpu.cycles),
              mediaTime() < deadline {
            if sound, machine.clicks?.isEmpty == false || machine.hasPSGWrites { return }
            run(Apple2Machine.cyclesPerFrame)
        }
        if !sound {
            _ = machine.takeClicks()
            _ = machine.takePSGWrites()
        }
    }

    /// The speaker's clicks and the Mockingboard's writes so far played (or,
    /// muted, dropped) up to where the machine is; `quiet`: the sound ends
    /// there (paused).
    private func playSound(quiet: Bool) {
        let now = machine.cpu.cycles
        soundPlayer.play(machine.takeClicks(), upTo: now, quiet: quiet, muted: !sound)
        soundPlayer.playMockingboard(machine.takePSGWrites(), upTo: now, quiet: quiet, muted: !sound)
    }

    /// `machine` keeps its speaker's clicks and its Mockingboards' writes for the sound.
    private static func recordSound(_ machine: Apple2Machine) {
        machine.clicks = []
        machine.recordsPSGWrites = true
    }

    private func run(_ cycles: Int) {
        do {
            try machine.run(cycles: cycles)
        } catch {
            paused = true
            message = "The CPU stopped: \(error) at $\(hex(machine.cpu.pc, 4))."
            refreshStatus(at: mediaTime())
        }
    }

    private func refreshStatus(at time: CFTimeInterval) {
        let disk = machine.disk
        let spinning = disk.motorOn(at: machine.cpu.cycles)
        drives = disk.drives.enumerated().map { i, d in
            DriveStatus(name: d.image?.name, track: d.track, spinning: spinning && disk.selected == i,
                        modified: d.image?.isModified ?? false, format: d.image?.format.rawValue ?? "",
                        writeProtected: d.image != nil && d.writeProtected,
                        locked: d.image?.isWriteProtected ?? false || diskFiles[i]?.writable == false)
        }
        let card = machine.hardDisk
        let disks = (0 ..< HardDiskCard.drives).map { i in
            let image = card.images[i]
            return HardDiskStatus(name: image?.name, blocks: image?.blockCount ?? 0,
                                  active: card.lastAccesses[i].map { machine.cpu.cycles &- $0 < UInt64(Apple2.clock / 4) } ?? false,
                                  writeProtected: image?.writeProtected ?? false, locked: hardDiskLocked[i],
                                  inMemory: image != nil && hardDiskFiles[i] == nil)
        }
        if disks != hardDisks { hardDisks = disks }
        let c = machine.cpu
        let r = Registers(pc: c.pc, a: c.a, x: c.x, y: c.y, sp: c.sp, p: c.p)
        if r != cpuRegisters { cpuRegisters = r }
        let s = machine.switches
        if s != switches { switches = s }
        registers = "PC \(hex(c.pc, 4))  A \(hex(c.a))  X \(hex(c.x))  Y \(hex(c.y))  SP \(hex(c.sp))  P \(flags(c.p))"
        let v = machine.displayMode
        videoMode = v.description + (v.page2 ? " · page 2" : "")
        if let sample = speedSample, time - sample.time >= 0.5 {
            speed = Double(c.cycles &- sample.cycles) / (time - sample.time) / 1_000_000
            speedSample = (time, c.cycles)
        } else if speedSample == nil {
            speedSample = (time, c.cycles)
        }
    }

    // MARK: the machine

    /// Power off and on: boots drive 1, or (][+) starts Applesoft.
    public func restart() {
        machine.powerOn()
        resume()
    }

    /// Power off and on into BASIC, with the disks where they are.
    public func startBASIC() {
        machine.startBASIC()
        resume()
    }

    /// The RESET key (Ctrl-RESET).
    public func reset() {
        machine.reset()
        resume()
    }

    /// RESET into the monitor (`*`), whatever the reset vector says
    /// (`Apple2Machine.resetToMonitor`).
    public func resetToMonitor() {
        machine.resetToMonitor()
        resume()
    }

    public func togglePause() {
        if paused {
            resume()
        } else {
            paused = true
            playSound(quiet: true)
            refreshStatus(at: mediaTime())
        }
    }

    private func resume() {
        soundPlayer.stop()
        _ = machine.takeClicks()
        _ = machine.takePSGWrites()
        soundPlayer.resetMockingboard(registers: (machine.mockingboards.flatMap(\.psgs) + machine.phasor.psgs).map(\.registers),
                                      fast: machine.phasor.isFast ? [4, 5, 6, 7] : [])
        paused = false
        message = nil
        lastFrame = nil
        speedSample = nil
    }

    /// Throws the soft switch at `address` (`Apple2Machine.throwSwitch`),
    /// running or paused: the screen shows it at once.
    public func throwSwitch(_ address: UInt16) {
        machine.throwSwitch(address)
        refreshStatus(at: mediaTime())
    }

    /// One instruction, while paused.
    public func step() {
        guard paused else { return }
        do { try machine.cpu.step() } catch { message = "The CPU stopped: \(error)." }
        refreshStatus(at: mediaTime())
    }

    /// Another model: a new machine with the same disks, powered on.
    private func switchModel() {
        do {
            let new = try ROMs.machine(model, roms: roms)
            Self.recordSound(new)
            flushHardDisk()
            for drive in 0 ..< HardDiskCard.drives { new.attachHardDisk(machine.hardDisk.images[drive], drive: drive) }
            for i in 0 ..< 2 {
                if let image = machine.disk.eject(drive: i) {
                    new.disk.insert(image, drive: i)
                    new.disk.drives[i].writeProtected = machine.disk.drives[i].writeProtected
                }
            }
            new.noSlotClockEnabled = noSlotClock
            machine = new
            machine.languageCardEnabled = languageCard
            machine.auxCardEnabled = auxCard
            arrange(layout)
            resume()
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: keyboard and buttons

    /// The host's look at each key typed on the screen (a hardware
    /// keyboard's, the on-screen one's, as `press` and `keyDown` get it)
    /// before the Apple has it: true, the host took it – the Apple never
    /// sees it (its key up is nothing then).  Not what `type` types.
    @ObservationIgnored public var keyFilter: ((_ ascii: UInt8) -> Bool)?

    /// A key typed: its ASCII code (0-127), as a key pressed and let go
    /// at once (the on-screen keyboard's).
    public func press(_ ascii: UInt8) {
        if keyFilter?(ascii) == true { return }
        machine.press(ascii)
    }

    /// Key `id` (the host's number for it) down, typing `ascii` (0-127),
    /// until `keyUp`: it repeats on the //e (`Keyboard`).
    public func keyDown(_ ascii: UInt8, id: Int) {
        if keyFilter?(ascii) == true { return }
        machine.keyDown(ascii, id: id)
    }

    public func keyUp(id: Int) {
        machine.keyUp(id: id)
    }

    /// Every key up: the view lost the keyboard.
    public func releaseKeys() {
        machine.releaseKeys()
    }

    /// Push button `n` (0-2) down or up.
    public func setButton(_ n: Int, pressed: Bool) {
        machine.gamePort.buttons[n] = pressed
    }

    // MARK: the mouse

    /// The mouse moved by (dx, dy) of the card's counts, y down; fractions
    /// are kept for the next move.  Nothing while there's no card (`mouse`).
    public func moveMouse(dx: Double, dy: Double) {
        guard mouse else { return }
        mouseRemainder.x += dx
        mouseRemainder.y += dy
        let x = Int(mouseRemainder.x), y = Int(mouseRemainder.y)    // toward zero
        guard x != 0 || y != 0 else { return }
        mouseRemainder.x -= Double(x)
        mouseRemainder.y -= Double(y)
        machine.moveMouse(dx: x, dy: y)
    }

    /// The mouse's button down or up (while there's a card, `mouse`).
    public func mouseButton(down: Bool) {
        guard mouse else { return }
        machine.mouseButton(down: down)
    }

    /// The mouse's button clicked: down, and up a moment later (a tap).
    public func clickMouse() {
        mouseButton(down: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.mouseButton(down: false)
        }
    }

    /// Types `text` key by key, as fast as the program takes them; in
    /// capitals with `capsLock` (and always on the ][ and ][+).
    public func type(_ text: String) {
        machine.type(typesLowercase ? text : text.uppercased())
    }

    /// The text screen as 24 lines of 40 characters.
    public var screenText: String { machine.screenText() }

    // MARK: text on the screen

    /// Fills text page 1 with spaces.
    public func cls() {
        machine.cls()
    }

    /// Writes `text` on text page 1, row `y` from column `x` (nil: centred);
    /// see `Apple2Machine.print`.  With ROMs, `load` on a machine that hasn't
    /// run yet starts it up, which clears the screen: print after it.
    public func print(_ text: String, atX x: Int? = nil, y: Int = 12, uppercased: Bool? = nil, cls: Bool = true) {
        machine.print(text, atX: x, y: y, uppercased: uppercased, cls: cls)
    }

    // MARK: disks

    /// Puts the image at `url` in drive `drive` (0 or 1), write-protected;
    /// `boot`: and power cycles to boot it.  With the protection off
    /// (`setWriteProtected`), what is written goes into the file as the
    /// drive stops (`flushDisks`).
    public func insert(_ url: URL, drive: Int = 0, boot: Bool = false) {
        closeDiskFile(drive)            // what was written to the disk there first: it may be this file
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let image = try DiskImage(name: url.lastPathComponent, data: [UInt8](Data(contentsOf: url)))
            insert(image, drive: drive, boot: boot)
            diskFiles[drive] = (url, scoped, FileManager.default.isWritableFile(atPath: url.path))
            refreshStatus(at: mediaTime())
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            message = error.localizedDescription
        }
    }

    /// Puts `image` in drive `drive` (0 or 1), write-protected, without a
    /// file (what is written stays in the image: `diskFileData`); `boot`: and
    /// power cycles to boot it.
    public func insert(_ image: DiskImage, drive: Int = 0, boot: Bool = false) {
        closeDiskFile(drive)
        machine.disk.insert(image, drive: drive)
        machine.disk.drives[drive].writeProtected = true
        if boot { restart() }
        refreshStatus(at: mediaTime())
    }

    /// Takes the disk out of drive `drive`, what was written put in its file first.
    public func eject(drive: Int) {
        closeDiskFile(drive)
        machine.disk.eject(drive: drive)
        refreshStatus(at: mediaTime())
    }

    public func hasDisk(_ drive: Int) -> Bool { drives[drive].name != nil }

    /// Drive `drive`'s write-protect switch.  Every disk goes in protected;
    /// switched off, the code can write to it (into its file, if it came
    /// from one).  Stays on for a disk that is `locked`.
    public func setWriteProtected(_ on: Bool, drive: Int) {
        let d = machine.disk.drives[drive]
        guard let image = d.image, on || !(image.isWriteProtected || diskFiles[drive]?.writable == false) else { return }
        d.writeProtected = on
        if on { flushDisk(drive) }
        refreshStatus(at: mediaTime())
    }

    /// Drive `drive`'s disk as a file in its own format, with what was
    /// written to it; nil: no disk.  A disk without a file counts as saved
    /// from now on; one with a file still has it written there.
    public func diskFileData(drive: Int) -> [UInt8]? {
        guard var image = machine.disk.drives[drive].image else { return nil }
        let data = image.fileData()
        if diskFiles[drive] == nil {
            machine.disk.drives[drive].image = image    // written tracks saved
            refreshStatus(at: mediaTime())
        }
        return data
    }

    /// Puts what was written to the disks into their files (`insert(_ url:)`).
    /// Called a few times a second as it runs, for drives that have stopped,
    /// and at an eject, a switch of the protection and `savedState`; an app
    /// calls it as it quits.
    public func flushDisks() {
        for i in 0 ..< 2 { flushDisk(i) }
    }

    /// The disk in `drive` in its file, if it was written to.  If the file
    /// can't be written, the disk keeps what was written (still `modified`)
    /// and is no longer linked to it.
    private func flushDisk(_ drive: Int) {
        guard let file = diskFiles[drive], var image = machine.disk.drives[drive].image, image.isModified
        else { return }
        do {
            try Data(image.fileData()).write(to: file.url)
            machine.disk.drives[drive].image = image    // written tracks saved
        } catch {
            releaseDiskFile(drive)
            message = "Couldn't write to \(image.name): \(error.localizedDescription)"
        }
    }

    /// Drive `drive`'s file written and let go: its disk goes, or another one comes.
    private func closeDiskFile(_ drive: Int) {
        flushDisk(drive)
        releaseDiskFile(drive)
    }

    private func releaseDiskFile(_ drive: Int) {
        if let file = diskFiles[drive], file.scoped { file.url.stopAccessingSecurityScopedResource() }
        diskFiles[drive] = nil
    }

    // MARK: the hard disk

    /// Attaches the image at `url` (`HardDiskImage`: `.hdv`, `.po`, `.2mg`)
    /// to hard disk drive `drive` (0: drive 1, 1: drive 2), the one there
    /// detached first; `boot`: and power cycles to boot it (with the
    /// controller in; drive 1 boots).  What the code writes goes into the
    /// file as it goes (`flushHardDisk`) – unless it can't be written (or
    /// is a locked `.2mg`): then it is write-protected for good (`locked`).
    public func attachHardDisk(_ url: URL, drive: Int = 0, boot: Bool = false) {
        detachHardDisk(drive: drive)
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            var image = try HardDiskImage(name: url.lastPathComponent, data: [UInt8](Data(contentsOf: url)))
            if !FileManager.default.isWritableFile(atPath: url.path) { image.writeProtected = true }
            attachHardDisk(image, drive: drive, boot: boot)
            hardDiskFiles[drive] = (url, scoped)
            refreshStatus(at: mediaTime())
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            message = error.localizedDescription
        }
    }

    /// Attaches `image` to hard disk drive `drive`, without a file (what is
    /// written stays in `machine.hardDisk.images`, `hardDiskFileData`)
    /// unless `url`'s call made it; `boot`: and power cycles to boot it.
    /// Write-protected for good if it says so (`locked`).
    public func attachHardDisk(_ image: HardDiskImage, drive: Int = 0, boot: Bool = false) {
        if machine.hardDisk.images[drive] != nil { detachHardDisk(drive: drive) }
        machine.attachHardDisk(image, drive: drive)
        hardDiskLocked[drive] = image.writeProtected
        if boot {
            hardDisk = true
            restart()
        }
        refreshStatus(at: mediaTime())
    }

    /// Makes a blank hard disk image (`HardDiskImage.blank`: `blocks` of
    /// zeros, never formatted) in a new file at `url` (a `.hdv`: the
    /// blocks, nothing else; one there is replaced), and attaches it to
    /// drive `drive`, written in place.  A formatter formats it (ProDOS's
    /// FORMAT call, then the volume: the ProDOS Filer, Copy II Plus…).
    public func newHardDisk(at url: URL, blocks: Int = HardDiskImage.maxBlocks, drive: Int = 0) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            precondition((1 ... HardDiskImage.maxBlocks).contains(blocks), "1-\(HardDiskImage.maxBlocks) blocks")
            // zeros: the file's length alone (sparse where the disk lets it)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(blocks * HardDiskImage.blockSize))
        } catch {
            message = "Couldn't make \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        attachHardDisk(url, drive: drive)
    }

    /// Detaches hard disk drive `drive`'s image, what was written put in its file first.
    public func detachHardDisk(drive: Int = 0) {
        flushHardDisk(drive: drive)
        machine.attachHardDisk(nil, drive: drive)
        if let file = hardDiskFiles[drive], file.scoped { file.url.stopAccessingSecurityScopedResource() }
        hardDiskFiles[drive] = nil
        hardDiskLocked[drive] = false
        refreshStatus(at: mediaTime())
    }

    /// Hard disk drive `drive`'s write protection (ProDOS's WRITE fails:
    /// "write protected").  Stays on for an image that is `locked`.
    public func setHardDiskWriteProtected(_ on: Bool, drive: Int) {
        guard machine.hardDisk.images[drive] != nil, on || !hardDiskLocked[drive] else { return }
        machine.setHardDiskWriteProtected(on, drive: drive)
        refreshStatus(at: mediaTime())
    }

    /// Hard disk drive `drive`'s image as a file, with what was written to
    /// it: its file's bytes (a `.2mg` with its header), or for one without
    /// a file the blocks (a `.hdv`); nil: no image.
    public func hardDiskFileData(drive: Int) -> Data? {
        guard let image = machine.hardDisk.images[drive] else { return nil }
        flushHardDisk(drive: drive)
        if let file = hardDiskFiles[drive], let data = try? Data(contentsOf: file.url) { return data }
        return Data(image.blocks)
    }

    /// Puts the hard disks' blocks written since the last time in their
    /// files (`attachHardDisk(_ url:)`).  Called a few times a second as it
    /// runs, and at a detach, a model switch and `savedState`; an app calls
    /// it as it quits.
    public func flushHardDisk() {
        for drive in 0 ..< HardDiskCard.drives { flushHardDisk(drive: drive) }
    }

    private func flushHardDisk(drive: Int) {
        guard let file = hardDiskFiles[drive], let image = machine.hardDisk.images[drive] else { return }
        let written = machine.takeHardDiskWrites(drive: drive)
        guard !written.isEmpty else { return }
        do {
            let handle = try FileHandle(forWritingTo: file.url)
            defer { try? handle.close() }
            for block in written {
                try handle.seek(toOffset: UInt64(image.dataOffset + block * HardDiskImage.blockSize))
                try handle.write(contentsOf: image.block(block))
            }
        } catch {
            message = "Couldn't write to \(image.name): \(error.localizedDescription)"
        }
    }

    // MARK: binaries

    /// Loads the binary file at `url` (as `Data/dsk.py extract` writes one:
    /// the bytes alone; or an AppleSingle file, as cc65 writes one) at
    /// `address`, or at the address the file carries (`binary(_:named:)`),
    /// else $0800.  See `load(_:at:run:)`.
    public func load(_ url: URL, at address: UInt16? = nil, run: Bool = true) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let binary = Self.binary([UInt8](try Data(contentsOf: url)), named: url.lastPathComponent)
            load(binary.bytes, at: address ?? binary.address ?? 0x0800, run: run)
        } catch {
            message = error.localizedDescription
        }
    }

    /// A host file's bytes as a binary to load, and the address it carries:
    /// an AppleSingle file's data fork at its aux type (`AppleSingle`; the
    /// address in `name` without a ProDOS file info entry), else the bytes
    /// as they are at the address in `name` (`loadAddress(in:)`); nil: none.
    public static func binary(_ bytes: [UInt8], named name: String) -> (bytes: [UInt8], address: UInt16?) {
        if let file = AppleSingle(bytes) { return (file.data, file.auxType ?? loadAddress(in: name)) }
        return (bytes, loadAddress(in: name))
    }

    /// Puts `bytes` in memory at `address` (up to $BFFF; without ROMs up to
    /// $FFFF, $D000-$FFFF – the //e's $C100-$FFFF, so a 16K ROM image
    /// loads at $C000, its $C000-$C0FF left out unsaid – in the RAM in the
    /// ROM's place – `writeROM` – and the rest of $C000-$CFFF left out:
    /// I/O) and, with `run`,
    /// starts them there as DOS's BRUN does: the machine as it is, the CPU
    /// jumping to `address`, with a return to the monitor ($FF69, the `*`
    /// prompt) on the stack for a program that ends in RTS.
    ///
    /// A machine that hasn't run yet first runs the ROM's start-up for half a
    /// second (without booting a disk): it sets up the screen and the I/O
    /// hooks a program may call (COUT…).  Without ROMs there is none: memory
    /// stays as it is (text `print`ed before shows).
    public func load(_ bytes: [UInt8], at address: UInt16, run: Bool = true) {
        let startUp = Int(Apple2.clock / 2)
        if machine.hasROM, machine.cpu.cycles < UInt64(startUp) {
            machine.startBASIC()
            try? machine.run(cycles: startUp)
        }
        let start = Int(address), end = start + bytes.count
        if start < 0xC000 { machine.writeMain(bytes.prefix(0xC000 - start), at: start) }
        let romStart = machine.romRAMStart
        if !machine.hasROM, end > romStart {
            let from = max(start, romStart)
            machine.writeROM(bytes.dropFirst(from - start), at: from)
        }
        if run {
            resume()
            let monitor: UInt16 = 0xFF69 - 1        // RTS adds 1
            machine.cpu.push(UInt8(monitor >> 8))
            machine.cpu.push(UInt8(monitor & 0xFF))
            machine.cpu.pc = address
        }
        if machine.hasROM {
            let past = end - max(start, 0xC000)
            if past > 0 { message = "\(past) bytes past $BFFF were left out." }
        } else {
            // a //e ROM image at $C000: its I/O page is none of the ROM's (unseen in the chip too)
            let romImage = romStart == 0xC100 && start == 0xC000 && end > 0xC100
            let io = romImage ? 0 : min(end, romStart) - max(start, 0xC000), past = end - 0x10000
            let ioRange = romStart == 0xC100 ? "$C000-$C0FF" : "$C000-$CFFF"
            let left = [io > 0 ? "\(io) bytes at \(ioRange) (I/O)" : nil,
                        past > 0 ? "\(past) bytes past $FFFF" : nil].compactMap { $0 }
            if !left.isEmpty { message = left.joined(separator: " and ") + " were left out." }
        }
        refreshStatus(at: mediaTime())
    }

    /// The load address in a file's name: the XXXX of `#TTXXXX` (a file's
    /// type and aux type, as CiderPress names them; whatever the type), e.g.
    /// `GAME#064000.bin`, `PROG#FF2000.bin`.
    public static func loadAddress(in name: String) -> UInt16? {
        guard let range = name.range(of: "#[0-9A-Fa-f]{6}", options: .regularExpression) else { return nil }
        return UInt16(name[range].dropFirst(3), radix: 16)
    }

    // MARK: saved state

    /// The machine as it is – memory, the CPU, the switches, the drives and
    /// their disks with what was written to them – as data for `restore(_:)`:
    /// an app that saves it as it goes to the background picks up where it
    /// was when it is launched again after the system ended it.  Not the
    /// app's settings (`sound`, `volume`, `fastDisk`, `joystick`,
    /// `capsLock`), nor the hard disks' images (their files are up to date:
    /// the machine restored keeps the ones attached).  About 0.2 MB, and 0.4 MB more for each disk in.
    public func savedState() throws -> Data {
        flushHardDisk()
        flushDisks()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(machine.state)
    }

    /// Puts the machine back as `savedState()` had it, running, with the
    /// model it had then (and the cards in or out as they were, the
    /// No-Slot Clock there or not).  Throws, the
    /// machine as it was, for data that isn't a saved state or is one of
    /// another version of its format (`Apple2Machine.State.Problem`).
    public func restore(_ data: Data) throws {
        flushDisks()
        let state = try PropertyListDecoder().decode(Apple2Machine.State.self, from: data)
        guard let saved = state.savedModel else { throw Apple2Machine.State.Problem.otherModel(state.model) }
        if saved == machine.model {
            try machine.restore(state)
        } else {
            let restored = try ROMs.machine(saved, roms: roms)
            try restored.restore(state)
            for drive in 0 ..< HardDiskCard.drives {
                restored.attachHardDisk(machine.hardDisk.images[drive], drive: drive)
            }
            Self.recordSound(restored)
            machine = restored
            model = saved           // the machine's already: no switch
        }
        // the disks in the drives now are those of the state, not of the files
        for i in 0 ..< 2 { releaseDiskFile(i) }
        // the cards as the state has them (the //e's language card isn't a choice)
        if languageCardRemovable { languageCard = machine.languageCardEnabled }
        if model.isIIe { auxCard = machine.auxCardEnabled }
        refreshCards()
        noSlotClock = machine.noSlotClockEnabled
        resume()
        refreshStatus(at: mediaTime())
    }

    // MARK: memory

    /// The 64K memory, and the language card's 16K ($D000 bank 1, $D000
    /// bank 2, $E000-$FFFF), for the tools in Data/ (dis6502.py, hexdump.py,
    /// hires.py).
    public var memoryDump: (memory: [UInt8], languageCard: [UInt8]) {
        (machine.cpu.mem, machine.languageCardRAM)
    }

    // MARK: previews

    /// For SwiftUI previews: a machine without ROMs (none are needed to show
    /// it), its registers set to something to look at and a few switches thrown.
    public static func preview(_ model: Model = .apple2e) -> Apple2 {
        let apple = Apple2(model: model, roms: .none)
        let cpu = apple.machine.cpu
        (cpu.a, cpu.x, cpu.y) = (0xC1, 0xB5, 0x8D)      // "A", "5", a control character (·)
        (cpu.pc, cpu.sp, cpu.p) = (0xFDED, 0xF3, 0xB1)  // N, -, B and C set
        var switches: [UInt16] = [0xC051, 0xC053, 0xC057, 0xC05B, 0xC08B, 0xC08B]
        if model.isIIe { switches += [0xC001, 0xC00D] }
        switches.forEach(apple.throwSwitch)             // each refreshes the status
        return apple
    }
}

/// `v` in hex, `digits` long.
/// Now, in the display links' time (`CACurrentMediaTime`; watchOS, without
/// QuartzCore: the same clock, the system's uptime).
func mediaTime() -> CFTimeInterval {
    #if !os(watchOS)
    CACurrentMediaTime()
    #else
    ProcessInfo.processInfo.systemUptime
    #endif
}

func hex<T: BinaryInteger>(_ v: T, _ digits: Int = 2) -> String {
    let s = String(v, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, digits - s.count)) + s
}

/// The status flags as letters, set ones in capitals: NV-BDIZC.
private func flags(_ p: UInt8) -> String {
    String(zip("NV-BDIZC", (0 ..< 8).reversed()).map { letter, bit in
        p >> bit & 1 != 0 ? letter : Character(letter.lowercased())
    })
}
