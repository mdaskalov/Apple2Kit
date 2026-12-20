#if canImport(AppKit)
import AppKit
import Carbon
#endif
#if canImport(UIKit)
import UIKit
#endif

/// A hardware keyboard's layout (`Apple2.keyboardLayout`): the system's,
/// or a US keyboard's whatever the system's is.  iOS and tvOS only.
public enum KeyboardLayout: String, CaseIterable, Sendable {
    case system, us

    public var name: String {
        switch self {
        case .system: "System"
        case .us: "English (US)"
        }
    }
}

/// The host's keys as the Apple's keyboard: ASCII 0-127 (`Apple2.press`).
enum KeyMap {
    /// The Apple key for a typed character (`characters` as the layout has
    /// it, ⌥ included: [ ] @ \ | are ⌥ keys on some layouts); nil: not one.
    /// With `control`, Ctrl-@ … Ctrl-_ from the key without modifiers.
    /// `lowercase`: the //e's keyboard (else capitals, as the ][ and ][+ type).
    static func ascii(characters: String?, ignoringModifiers: String?, control: Bool, lowercase: Bool) -> UInt8? {
        guard let scalar = (control ? ignoringModifiers : characters)?.unicodeScalars.first,
              scalar.isASCII else { return nil }
        var c = UInt8(scalar.value)
        if !lowercase || control, (0x61 ... 0x7A).contains(c) { c -= 0x20 }
        if control {
            guard (0x40 ... 0x5F).contains(c) else { return nil }
            return c & 0x1F
        }
        return c
    }

    /// The special keys: return, delete and ← (the ][+'s backspace), →,
    /// ↑ and ↓ (Ctrl-K and Ctrl-J, as on the //e), esc, tab (Ctrl-I).
    static let returnKey: UInt8 = 0x0D, left: UInt8 = 0x08, right: UInt8 = 0x15
    static let up: UInt8 = 0x0B, down: UInt8 = 0x0A, escape: UInt8 = 0x1B, tab: UInt8 = 0x09

    #if os(macOS)
    /// The Apple key for a key press; nil: not one (⌘ shortcuts go to the menus).
    static func ascii(for event: NSEvent, lowercase: Bool = false) -> UInt8? {
        let flags = event.modifierFlags
        if flags.contains(.command) { return nil }
        switch event.keyCode {
        case 36, 76: return returnKey           // return, enter
        case 51, 123: return left               // delete, ←
        case 124: return right
        case 126: return up
        case 125: return down
        case 53: return escape
        case 48: return tab
        default: break
        }
        return ascii(characters: characters(for: event) ?? event.characters,
                     ignoringModifiers: event.charactersIgnoringModifiers,
                     control: flags.contains(.control), lowercase: lowercase)
    }

    /// The key's character on the current layout with its dead keys off: a
    /// dead key types itself (~ is ⌥N, ` and ^ are dead on German layouts;
    /// the event has no characters for them) and leaves the next key alone.
    /// nil: the layout has no key data.
    private static func characters(for event: NSEvent) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let flags = event.modifierFlags
        var modifiers = 0
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.capsLock) { modifiers |= alphaLock }
        var deadKeys: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), event.keyCode,
                           UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, chars.count, &length, &chars)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: chars, count: length) : nil
    }

    /// The left and right ⌥ as the push buttons 0 and 1 (open and solid
    /// apple), by key code.
    static let buttonKeys: [UInt16: Int] = [58: 0, 61: 1]
    #endif

    #if canImport(UIKit) && !os(watchOS)
    /// The Apple key for a hardware keyboard's key; nil: not one (⌘
    /// shortcuts go to the key commands).
    static func ascii(for key: UIKey, layout: KeyboardLayout = .system, lowercase: Bool = false) -> UInt8? {
        let flags = key.modifierFlags
        if flags.contains(.command) { return nil }
        switch key.keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return returnKey
        case .keyboardDeleteOrBackspace, .keyboardLeftArrow: return left
        case .keyboardRightArrow: return right
        case .keyboardUpArrow: return up
        case .keyboardDownArrow: return down
        case .keyboardEscape: return escape
        case .keyboardTab: return tab
        default: break
        }
        if layout == .us, let (plain, shifted) = usKeys[key.keyCode] {
            var shift = flags.contains(.shift)
            if flags.contains(.alphaShift), plain.isLetter { shift.toggle() }
            return ascii(characters: String(shift ? shifted : plain), ignoringModifiers: String(plain),
                         control: flags.contains(.control), lowercase: lowercase)
        }
        return ascii(characters: key.characters, ignoringModifiers: key.charactersIgnoringModifiers,
                     control: flags.contains(.control), lowercase: lowercase)
    }

    /// A US keyboard's keys by position: the key's character and with
    /// shift.  The keys not here (the keypad's) are read as the system's
    /// layout has them.
    private static let usKeys: [UIKeyboardHIDUsage: (Character, Character)] = {
        var keys: [UIKeyboardHIDUsage: (Character, Character)] = [:]
        func add(_ first: Int, _ plain: String, _ shifted: String) {
            for (i, (p, s)) in zip(plain, shifted).enumerated() {
                if let usage = UIKeyboardHIDUsage(rawValue: first + i) { keys[usage] = (p, s) }
            }
        }
        add(0x04, "abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        add(0x1E, "1234567890", "!@#$%^&*()")
        add(0x2C, " -=[]\\\\;'`,./", " _+{}||:\"~<>?")   // 0x32: the ISO keyboard's key by return
        add(0x64, "\\", "|")                               // the ISO keyboard's key by left shift
        return keys
    }()

    /// The left and right ⌥ (alt) as the push buttons 0 and 1.
    static func button(for key: UIKey) -> Int? {
        switch key.keyCode {
        case .keyboardLeftAlt: 0
        case .keyboardRightAlt: 1
        default: nil
        }
    }

    #if os(tvOS)
    /// The Siri Remote as many games' keys: the arrows as I, J, K, M (up,
    /// left, right, down), select as return, play/pause as space.  Not
    /// Menu (it goes back).  With the joystick on and no game controller, these are
    /// the joystick instead (`ScreenUIView`).
    static func ascii(for press: UIPress.PressType) -> UInt8? {
        switch press {
        case .upArrow: 0x49             // I
        case .leftArrow: 0x4A           // J
        case .rightArrow: 0x4B          // K
        case .downArrow: 0x4D           // M
        case .select: 0x0D
        case .playPause: 0x20
        default: nil
        }
    }
    #endif
    #endif
}
