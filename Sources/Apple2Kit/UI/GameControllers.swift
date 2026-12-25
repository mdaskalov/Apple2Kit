import Foundation
#if canImport(GameController) && !os(watchOS)
import GameController
#endif

/// A game controller as the Apple's joystick (`GamePort.Joystick`): the left
/// stick, or the d-pad, as paddles 0 and 1, A or X as button 0 and B or Y
/// as button 1.  The controller used last plays.  `Apple2` reads it every
/// display frame; a host running its own `Apple2Machine` calls
/// `readGameController` as often.
public enum GameControllers {
    /// The controller in use: its name and the joystick it is; nil: none
    /// connected (or none on the platform: watchOS).
    public static func read() -> (name: String, joystick: GamePort.Joystick)? {
        #if canImport(GameController) && !os(watchOS)
        // the current one if it is a gamepad, else any that is: on tvOS the
        // Siri Remote is a controller too (micro gamepad only), often current
        let current = GCController.current.flatMap { $0.extendedGamepad != nil ? $0 : nil }
        guard let controller = current ?? GCController.controllers().first(where: { $0.extendedGamepad != nil }),
              let pad = controller.extendedGamepad
        else { return nil }
        let dpad = pad.dpad
        let stick = dpad.xAxis.value != 0 || dpad.yAxis.value != 0 ? dpad : pad.leftThumbstick
        let (x, y) = paddles(x: stick.xAxis.value, y: stick.yAxis.value)
        return (controller.vendorName ?? "Game controller",
                GamePort.Joystick(x: x, y: y, buttons: [pad.buttonA.isPressed || pad.buttonX.isPressed,
                                                        pad.buttonB.isPressed || pad.buttonY.isPressed]))
        #else
        return nil
        #endif
    }

    /// The paddle positions (0-255, 128 in the middle, y growing downwards)
    /// for a stick at (x, y), -1...1 each, y up: its round gate stretched to
    /// the Apple joystick's square one, so a corner is all the way both ways
    /// (as AppleWin squares the circle).  Within `deadZone` it is the
    /// middle: the noise of a stick let go would move the paddles.
    public static func paddles(x: Float, y: Float) -> (x: UInt8, y: UInt8) {
        let r = min((x * x + y * y).squareRoot(), 1)
        guard r >= deadZone else { return (128, 128) }
        let stretch = r / max(abs(x), abs(y))
        func paddle(_ v: Float) -> UInt8 { UInt8(((min(max(v * stretch, -1), 1) + 1) * 127.5).rounded()) }
        return (paddle(x), paddle(-y))
    }

    /// A fifth of the way out.
    public nonisolated static let deadZone: Float = 0.2
}

/// How the joystick moves the paddles (`Apple2.joystickMode`).
public enum JoystickMode: String, CaseIterable, Sendable {
    /// The paddles where the stick is: back in the middle when let go.
    case joystick
    /// The paddles stay where they are left; the stick moves them
    /// (`PaddleSteering`), the further over the faster.
    case paddles

    public var name: String {
        switch self {
        case .joystick: "Joystick"
        case .paddles: "Paddles"
        }
    }
}

/// How the joystick steers the paddles (`PaddleSteering`).
public nonisolated struct PaddleSettings: Equatable, Sendable {
    /// Paddle steps a second with the stick all the way over.  20: as fast
    /// as Galaxian's ship follows with all its aliens there (a step a round
    /// of the game's loop, measured).  A faster paddle gets ahead of the
    /// ship, which then moves on after the stick is let go.
    public var fastest: Float = 20
    /// The curve from the stick's way over to the speed, exponential, 0-1:
    /// 0.5 a straight line, higher above it (fast soon), lower below it
    /// (slow for long, fast at the end).
    public var acceleration: Float = 0.5
    /// Seconds to go up the curve to the stick's way over: a d-pad, always
    /// all the way over, starts slowly too.  0: at once.
    public var rampUp: Float = 0
    /// How far the paddles go, a part (0-1) of all the way, the same to
    /// both sides of the middle.  0.49, 65 to 190: Galaxian's ship follows
    /// from 83 to 190 (measured), so at the screen's right edge the paddle is
    /// at its end too, and turns back at once.
    public var range: Float = 0.49

    public init() {}

    /// The positions at the ends of `range`.
    public var bounds: ClosedRange<Float> {
        let half = 127.5 * min(max(range, 0), 1)
        return 127.5 - half ... 127.5 + half
    }

    /// The part of `fastest` (0-1) at `way` (0-1) along the curve.
    public func curve(_ way: Float) -> Float {
        let bend = 5 * (1 - 2 * acceleration)
        guard abs(bend) > 0.01 else { return way }
        return (exp(bend * way) - 1) / (exp(bend) - 1)
    }
}

/// Paddles that stay where they are left, moved by a joystick
/// (`JoystickMode.paddles`): the further over the stick is past the dead
/// zone the faster, as `PaddleSettings` has it.
public nonisolated struct PaddleSteering: Equatable, Sendable {
    /// The paddles' positions, 0-255, fractions included.
    public var x: Float = 128, y: Float = 128
    /// How far along the curve each axis is, 0-1: positive to the right
    /// (down), negative to the left (up).
    private var xWay: Float = 0, yWay: Float = 0

    /// Where the stick counts as all the way over: this far out (0-1, the
    /// dead zone included), nine tenths of the way.
    public static let edge: Float = 0.9

    public init() {}

    /// The paddles after `seconds` with the joystick at `stick` (its
    /// buttons as they are), kept in the settings' `bounds`.  Called every display frame.
    public mutating func steer(by stick: GamePort.Joystick, settings: PaddleSettings, seconds: Double) -> GamePort.Joystick {
        let dt = Float(seconds)
        let bounds = settings.bounds
        func move(_ position: inout Float, _ way: inout Float, _ paddle: UInt8) -> UInt8 {
            let over = (Float(paddle) - 127.5) / 127.5
            let dead = GameControllers.deadZone
            let target = min(max(abs(over) - dead, 0) / (Self.edge - dead), 1)
            let sign: Float = over < 0 ? -1 : 1
            // the other way: from the start of the curve again
            let before = way * sign > 0 ? abs(way) : 0
            let now = settings.rampUp > 0 ? min(before + dt / settings.rampUp, target) : target
            way = sign * now
            position = min(max(position + sign * settings.fastest * settings.curve(now) * dt, bounds.lowerBound), bounds.upperBound)
            return UInt8(position.rounded())
        }
        return GamePort.Joystick(x: move(&x, &xWay, stick.x), y: move(&y, &yWay, stick.y), buttons: stick.buttons)
    }
}

public nonisolated extension Apple2Machine {
    /// The game controller as the joystick (`GameControllers`), its stick
    /// and buttons while `playing`, else let go; none connected: `remote`
    /// (the Siri Remote as the joystick), else a joystick let go.  Not `plugged`: no joystick at all (a program reads
    /// one unplugged as all the way right and down).  Returns the
    /// controller's name; nil: none connected, or not plugged.
    @MainActor @discardableResult
    func readGameController(playing: Bool = true, plugged: Bool = true, remote: GamePort.Joystick? = nil) -> String? {
        guard plugged else {
            if gamePort.joystick != nil { gamePort.joystick = nil }
            return nil
        }
        let controller = GameControllers.read()
        let joystick = playing ? controller?.joystick ?? remote ?? .centre : .centre
        if gamePort.joystick != joystick { gamePort.joystick = joystick }
        return controller?.name
    }
}
