#if !os(watchOS)
import SwiftUI

/// The CPU's registers and the soft switches of an `Apple2`, live (with
/// its status, a few times a second): a debugger's view, for a window or a
/// popover.  A switch's segments show where it is; picking the other one
/// throws it as a program does (`Apple2.throwSwitch`: BIT $C055 for page 2,
/// STA $C001 for the //e's 80STORE), running or paused.  It takes the size
/// it needs (about 330 × 750 points with the //e's switches).
public struct MachineInfoView: View {
    private let apple: Apple2

    public init(_ apple: Apple2) {
        self.apple = apple
    }

    public var body: some View {
        VStack {
            section("Registers") { registers }
            section("Annunciators C058–C05F · Speaker") {
                HStack {
                    annunciators
                    Button {
                        apple.throwSwitch(0xC030)
                    } label: {
                        HStack {
                            Text("C030")
                                .monospaced().foregroundStyle(.orange)
                            Image(systemName: "speaker")
                                .bold().foregroundStyle(.tint)
                        }
                    }
                    .help("Reads C030: the speaker clicks")
                }
                .frame(maxWidth: .infinity)
            }
            section("Display  C05x") { display }
            if apple.model.isIIe {
                section("//e  C00x") { iie }
            }
            section("Language Card  C08x") {
                if apple.model.isIIe || apple.languageCard {
                    languageCard
                } else {
                    Text("Not in: 48K, the ROM at D000–FFFF").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .fixedSize()
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.secondary)
            content()
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: registers

    private var registers: some View {
        let r = apple.cpuRegisters
        return VStack {
            Grid(alignment: .leading, horizontalSpacing: 10) {
                GridRow {
                    register("A", hex(r.a), char: r.a)
                    register("PC", hex(r.pc, 4))
                }
                GridRow {
                    register("X", hex(r.x), char: r.x)
                    register("SP", "01" + hex(r.sp))
                }
                GridRow {
                    register("Y", hex(r.y), char: r.y)
                    register("P", hex(r.p))
                }
            }
            flags(r.p)
        }
        .frame(maxWidth: .infinity)
    }

    /// A register's name and value, and for A, X and Y the character it is.
    @ViewBuilder
    private func register(_ name: String, _ value: String, char: UInt8? = nil) -> some View {
        Text(name).bold().foregroundStyle(.tint)
        Text(value).monospaced().gridColumnAlignment(.trailing)
        if let char {
            let c = char & 0x7F
            Text(c >= 0x20 && c < 0x7F ? String(UnicodeScalar(c)) : "·")
                .monospaced().foregroundStyle(.secondary)
        }
    }

    /// NV-BDIZC, the set ones filled.
    private func flags(_ p: UInt8) -> some View {
        HStack(spacing: 3) {
            ForEach(Array("NV-BDIZC".enumerated()), id: \.offset) { i, letter in
                let set = p >> (7 - i) & 1 != 0
                Text(String(letter))
                    .font(.caption.monospaced().bold())
                    .frame(width: 14, height: 14)
                    .foregroundStyle(set ? AnyShapeStyle(.background) : AnyShapeStyle(.secondary))
                    .background(set ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear),
                                in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1))
            }
        }
    }

    // MARK: switches

    private var annunciators: some View {
        HStack(spacing: 5) {
            ForEach(0 ..< 4, id: \.self) { n in
                let on = apple.switches.annunciators[n]
                Button {
                    apple.throwSwitch(0xC058 + UInt16(n * 2) + (on ? 0 : 1))
                } label: {
                    Image(systemName: "\(n).circle\(on ? ".fill" : "")")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .help("AN\(n) \(on ? "on" : "off"): C0\(hex(0x58 + n * 2 + (on ? 0 : 1))) turns it \(on ? "off" : "on")")
            }
        }
    }

    private var display: some View {
        let v = apple.switches.video
        return Grid(alignment: .leading) {
            row(0xC050, "Mode", ["GR", "TEXT"], on: v.text)
            row(0xC052, "Screen", ["FULL", "MIX"], on: v.mixed)
            row(0xC054, "Page", ["1", "2"], on: v.page2)
            row(0xC056, "Graphics", ["LO", "HIRES"], on: v.hires)
            row(0xC05E, "Double", ["DHGR", "HGR"], on: !v.dhires)
        }
    }

    private var iie: some View {
        let s = apple.switches
        return VStack {
            row(0xC000, "80STORE", ["off", "on"], on: s.store80)
            row(0xC002, "Read", ["main", "aux"], on: s.ramRead)
            row(0xC004, "Write", ["main", "aux"], on: s.ramWrite)
            row(0xC006, "C100 ROM", ["slots", "internal"], on: s.intCXROM)
            row(0xC008, "ZP/LC", ["main", "aux"], on: s.altZP)
            row(0xC00A, "C300 ROM", ["internal", "slot"], on: s.slotC3ROM)
            row(0xC00C, "Columns", ["40", "80"], on: s.video.col80)
            row(0xC00E, "Charset", ["primary", "alt"], on: s.video.altCharset)
        }
    }

    private var languageCard: some View {
        let s = apple.switches
        let (bank2, read, write) = (s.languageCardBank2, s.languageCardReadsRAM, s.languageCardWritesRAM)
        func address(bank2: Bool = bank2, read: Bool = read, write: Bool = write) -> UInt16 {
            Switches.languageCardAddress(bank2: bank2, readsRAM: read, writesRAM: write)
        }
        return VStack {
            row(address(bank2: false), address(bank2: true), "D000", ["bank 1", "bank 2"], on: bank2)
            row(address(read: false), address(read: true), "Read", ["ROM", "RAM"], on: read)
            row(address(write: false), address(write: true), "Write", ["off", "RAM"], on: write)
        }
    }

    /// A switch at `off` (its "on" at `off` + 1).
    private func row(_ off: UInt16, _ name: String, _ segments: [String], on: Bool) -> some View {
        row(off, off + 1, name, segments, on: on)
    }

    /// A switch's address, name and segments: `segments[1]` is at `on`'s,
    /// picking a segment throws its address.
    private func row(_ off: UInt16, _ onAddress: UInt16, _ name: String, _ segments: [String], on: Bool) -> some View {
        HStack {
            Text(hex(on ? onAddress : off, 4))
                .monospaced()
                .foregroundStyle(.orange)
            Text(name)
                .foregroundStyle(.tint)
            Spacer()
            Picker(name, selection: Binding(get: { on }, set: { apple.throwSwitch($0 ? onAddress : off) })) {
                Text(segments[0]).tag(false)
                Text(segments[1]).tag(true)
            }
            .controlSize(.mini)
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("\(segments[0]): \(hex(off, 4)), \(segments[1]): \(hex(onAddress, 4))")
        }
        .font(.subheadline)
    }
}

// MARK: previews

/// A machine without ROMs (none are needed to show the switches), its
/// registers set to something to look at and a few switches thrown.
private func previewMachine(_ model: Apple2.Model) -> Apple2 {
    let apple = Apple2(model: model, roms: .none)
    let cpu = apple.machine.cpu
    (cpu.a, cpu.x, cpu.y) = (0xC1, 0xB5, 0x8D)      // "A", "5", a control character (·)
    (cpu.pc, cpu.sp, cpu.p) = (0xFDED, 0xF3, 0xB1)  // N, -, B and C set
    var switches: [UInt16] = [0xC051, 0xC053, 0xC057, 0xC05B, 0xC08B, 0xC08B]
    if model.isIIe { switches += [0xC001, 0xC00D] }
    switches.forEach(apple.throwSwitch)             // each refreshes the status
    return apple
}

#Preview("Apple //e") {
    MachineInfoView(previewMachine(.apple2e))
}

#Preview("Apple ][+") {
    MachineInfoView(previewMachine(.apple2Plus))
}
#endif
