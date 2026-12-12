// Runs the emulator core (Sources/Apple2Kit/Emulator, Peripheral) without an app, as fast as it
// goes, following the command line as a script.  Build and run with
// headless.sh; Data/README.md has the actions and examples.
import CoreGraphics
import Foundation
import ImageIO
import MOS6502

@main
struct Headless {
    static let usage = """
    usage: headless.sh [--roms DIR] [--model plus|ii|e|ee] ACTION...
      --roms DIR                   the ROMs (default $APPLE2_ROMS, else ../roms)
      --disk PATH / --disk2 PATH   insert a disk image in drive 1 / 2
      --blank / --blank2           insert a blank (never formatted) disk in drive 1 / 2
      --eject / --eject2           take it out
      --hdd PATH / --hdd2 PATH     the hard disk controller in slot 7, the image (.hdv, .po, .2mg;
                                   written in memory only) in its drive 1 / 2; drive 1 boots first at --power
      --blank-hdd2 BLOCKS          the controller, a blank (never formatted) image of BLOCKS in its drive 2
      --no-language-card           the ][ / ][+ without its language card (48K)
      --no-aux-card                the //e without its extended 80-column card (64K)
      --no-disk-card               no Disk II card in slot 6
      --thunderclock               a ThunderClock Plus in slot 5 (needs ThunderClockPlus.rom)
      --mouse                      a mouse card in slot 4
      --mockingboard               a Mockingboard in slot 4 (5 with --mouse, 2 with --thunderclock as well;
                                   put the others in first)
      --slot N KIND                put a card in slot N (1-7), the one there out: diskII, hardDisk, mouse,
                                   thunderClock, mockingboard (two of them), phasor, or empty; a single card moves
      --nsc                        a No-Slot Clock under the ROM (needs a driver: NS.CLOCK.SYSTEM)
      --date 'YYYY-MM-DD HH:MM:SS' the clocks' time, from now on (else the host's)
      --prodos-date                print ProDOS's date and time ($BF90-$BF93)
      --power                      power cycle (the ][+ boots drive 1)
      --basic                      power cycle into BASIC, disks or not
      --reset                      the RESET key
      --run SECONDS                run the CPU that long (emulated time)
      --until TEXT [SECONDS]       run until TEXT is on the text screen (at most 30 s)
      --type TEXT                  type TEXT (\\n: RETURN) and run until it is taken
      --screen                     print the text screen
      --status                     print CPU, switches, drives
      --style color|filled|mono    how --png colours the screen (default color)
      --png PATH                   write the display as a PNG (560 x 384)
      --wav PATH                   write the speaker since the start (or the last --wav) as a WAV
      --mb-wav PATH                write the Mockingboards and the Phasor since the start (or the last
                                   --mb-wav) as a stereo WAV: the sound's stretches, the silences between
                                   left out; the writes by chip (0-3 Mockingboards, 4-7 Phasor)
      --dump PATH                  write the 64K memory (and PATH.lc: the language card's 16K)
      --save-disk PATH             write drive 1's image with what was written to it
      --save-disk2 PATH            the same for drive 2
      --nib PATH                   write drive 1's nibble tracks as a .nib
    The machine powers on at the first action; the screen is printed at the end.
    """

    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else { print(usage); exit(2) }
        var romDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["APPLE2_ROMS"] ?? "../roms")
        var model = Apple2Machine.Model.apple2Plus
        while let first = args.first, first == "--roms" || first == "--model" {
            args.removeFirst()
            let value = args.isEmpty ? "" : args.removeFirst()
            if first == "--roms" { romDir = URL(fileURLWithPath: value) }
            else if value == "ii" { model = .apple2 }
            else if value == "e" { model = .apple2e }
            else if value == "ee" { model = .apple2eEnhanced }
            else if value != "plus" { fail("--model plus|ii|e|ee") }
        }
        let machine: Apple2Machine
        do { machine = try ROMs.machine(model, roms: .directory(romDir)) } catch { fail("\(error.localizedDescription)") }
        machine.clicks = []
        machine.recordsPSGWrites = true
        var style = Screen.Style.color
        var speaker = SpeakerStream()
        var mockingboard = MockingboardStream()
        // the sound chips' samples since the last --mb-wav, rendered frame by frame as the app does,
        // and their writes by chip
        var mbSamples: [Float] = []
        var mbWrites = [Int](repeating: 0, count: MockingboardStream.chipCount)
        let start = Date()
        var emulated = 0.0
        func run(_ seconds: Double, until done: () -> Bool = { false }) {
            let slice = Apple2Machine.cyclesPerFrame
            var left = Int(seconds * Apple2Machine.clock)
            while left > 0, !done() {
                do { try machine.run(cycles: min(slice, left)) } catch {
                    print("CPU stopped: \(error) at $\(hex(machine.cpu.pc, 4))")
                    printStatus(machine)
                    exit(1)
                }
                left -= slice
                emulated += Double(slice) / Apple2Machine.clock
                let writes = machine.takePSGWrites()
                for w in writes where w.register < PSGWrite.clockRegister { mbWrites[Int(w.chip)] += 1 }
                mbSamples += mockingboard.samples(writes, upTo: machine.cpu.cycles, lead: 0)
            }
        }
        func disk(_ path: String) -> DiskImage {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                return try DiskImage(name: (path as NSString).lastPathComponent, data: [UInt8](data))
            } catch { fail("\(path): \(error.localizedDescription)") }
        }

        while !args.isEmpty {
            let action = args.removeFirst()
            func value() -> String {
                guard !args.isEmpty else { fail("\(action) needs a value") }
                return args.removeFirst()
            }
            switch action {
            case "--disk":
                let image = disk(value())
                print("drive 1: \(image.name) (\(image.format.rawValue))")
                machine.disk.insert(image, drive: 0)
            case "--disk2":
                let image = disk(value())
                print("drive 2: \(image.name) (\(image.format.rawValue))")
                machine.disk.insert(image, drive: 1)
            case "--blank":
                print("drive 1: a blank disk")
                machine.disk.insert(DiskImage.blank(), drive: 0)
            case "--blank2":
                print("drive 2: a blank disk")
                machine.disk.insert(DiskImage.blank(), drive: 1)
            case "--hdd", "--hdd2":
                let path = value(), drive = action == "--hdd" ? 0 : 1
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    let image = try HardDiskImage(name: (path as NSString).lastPathComponent, data: [UInt8](data))
                    print("hard disk \(drive + 1): \(image.name) (\(image.blockCount) blocks)")
                    machine.hardDiskEnabled = true
                    machine.attachHardDisk(image, drive: drive)
                } catch { fail("\(path): \(error.localizedDescription)") }
            case "--blank-hdd2":
                guard let blocks = Int(value()), (1 ... HardDiskImage.maxBlocks).contains(blocks) else {
                    fail("--blank-hdd2 1-\(HardDiskImage.maxBlocks)")
                }
                print("hard disk 2: a blank image of \(blocks) blocks")
                machine.hardDiskEnabled = true
                machine.attachHardDisk(HardDiskImage.blank(blocks: blocks), drive: 1)
            case "--no-language-card": machine.languageCardEnabled = false
            case "--no-aux-card": machine.auxCardEnabled = false
            case "--no-disk-card": machine.diskIIEnabled = false
            case "--thunderclock":
                guard machine.thunderClock.rom != nil else { fail("--thunderclock: no ThunderClockPlus.rom in the ROMs") }
                machine.thunderClockEnabled = true
            case "--mouse": machine.mouseEnabled = true
            case "--mockingboard":
                machine.mockingboardEnabled = true
                guard machine.mockingboardEnabled else { fail("--mockingboard: no free slot (4, 5, 2)") }
                print("Mockingboard in slot \(machine.mockingboard.slot)")
            case "--slot":
                guard let slot = Int(value()), (1 ... 7).contains(slot) else { fail("--slot 1-7 KIND") }
                let name = value()
                guard name == "empty" || CardKind(rawValue: name) != nil else {
                    fail("--slot \(slot): " + (CardKind.allCases.map(\.rawValue) + ["empty"]).joined(separator: ", "))
                }
                let kind = CardKind(rawValue: name)
                guard machine.put(kind, inSlot: slot) else { fail("--slot \(slot) \(name): it can't go there") }
                print("slot \(slot): \(kind?.name ?? "empty")")
            case "--nsc": machine.noSlotClockEnabled = true
            case "--date":
                let f = DateFormatter()
                f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                f.locale = Locale(identifier: "en_US_POSIX")
                guard let date = f.date(from: value()) else { fail("--date 'YYYY-MM-DD HH:MM:SS'") }
                let offset = date.timeIntervalSinceNow
                machine.clockTime = { Date().addingTimeInterval(offset) }
            case "--prodos-date":
                let m = machine.cpu.mem, date = Int(m[0xBF90]) | Int(m[0xBF91]) << 8
                let year = date >> 9, month = date >> 5 & 0xF, day = date & 0x1F
                print(String(format: "ProDOS date: %02d-%02d-%02d %02d:%02d (year %d: %d)", year, month, day,
                             m[0xBF93], m[0xBF92], year, year < 40 ? 2000 + year : 1900 + year))
            case "--eject": machine.disk.eject(drive: 0)
            case "--eject2": machine.disk.eject(drive: 1)
            case "--power": machine.powerOn()
            case "--basic": machine.startBASIC()
            case "--reset": machine.reset()
            case "--run": run(Double(value()) ?? 1)
            case "--until":
                let text = value()
                var limit = 30.0
                if let s = args.first.flatMap(Double.init) { limit = s; args.removeFirst() }
                let before = emulated
                run(limit) { machine.screenText().contains(text) }
                let found = machine.screenText().contains(text)
                print(found ? "found \"\(text)\" after \(String(format: "%.2f", emulated - before)) s"
                            : "\"\(text)\" not on screen after \(limit) s")
            case "--type":
                machine.type(value().replacingOccurrences(of: "\\n", with: "\n"))
                run(60) { !machine.isTyping }
                run(0.1)
            case "--screen": printScreen(machine)
            case "--status": printStatus(machine)
            case "--style":
                switch value() {
                case "color": style = .color
                case "filled": style = .filled
                case "mono": style = .monochrome
                default: fail("--style color|filled|mono")
                }
            case "--png": writePNG(machine, style: style, to: value())
            case "--wav":
                let path = value()
                let clicks = machine.takeClicks()
                let samples = speaker.samples(clicks, upTo: machine.cpu.cycles, quiet: true)
                writeWAV(samples, to: path)
                print("speaker -> \(path) (\(clicks.count) clicks, \(String(format: "%.2f", Double(samples.count) / Double(SpeakerRenderer.sampleRate))) s)")
            case "--mb-wav":
                let path = value()
                let writes = machine.takePSGWrites()
                for w in writes where w.register < PSGWrite.clockRegister { mbWrites[Int(w.chip)] += 1 }
                let samples = mbSamples + mockingboard.samples(writes, upTo: machine.cpu.cycles, quiet: true, lead: 0)
                writeWAV(samples, channels: 2, to: path)
                let byChip = mbWrites.enumerated().filter { $0.element > 0 }.map { "chip \($0.offset): \($0.element)" }
                print("Mockingboard -> \(path) (\(mbWrites.reduce(0, +)) writes\(byChip.isEmpty ? "" : ", " + byChip.joined(separator: ", ")); \(String(format: "%.2f", Double(samples.count / 2) / Double(MockingboardStream.sampleRate))) s)")
                (mbSamples, mbWrites) = ([], mbWrites.map { _ in 0 })
            case "--dump":
                let path = value()
                try? Data(machine.cpu.mem).write(to: URL(fileURLWithPath: path))
                try? Data(machine.languageCardRAM).write(to: URL(fileURLWithPath: path + ".lc"))
                print("memory -> \(path), \(path).lc")
            case "--save-disk", "--save-disk2":
                let path = value()
                let n = action == "--save-disk" ? 0 : 1
                guard var image = machine.disk.eject(drive: n) else { fail("no disk in drive \(n + 1)") }
                let written = image.dirtyTracks.sorted()
                try? Data(image.fileData()).write(to: URL(fileURLWithPath: path))
                machine.disk.insert(image, drive: n)
                print("drive \(n + 1) -> \(path) (tracks written: \(written))")
            case "--nib":
                let path = value()
                guard let image = machine.disk.drives[0].image else { fail("no disk in drive 1") }
                try? Data(image.nibbles.flatMap { $0 }).write(to: URL(fileURLWithPath: path))
                print("drive 1 nibbles -> \(path)")
            default:
                fail("unknown action \(action)\n\(usage)")
            }
        }
        printScreen(machine)
        let wall = Date().timeIntervalSince(start)
        print(String(format: "%.1f s emulated in %.2f s (%.0f×)", emulated, wall, emulated / max(wall, 0.001)))
    }

    static func printScreen(_ m: Apple2Machine) {
        let rows = m.screenText().split(separator: "\n", omittingEmptySubsequences: false)
        let line = "+" + String(repeating: "-", count: rows.first?.count ?? 40) + "+"
        print(line)
        for row in rows { print("|\(row)|") }
        print(line)
    }

    static func printStatus(_ m: Apple2Machine) {
        let c = m.cpu, v = m.displayMode
        print("PC=\(hex(c.pc, 4)) A=\(hex(c.a)) X=\(hex(c.x)) Y=\(hex(c.y)) SP=\(hex(c.sp)) P=\(hex(c.p)) cycles=\(c.cycles)")
        print("video: \(v) page \(v.page2 ? 2 : 1); \(m.languageCardState); speaker clicks \(m.speakerClicks)")
        if m.model.isIIe { print("//e: \(m.iieState)") }
        for (i, d) in m.disk.drives.enumerated() {
            print("drive \(i + 1): \(d.image?.name ?? "empty") track \(d.track) (half \(d.halfTrack))\(m.disk.selected == i && m.disk.motorOn(at: c.cycles) ? " motor on" : "")")
        }
    }

    static func writePNG(_ m: Apple2Machine, style: Screen.Style, to path: String) {
        guard let image = m.screenImage(style: style, rowsTwice: true),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { fail("can't write \(path)") }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        print("screen -> \(path)")
    }

    /// 16-bit PCM at `SpeakerRenderer.sampleRate`: mono, or `channels`
    /// interleaved in `samples`.
    static func writeWAV(_ samples: [Float], channels: Int = 1, to path: String) {
        var data = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(SpeakerRenderer.sampleRate), bytes = UInt32(samples.count * 2), frame = UInt16(2 * channels)
        data.append(contentsOf: Array("RIFF".utf8)); le(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(channels))
        le(rate); le(rate * UInt32(frame)); le(frame); le(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); le(bytes)
        for s in samples { le(Int16(max(-1, min(1, s)) * 32767)) }
        do { try data.write(to: URL(fileURLWithPath: path)) } catch { fail("can't write \(path)") }
    }

    static func hex<T: BinaryInteger>(_ v: T, _ digits: Int = 2) -> String {
        let s = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, digits - s.count)) + s
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(2)
    }
}
