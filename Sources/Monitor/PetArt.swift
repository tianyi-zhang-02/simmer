import AppKit
import SwiftUI

// How the desktop pet is drawn and how it moves, apart from what it reports. It is a small flame
// that lives on a chip, drawn the way a cel of fire is: flat shapes of color with clean edges, a
// colored line around them and the light added on top. Nothing here is a picture. Every drawing
// is made from the time and the pose, so it never holds still and never repeats itself exactly.
enum PetMood: Equatable { case training, almost, unconfirmed, late, cheering, sorry, asleep }

// What the fire is doing apart from its face. Every part is eased toward the mood's values, so a
// change of mood is a change of shape and never a cut.
struct PetForm: Equatable {
    var size = 1.0    // overall scale
    var tall = 1.0    // height against width: 1 is a full flame, under a half is an ember
    var heat = 1.0    // 0 nearly out, 1 a steady fire, above 1 burning bright
    var cool = 0.0    // 0 warm, 1 the pale flame of lost contact

    static func of(_ mood: PetMood, level: Double) -> PetForm {
        let grown = 0.76 + 0.24 * min(1, max(0, level))
        switch mood {
        case .training, .late: return PetForm(size: grown, tall: 1, heat: 1, cool: 0)
        case .almost: return PetForm(size: grown, tall: 1.05, heat: 1.25, cool: 0)
        case .unconfirmed: return PetForm(size: grown * 0.94, tall: 0.86, heat: 0.8, cool: 1)
        case .cheering: return PetForm(size: 1, tall: 1.04, heat: 1.4, cool: 0)
        case .sorry: return PetForm(size: 0.74, tall: 0.62, heat: 0.42, cool: 0)
        case .asleep: return PetForm(size: 0.74, tall: 0.5, heat: 0.22, cool: 0)
        }
    }
}

// What the fire burns, as how much of each color is in it. Nothing of any is an ordinary amber
// fire. The colors are those of real flames: a fire that hardly burns is red, a hot one blue, the
// hottest white, and green and violet are what something else in the flame turns it. What each
// stands for is decided where the pet is told about the machine, not here.
struct PetFuel: Equatable {
    var red = 0.0, blue = 0.0, white = 0.0, green = 0.0, violet = 0.0

    var other: Double { red + blue + white + green + violet }
    // 1 while it burns one thing, less while it is changing from one to another.
    var purity: Double { max(1 - min(1, other), red, blue, white, green, violet) }
    // How much of it is one of the cool colors, which want a different blush.
    var cold: Double { blue + white + green + violet }
    // One step from this toward another, each color by the same small amount.
    func moved(toward aim: PetFuel, by step: Double) -> PetFuel {
        func near(_ a: Double, _ b: Double) -> Double { a + min(step, max(-step, b - a)) }
        return PetFuel(red: near(red, aim.red), blue: near(blue, aim.blue), white: near(white, aim.white),
                       green: near(green, aim.green), violet: near(violet, aim.violet))
    }
}

// A small flame of its own that has hopped out to play. Where it is and how it is squashed is
// worked out with the pose. Drawing it needs nothing else.
struct PetKid {
    var at = CGPoint.zero     // where it stands, in the pet's own drawing
    var size = 0.0            // half its width in points
    var squash = 0.0          // flat on landing, long in the air
    var lean = 0.0            // which way it is going, -1...1
}

struct PetPose {
    var mood = PetMood.asleep
    var form = PetForm.of(.asleep, level: 0)
    var level = 0.0           // the run's progress on the chip's strip, 0...1
    var gauge = Color.gray    // the run's state color
    var lean = 0.0            // how far the tip trails, from being carried around
    var look = CGSize.zero    // where the eyes point, each axis -1...1
    var blink = 0.0           // 0 open, 1 closed
    var lift = 0.0            // hop height in points
    var squash = 0.0          // positive is wider and shorter
    var near = 0.0            // how close the pointer is, 0...1
    var activity = 0.3        // how hard the machine works, 0...1
    var fuel = PetFuel()      // what it burns, which is the color of the fire
    var surge = 0.0           // 0...1, flat out: a second fire streams up around it
    var kids = [PetKid]()     // small flames that have hopped out to play
    var flare = 0.0           // 0...1, flaring up after a touch or a change of mood
    var squint = 0.0          // 0...1, eyes squeezed shut with pleasure after a touch
    var carried = 0.0         // 0...1, being carried about
    var gust = 0.0            // 0...1, blown on: bent low and nearly out
    var wince = 0.0           // 0...1, eyes screwed shut against the wind
    var cross = 0.0           // 0...1, glaring from under lowered lids
    var pleased = 0.0         // 0...1, having its head stroked
    var puff = 0.0            // 0...1, puffed up in a huff
    var turn = 0.0            // -1...1, how far it has turned its back, and which way
    var burst = 9.0           // seconds since it was last touched
    var time = 0.0
    var drawn: Double?        // when the fire's current drawing was made; without it, worked out from the time
    var busy = false          // something is moving that wants every frame
    var dark = false
    var still = false         // one calm frame, for Reduce Motion
    var bare = false          // nothing under it: for the logo, where it is seen from close by
    var plain = false         // no face either: for the icon at its smallest
}

private struct Tone {
    var r: Double, g: Double, b: Double
    init(_ hex: Int) {
        r = Double(hex >> 16 & 0xFF) / 255
        g = Double(hex >> 8 & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }
    init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }
    func dimmed(_ amount: Double) -> Tone {
        let k = 1 - min(1, max(0, amount))
        return Tone(r: r * k, g: g * k, b: b * k)
    }
    func mixed(_ other: Tone, _ amount: Double) -> Tone {
        let k = min(1, max(0, amount))
        var tone = self
        tone.r += (other.r - r) * k
        tone.g += (other.g - g) * k
        tone.b += (other.b - b) * k
        return tone
    }
    var color: Color { Color(red: r, green: g, blue: b) }
    func faded(_ opacity: Double) -> Color { color.opacity(min(1, max(0, opacity))) }
}

enum PetArt {
    static let size = CGSize(width: 96, height: 100)
    // A hand-drawn fire is a new drawing every other frame. The shape is held that long, while
    // what moves it about (the squash, the lean, the eyes) stays smooth.
    static let drawings = 15.0
    private static let foot = CGPoint(x: 48, y: 83.4)
    private static let ink = Color(red: 0.27, green: 0.11, blue: 0.07)

    // The fire's colors from the outside in: the line around it, the tips, the foot, then the
    // three shapes inside.
    private struct Tones { var line, tip, base, mid, inner, core: Tone }
    // The same six for each thing it can burn. White-hot is a warm white with a golden line, so
    // that it cannot be taken for the pale blue of lost contact.
    private static let fuels: [(KeyPath<PetFuel, Double>, [Int])] = [
        (\.red, [0x741022, 0xA41A28, 0xBE282B, 0xD63E2E, 0xEC683B, 0xFFAC76]),
        (\.blue, [0x1E3CA6, 0x2D5FDD, 0x3C79F0, 0x57A3FF, 0x98D0FF, 0xEAF7FF]),
        (\.white, [0xD99A2E, 0xFFDD8C, 0xFFEDBE, 0xFFF8E2, 0xFFFFFA, 0xFFFFFF]),
        (\.green, [0x0E6847, 0x1B9660, 0x29B270, 0x53CE82, 0xA4EAA4, 0xF0FFD8]),
        (\.violet, [0x55289C, 0x7A41CB, 0x9155E0, 0xAC79F0, 0xD0ADF9, 0xF6EBFF]),
    ]

    private static func tones(_ form: PetForm, flare: Double, anger: Double = 0, fuel: PetFuel = PetFuel()) -> Tones {
        let steady = [0xB9281B, 0xEA4224, 0xF6642A, 0xFF9226, 0xFFC634, 0xFFF0AA]
        let bright = [0xCE351D, 0xF55A27, 0xFF7E2E, 0xFFA92D, 0xFFD94E, 0xFFFBE0]
        let low = [0x7A2419, 0xA63925, 0xBA4A27, 0xD8702B, 0xEEA042, 0xF8CE86]
        let pale = [0x566794, 0x7C8DB8, 0x92A3C9, 0xB3C1DF, 0xD5DFF1, 0xF6F9FF]
        let angry = [0xA01A14, 0xD42A1C, 0xE73B1E, 0xF7601F, 0xFF982B, 0xFFE08C]
        let hot: Double = max(0, form.heat - 1) * 1.6 + flare * 0.5
        let dim: Double = form.heat < 1 ? max(0, (1 - form.heat) * 1.1 - flare) : 0
        let other: Double = fuel.other, share: Double = other > 1 ? 1 / other : 1
        let mixed: [Tone] = steady.indices.map { index in
            var tone = Tone(steady[index])
            tone = form.heat >= 1 || flare > 0 ? tone.mixed(Tone(bright[index]), hot) : tone
            if form.heat < 1 { tone = tone.mixed(Tone(low[index]), (1 - form.heat) * 1.1 - flare) }
            if other > 0.001 {
                // The other colors are laid over the amber by their share. Burning bright they pale,
                // burning low they darken, as the amber does with its own two sets.
                let amber: Double = 1 - min(1, other)
                var r = tone.r * amber, g = tone.g * amber, b = tone.b * amber
                for (part, colors) in fuels {
                    let weight: Double = fuel[keyPath: part] * share
                    guard weight > 0 else { continue }
                    let burning = Tone(colors[index]).mixed(Tone(0xFFFFFF), hot * 0.3).dimmed(dim * 0.5)
                    r += burning.r * weight; g += burning.g * weight; b += burning.b * weight
                }
                // Half way from one to another it is neither. A fire taking to something new flares
                // pale first, and that is what covers the change.
                tone = Tone(r: r, g: g, b: b).mixed(Tone(0xFFF3D6), (1 - fuel.purity) * 0.8)
            }
            tone = tone.mixed(Tone(angry[index]), anger * 0.75)
            return tone.mixed(Tone(pale[index]), form.cool * 0.92)
        }
        return Tones(line: mixed[0], tip: mixed[1], base: mixed[2], mid: mixed[3], inner: mixed[4], core: mixed[5])
    }

    // One drawing of the fire.
    private struct Fire {
        var time: Double      // held for the length of a drawing
        var pace: Double      // how fast the tongues wave
        var rate: Double      // how fast they rise and break off
        var height: Double    // from the foot to the tallest tip
        var half: Double      // half the body's width
        var belly: Double     // the body's height
        var lean: Double
        var licks: Double     // 0 an ember with one small tip, 1 a full crown of tongues
        var flare: Double
        var top: Double       // nothing is drawn above this, so nothing is cut off by the window's edge
        var flecks: Bool
    }
    // The tongues of the crown. Each has its own place, size and time, and none is a pair.
    private struct Lick { var at, long, wide, tilt, period, seed: Double }
    private static let crown = [
        Lick(at: 0.05, long: 1, wide: 0.66, tilt: 0.07, period: 2.3, seed: 0),
        Lick(at: -0.42, long: 0.74, wide: 0.5, tilt: -0.24, period: 1.6, seed: 0.37),
        Lick(at: 0.48, long: 0.62, wide: 0.47, tilt: 0.32, period: 1.35, seed: 0.84),
        Lick(at: -0.82, long: 0.46, wide: 0.37, tilt: -0.66, period: 1.2, seed: 0.1),
        Lick(at: 0.86, long: 0.4, wide: 0.35, tilt: 0.74, period: 1.05, seed: 0.58),
    ]

    // Tongues that only the heart of it has: the fire within the fire, each on its own time and
    // none of them long enough to reach the edge.
    private static let within = [
        Lick(at: -0.22, long: 0.46, wide: 0.3, tilt: -0.16, period: 1.05, seed: 0.23),
        Lick(at: 0.27, long: 0.38, wide: 0.27, tilt: 0.22, period: 0.9, seed: 0.66),
        Lick(at: 0.03, long: 0.56, wide: 0.3, tilt: 0.05, period: 0.78, seed: 0.47),
    ]

    private static func between(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    // A tongue of fire along a bent spine, drawn out to a point. A fleck that has broken off is
    // the same thing closed at both ends. `inset` draws it thinner and shorter, for the shapes inside.
    private static func plume(_ spine: (Double) -> CGPoint, width: Double, inset: Double, loose: Bool = false) -> Path {
        func wide(_ u: Double) -> Double {
            loose ? width * pow(sin(.pi * pow(u, 0.55)), 0.9) - inset
                  : width * pow(1 - u, 0.8) * (1 + 0.22 * sin(.pi * u)) - inset
        }
        let from: Double = loose ? 0.3 : 0
        guard wide(from) > 0.25 else { return Path() }
        var end = 1.0
        if inset > 0 {
            var low = from, high = 1.0
            for _ in 0..<12 {
                let middle = (low + high) / 2
                if wide(middle) > 0 { low = middle } else { high = middle }
            }
            end = low
        }
        let count = 12
        var left = [CGPoint](), right = [CGPoint]()
        for step in 0..<count {
            let u: Double = end * Double(step) / Double(count)
            let at = spine(u), before = spine(max(0, u - 0.04)), after = spine(min(1, u + 0.04))
            let dx: Double = after.x - before.x, dy: Double = after.y - before.y, long: Double = max(0.0001, hypot(dx, dy))
            let reach: Double = max(0, wide(u))
            left.append(CGPoint(x: at.x + dy / long * reach, y: at.y - dx / long * reach))
            right.append(CGPoint(x: at.x - dy / long * reach, y: at.y + dx / long * reach))
        }
        var path = Path()
        path.move(to: left[0])
        for index in 1..<count - 1 { path.addQuadCurve(to: between(left[index], left[index + 1]), control: left[index]) }
        path.addQuadCurve(to: spine(end), control: left[count - 1])
        path.addQuadCurve(to: between(right[count - 1], right[count - 2]), control: right[count - 1])
        for index in stride(from: count - 2, through: 1, by: -1) { path.addQuadCurve(to: between(right[index], right[index - 1]), control: right[index]) }
        path.addLine(to: right[0])
        path.closeSubpath()
        return path
    }

    // The body: round and heavy at the foot, with a ripple running up each side.
    private static func body(_ fire: Fire, inset: Double) -> Path {
        let half: Double = fire.half - inset, tall: Double = fire.belly - inset * 1.6
        guard half > 0.5, tall > 0.5 else { return Path() }
        var left = [CGPoint](), right = [CGPoint]()
        for step in 0...20 {
            let v: Double = Double(step) / 20
            let bent: Double = pow(v, 0.78), off: Double = abs(2 * bent - 1)
            let power: Double = bent < 0.5 ? 2.7 : 2
            let round: Double = pow(max(0, 1 - pow(off, power)), 1 / power)
            let middle: Double = foot.x + fire.lean * fire.height * 0.12 * v * v
            let roll: Double = v * 7 - fire.time * fire.pace * 1.2
            left.append(CGPoint(x: middle - half * round * (1 + 0.04 * v * sin(roll)), y: foot.y - v * tall))
            right.append(CGPoint(x: middle + half * round * (1 + 0.04 * v * sin(roll + 2.1)), y: foot.y - v * tall))
        }
        let points = left + right.reversed()
        var path = Path()
        path.move(to: between(points[points.count - 1], points[0]))
        for index in points.indices { path.addQuadCurve(to: between(points[index], points[(index + 1) % points.count]), control: points[index]) }
        path.closeSubpath()
        return path
    }

    // How long a tongue is through its life: it shoots up, stands, lets its tip go and sinks back.
    private static func rise(_ phase: Double) -> Double {
        if phase < 0.24 { return 0.2 + 0.8 * (1 - pow(1 - phase / 0.24, 2.4)) }
        if phase < 0.58 { return 1 }
        if phase < 0.88 {
            let k: Double = (phase - 0.58) / 0.3
            return 1 - 0.8 * k * k * (3 - 2 * k)
        }
        return 0.2
    }

    // Everything one drawing of the fire is made of. The pieces overlap, and the drawing melts
    // them into one outline, so a tip that is let go pinches off the way a drop does. They stay
    // separate pieces because two outlines wound opposite ways would cut a hole where they cross.
    private static func shapes(_ fire: Fire, inset: Double, heart: Bool = false) -> [Path] {
        var pieces = [body(fire, inset: inset)]
        let stand: Double = max(0, fire.height - fire.belly * 0.72)
        if heart {
            // The heart is the body drawn small with its own short tongues, which wave faster.
            for lick in within {
                let phase: Double = (fire.time * fire.rate * 1.25 / lick.period + lick.seed).truncatingRemainder(dividingBy: 1)
                let from = CGPoint(x: foot.x + lick.at * fire.half * 0.62 + fire.lean * fire.height * 0.06, y: foot.y - (fire.belly - inset * 1.6) * 0.62)
                let full: Double = min(stand * lick.long * (0.55 + 0.45 * fire.licks) + fire.belly * 0.18, from.y - fire.top)
                if full < 1.6 { continue }
                let grow: Double = rise(phase)
                func spine(_ u: Double) -> CGPoint {
                    let sway: Double = full * grow * pow(u, 1.5) * 0.2 * sin(fire.time * fire.pace * 1.5 - 3 * u + lick.seed * 11)
                    let carried: Double = fire.lean * fire.height * pow(u, 1.4) * 0.3
                    return CGPoint(x: from.x + sin(lick.tilt) * full * grow * u + sway + carried, y: from.y - full * grow * u)
                }
                pieces.append(plume(spine, width: min(fire.half * lick.wide * (0.45 + 0.55 * grow), full * grow * 0.5 + 0.6), inset: 0))
            }
            return pieces
        }
        for (index, lick) in crown.enumerated() {
            let phase: Double = (fire.time * fire.rate / lick.period + lick.seed).truncatingRemainder(dividingBy: 1)
            let flicker: Double = 0.87 + 0.08 * sin(fire.time * fire.pace * 0.55) + 0.05 * sin(fire.time * fire.pace * 1.3 + 1)
            let grow: Double = index == 0 ? flicker : rise(phase)
            // Flaring up or streaming behind it, the tongues are longer.
            // It starts low on the side and climbs toward the middle as it grows.
            let at: Double = index == 0 ? lick.at + 0.07 * sin(fire.time * fire.pace * 0.31) : lick.at * (1.08 - 0.34 * phase)
            let from = CGPoint(x: foot.x + at * fire.half * 0.76, y: foot.y - fire.belly * (0.42 + 0.3 * (1 - at * at)))
            let reach: Double = stand * lick.long * (index == 0 ? 1 : fire.licks) * (1 + 0.4 * fire.flare + 0.5 * abs(fire.lean))
            let full: Double = min(reach, from.y - fire.top)
            if full < 1.2 { continue }
            let loose: Double = 0.35 + 0.65 * fire.licks
            func spine(_ u: Double, _ long: Double) -> CGPoint {
                let slow: Double = 0.17 * sin(fire.time * fire.pace - 2.4 * u + lick.seed * 9)
                let quick: Double = 0.07 * sin(fire.time * fire.pace * 1.9 - 4 * u + lick.seed * 17)
                let sway: Double = long * pow(u, 1.5) * loose * (slow + quick)
                let out: Double = sin(lick.tilt) * long * u * (1 - 0.62 * u)
                let carried: Double = fire.lean * fire.height * pow(u, 1.4) * (0.5 + 0.5 * lick.long)
                return CGPoint(x: from.x + out + sway + carried, y: from.y - long * u * cos(lick.tilt * 0.7))
            }
            // Never fatter than it is long, or a short one is a lump and not a tongue.
            let width: Double = min(fire.half * lick.wide * (0.4 + 0.6 * grow), full * grow * 0.56 + 0.8)
            pieces.append(plume({ spine($0, full * grow) }, width: width, inset: inset))
            // The tip it let go, rising and burning away.
            if fire.flecks, fire.licks > 0.4, phase > 0.5, phase < 0.98 {
                let k: Double = (phase - 0.5) / 0.48
                let born = spine(0.84, full)
                let x: Double = born.x + sin(lick.seed * 31 + k * 5) * 2.4 + fire.lean * fire.height * 0.35 * k
                let y: Double = born.y - k * (9 + full * 0.55)
                // It burns away before it reaches the top.
                let room: Double = min(1, max(0, (y - fire.top - 2) / 9))
                let size: Double = fire.half * lick.wide * 0.27 * pow(1 - k, 0.7) * room - inset * 0.42
                if size > 0.4 {
                    let bend: Double = size * 1.3 * sin(lick.seed * 13 + fire.time * 3)
                    pieces.append(plume({ u in CGPoint(x: x + u * u * bend, y: y + size * (1.2 - 4.6 * u)) }, width: size, inset: 0, loose: true))
                }
            }
        }
        return pieces
    }

    // Shapes melted together and cut out clean in one flat color: the edge of a cel.
    private static func cel(_ context: inout GraphicsContext, _ shapes: [Path], soft: Double, cut: Double, color: Color) {
        context.drawLayer { layer in
            layer.addFilter(.alphaThreshold(min: cut, color: color))
            layer.addFilter(.blur(radius: soft))
            layer.drawLayer { inside in
                for shape in shapes { inside.fill(shape, with: .color(.white)) }
            }
        }
    }
    // The same shapes as a soft light.
    private static func glow(_ context: inout GraphicsContext, _ shapes: [Path], soft: Double, color: Color, opacity: Double, adding: Bool = false) {
        context.drawLayer { layer in
            layer.opacity = min(1, max(0, opacity))
            if adding { layer.blendMode = .plusLighter }
            layer.addFilter(.blur(radius: soft))
            layer.drawLayer { inside in
                for shape in shapes { inside.fill(shape, with: .color(color)) }
            }
        }
    }

    // A round light with a soft edge. It is a gradient and not a blur, so it costs next to nothing
    // to draw again every frame.
    private static func bloom(_ context: GraphicsContext, in rect: CGRect, color: Color, opacity: Double, adding: Bool = false) {
        var soft = context
        soft.translateBy(x: rect.midX, y: rect.midY)
        soft.scaleBy(x: rect.width / 2, y: rect.height / 2)
        if adding { soft.blendMode = .plusLighter }
        let strength: Double = min(1, max(0, opacity))
        let fall = Gradient(stops: [.init(color: color.opacity(strength), location: 0), .init(color: color.opacity(strength * 0.6), location: 0.48),
                                    .init(color: color.opacity(0), location: 1)])
        soft.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(fall, center: .zero, startRadius: 0, endRadius: 1))
    }

    private static func star(_ at: CGPoint, _ size: Double) -> Path {
        var path = Path()
        for step in 0..<8 {
            let reach = step % 2 == 0 ? size : size * 0.3, angle = Double(step) * .pi / 4 - .pi / 2
            let point = CGPoint(x: at.x + reach * cos(angle), y: at.y + reach * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    // What it lives on, seen a little from above and lit by the fire. The strip across the front
    // is the run's progress.
    private static func chip(_ context: inout GraphicsContext, _ pose: PetPose, light: Tone, warmth: Double) {
        let line = Color(red: 0.08, green: 0.05, blue: 0.06).opacity(pose.dark ? 0.6 : 0.78)
        for index in 0..<6 {
            let x: Double = 30.5 + Double(index) * 7
            let leg = Path(roundedRect: CGRect(x: x - 1.3, y: 91.5, width: 2.6, height: 5.2), cornerRadius: 0.9)
            context.fill(leg, with: .color(Tone(0xC6A25C).color))
            context.fill(Path(CGRect(x: x - 1.3, y: 94.6, width: 2.6, height: 1.2)), with: .color(Tone(0x8A6A36).color))
        }
        var top = Path()
        top.move(to: CGPoint(x: 31.5, y: 79.6))
        top.addLine(to: CGPoint(x: 64.5, y: 79.6))
        top.addQuadCurve(to: CGPoint(x: 71, y: 86), control: CGPoint(x: 68.5, y: 80.2))
        top.addLine(to: CGPoint(x: 25, y: 86))
        top.addQuadCurve(to: CGPoint(x: 31.5, y: 79.6), control: CGPoint(x: 27.5, y: 80.2))
        top.closeSubpath()
        let front = Path(roundedRect: CGRect(x: 25, y: 84.4, width: 46, height: 9), cornerRadius: 2.6, style: .continuous)
        let slate = Tone(pose.dark ? 0x6E626B : 0x463B41), deep = Tone(pose.dark ? 0x4A414B : 0x2B2429)
        context.stroke(top, with: .color(line), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        context.stroke(front, with: .color(line), lineWidth: 1.6)
        context.fill(front, with: .linearGradient(Gradient(colors: [deep.color, deep.mixed(Tone(0x000000), 0.22).color]),
                                                  startPoint: CGPoint(x: 48, y: 85), endPoint: CGPoint(x: 48, y: 93.4)))
        context.fill(top, with: .color(slate.color))
        // The firelight on the top, brightest under the flame.
        context.drawLayer { layer in
            layer.clip(to: top)
            layer.fill(Path(CGRect(x: 20, y: 76, width: 56, height: 12)),
                       with: .radialGradient(Gradient(colors: [light.faded(0.85 * warmth), light.faded(0.2 * warmth), light.faded(0)]),
                                             center: CGPoint(x: foot.x, y: 83), startRadius: 2, endRadius: 24))
        }
        var edge = Path()
        edge.move(to: CGPoint(x: 27.2, y: 86))
        edge.addLine(to: CGPoint(x: 68.8, y: 86))
        context.stroke(edge, with: .color(light.mixed(Tone(0xFFFFFF), 0.25).faded(0.25 + 0.6 * warmth)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        let track = CGRect(x: 30, y: 88.3, width: 36, height: 3)
        // The strip sits in a groove: dark, with a lighter lip along its lower edge.
        context.fill(Path(roundedRect: track.insetBy(dx: -0.5, dy: -0.5).offsetBy(dx: 0, dy: 0.45), cornerRadius: 2), with: .color(.white.opacity(pose.dark ? 0.13 : 0.1)))
        context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(.black.opacity(0.5)))
        let level: Double = min(1, max(0, pose.level))
        if level > 0.005 {
            let filled = CGRect(x: track.minX, y: track.minY, width: max(3, track.width * level), height: track.height)
            context.fill(Path(roundedRect: filled, cornerRadius: 1.5), with: .color(pose.gauge))
            // Lit from above, and brightest at the end that is still moving.
            context.fill(Path(roundedRect: CGRect(x: filled.minX + 0.8, y: filled.minY + 0.45, width: max(0.5, filled.width - 1.6), height: 0.8), cornerRadius: 0.4),
                         with: .color(.white.opacity(0.36)))
            if level < 0.995 {
                bloom(context, in: CGRect(x: filled.maxX - 2.2, y: filled.midY - 2.2, width: 4.4, height: 4.4), color: .white, opacity: 0.5)
            }
        }
        // A lamp at one end that beats with the machine, and two slots at the other.
        let beat: Double = pose.still ? 0.8 : 0.45 + 0.55 * pow(max(0, sin(pose.time * (1.6 + 5 * pose.activity))), 2)
        let lamp = CGRect(x: 26.6, y: 89, width: 1.6, height: 1.6)
        bloom(context, in: lamp.insetBy(dx: -1.5, dy: -1.5), color: light.color, opacity: 0.7 * beat * warmth)
        context.fill(Path(ellipseIn: lamp), with: .color(light.mixed(Tone(0xFFFFFF), 0.35).faded(0.35 + 0.65 * beat * warmth)))
        for slot in [67.6, 69.0] {
            context.fill(Path(roundedRect: CGRect(x: slot, y: 88.1, width: 0.7, height: 3.5), cornerRadius: 0.35), with: .color(.black.opacity(0.4)))
        }
        // The legs catch the light on one side.
        for index in 0..<6 {
            let x: Double = 30.5 + Double(index) * 7
            context.fill(Path(CGRect(x: x - 1.0, y: 92.2, width: 0.7, height: 2.2)), with: .color(Tone(0xF3DDA0).faded(0.8)))
        }
    }

    private static func face(_ context: inout GraphicsContext, _ pose: PetPose, at: CGPoint, drop: Double, scale: Double, blush: Color) {
        let t = pose.time
        // What it is put through comes before the mood: the wind first, then being cross, then being stroked.
        let wincing: Bool = pose.wince > 0.4
        let glaring: Bool = !wincing && pose.cross > 0.4
        let content: Bool = !wincing && !glaring && pose.pleased > 0.35
        for side in [-1.0, 1.0] {
            // In a huff its cheeks are blown out too.
            let grown: Double = 1 + 0.42 * pose.puff
            let cheek = CGRect(x: at.x + side * 13.6 * scale - 5 * scale * grown, y: at.y + 2.2 * scale - 3.3 * scale * (grown - 1),
                               width: 10 * scale * grown, height: 6.6 * scale * grown)
            bloom(context, in: cheek, color: blush, opacity: 0.62 + 0.3 * max(pose.puff, pose.pleased))
            if !wincing {
                for mark in [-1.0, 1.0] {
                    var stroke = Path()
                    stroke.move(to: CGPoint(x: cheek.midX + mark * 1.5 * scale - 0.7 * scale, y: cheek.midY + 1.5 * scale))
                    stroke.addLine(to: CGPoint(x: cheek.midX + mark * 1.5 * scale + 0.7 * scale, y: cheek.midY - 1.3 * scale))
                    context.stroke(stroke, with: .color(blush.opacity(0.75)), style: StrokeStyle(lineWidth: 0.75 * scale, lineCap: .round))
                }
            }
        }
        let startled: Double = pose.mood == .asleep || wincing || glaring ? 0 : pose.carried
        let line = StrokeStyle(lineWidth: 1.7 * scale, lineCap: .round, lineJoin: .round)
        for side in [-1.0, 1.0] {
            let x: Double = at.x + side * 8.6 * scale
            if wincing {
                // Screwed shut, the corners toward the nose.
                var lid = Path()
                lid.move(to: CGPoint(x: x + side * 4.3 * scale, y: at.y - 3.5 * scale))
                lid.addLine(to: CGPoint(x: x - side * 3.1 * scale, y: at.y + 0.4 * scale))
                lid.addLine(to: CGPoint(x: x + side * 4.3 * scale, y: at.y + 3.7 * scale))
                context.stroke(lid, with: .color(ink), style: line)
                continue
            }
            // Asleep, it opens one eye a little when the pointer comes close.
            let peek: Double = pose.mood == .asleep && side > 0 ? max(0, pose.near - 0.45) * 1.3 : 0
            let closed: Bool = pose.mood == .cheering || (pose.mood == .asleep && peek < 0.08) || pose.squint > 0.3 || content
            if closed && !glaring {
                var lid = Path()
                let happy: Bool = pose.mood != .asleep
                let bend: Double = (happy ? -5 : 3.6) * scale
                lid.move(to: CGPoint(x: x - 4.9 * scale, y: at.y + (happy ? 1.6 : 0.6) * scale))
                lid.addQuadCurve(to: CGPoint(x: x + 4.9 * scale, y: at.y + (happy ? 1.6 : 0.6) * scale), control: CGPoint(x: x, y: at.y + 0.8 * scale + bend))
                context.stroke(lid, with: .color(ink), style: line)
                continue
            }
            var open: Double = max(0.08, 1 - pose.blink) * (pose.mood == .sorry ? 0.66 : 1)
            if pose.mood == .asleep { open = glaring ? 0.6 : min(0.5, peek) }
            // Drawn by hand, the two eyes are never quite the same.
            let grown: Double = (pose.mood == .almost ? 0.5 : 0) + pose.near * 0.45 + startled * 0.7
            let wide: Double = (5.1 + grown) * scale * (side > 0 ? 1.05 : 1)
            let eye = Path(ellipseIn: CGRect(x: x - wide * 0.94, y: at.y - wide * 1.06 * open, width: wide * 1.88, height: wide * 2.12 * open))
            // Glaring, the lid comes down across the eye, lowest toward the nose.
            let outer = CGPoint(x: x + side * 7.5 * scale, y: at.y - wide * (1.5 - 0.5 * pose.cross))
            let inner = CGPoint(x: x - side * 7.5 * scale, y: at.y - wide * (1.5 - 1.5 * pose.cross))
            func lidded(_ far: Double) -> CGPoint {
                let k: Double = (far + 7.5) / 15
                return CGPoint(x: outer.x + (inner.x - outer.x) * k, y: outer.y + (inner.y - outer.y) * k)
            }
            var socket = context
            if glaring {
                var under = Path()
                under.move(to: outer)
                under.addLine(to: inner)
                under.addLine(to: CGPoint(x: inner.x, y: at.y + wide * 2))
                under.addLine(to: CGPoint(x: outer.x, y: at.y + wide * 2))
                under.closeSubpath()
                socket.clip(to: under)
            }
            socket.fill(eye, with: .color(Color(red: 1, green: 0.99, blue: 0.95)))
            if open > 0.3 {
                let gaze = pose.mood == .unconfirmed && !pose.still && !glaring ? CGSize(width: sin(t * 0.9) * 0.95, height: 0.1) : pose.look
                let dot: Double = (2.7 + pose.near * 0.35 - startled * 0.9) * scale
                let px: Double = x + gaze.width * 2.2 * scale, py: Double = at.y - gaze.height * 2.2 * scale * open
                let lid: Double = min(1, open + 0.2)
                // An iris the color of an ember, darker under the lid, around a pupil. Two lights
                // in it: the fire's own above, and a small one opposite.
                var iris = socket
                iris.clip(to: eye)
                let round = Path(ellipseIn: CGRect(x: px - dot, y: py - dot * 1.06 * lid, width: dot * 2, height: dot * 2.12 * lid))
                iris.fill(round, with: .linearGradient(Gradient(colors: [Tone(0x3A150C).color, Tone(0x8C3B14).color, Tone(0xD9742A).color]),
                                                      startPoint: CGPoint(x: px, y: py - dot * lid), endPoint: CGPoint(x: px, y: py + dot * 1.05 * lid)))
                iris.stroke(round, with: .color(ink), lineWidth: 0.7 * scale)
                let pupil: Double = dot * (0.56 - 0.1 * pose.near + 0.12 * startled)
                iris.fill(Path(ellipseIn: CGRect(x: px - pupil, y: py - pupil * 1.06 * lid, width: pupil * 2, height: pupil * 2.12 * lid)), with: .color(Tone(0x1D0906).color))
                iris.fill(Path(ellipseIn: CGRect(x: px - dot * 0.74, y: py - dot * 0.84, width: dot * 0.66, height: dot * 0.66)), with: .color(.white.opacity(0.96)))
                iris.fill(Path(ellipseIn: CGRect(x: px + dot * 0.3, y: py + dot * 0.34, width: dot * 0.3, height: dot * 0.3)), with: .color(.white.opacity(0.7)))
                // The lid's shadow across the top of the eye.
                iris.fill(Path(ellipseIn: CGRect(x: x - wide * 1.2, y: at.y - wide * 1.06 * open - wide * 1.42, width: wide * 2.4, height: wide * 1.9)),
                          with: .color(Color(red: 0.45, green: 0.3, blue: 0.42).opacity(0.24)))
            }
            socket.stroke(eye, with: .color(ink.opacity(0.9)), lineWidth: 0.95 * scale)
            // The upper lid is the heavier line, as a lash line is.
            if open > 0.5 {
                socket.stroke(eye.trimmedPath(from: 0.56, to: 0.94), with: .color(ink), style: StrokeStyle(lineWidth: 1.55 * scale, lineCap: .round))
            }
            if glaring {
                var lid = Path()
                lid.move(to: lidded(-5.9))
                lid.addLine(to: lidded(5.6))
                context.stroke(lid, with: .color(ink), style: StrokeStyle(lineWidth: 1.9 * scale, lineCap: .round))
            } else if pose.surge > 0.5 && !wincing && !content && pose.mood != .late {
                // Flat out it sets its brow: the inner ends are the low ones, and it is not cross.
                var brow = Path()
                brow.move(to: CGPoint(x: x + side * 5.5 * scale, y: at.y - 10.3 * scale))
                brow.addLine(to: CGPoint(x: x - side * 2.4 * scale, y: at.y - 8.3 * scale))
                context.stroke(brow, with: .color(ink), style: StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round))
            } else if pose.mood == .late || pose.mood == .sorry {
                // Worried, not cross: the inner ends are the high ones.
                var brow = Path()
                brow.move(to: CGPoint(x: x + side * 5.4 * scale, y: at.y - 7.6 * scale))
                brow.addQuadCurve(to: CGPoint(x: x - side * 3 * scale, y: at.y - 10.2 * scale), control: CGPoint(x: x + side * 1.2 * scale, y: at.y - 9.9 * scale))
                context.stroke(brow, with: .color(ink), style: StrokeStyle(lineWidth: 1.4 * scale, lineCap: .round))
            }
        }
        let mouthY: Double = at.y + drop
        var mouth = Path()
        let width = StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round, lineJoin: .round)
        let dark = Color(red: 0.55, green: 0.14, blue: 0.1)
        func smile(_ wide: Double) {
            mouth.move(to: CGPoint(x: at.x - wide, y: mouthY - 1))
            mouth.addQuadCurve(to: CGPoint(x: at.x + wide, y: mouthY - 1), control: CGPoint(x: at.x, y: mouthY + wide * 1.5))
            mouth.closeSubpath()
            context.fill(mouth, with: .color(dark))
        }
        if startled > 0.5 {
            // Carried off: a small round "oh".
            mouth.addEllipse(in: CGRect(x: at.x - 2.1 * scale, y: mouthY - 2 * scale, width: 4.2 * scale, height: 4.6 * scale))
            context.fill(mouth, with: .color(dark))
        } else if wincing {
            // Teeth set against the wind.
            mouth.move(to: CGPoint(x: at.x - 3.9 * scale, y: mouthY + 0.6))
            for x in stride(from: -3.9, through: 3.9, by: 0.65) { mouth.addLine(to: CGPoint(x: at.x + x * scale, y: mouthY + 0.6 + sin(x * 2.4) * 0.95 * scale)) }
        } else if glaring {
            // A small tight pout.
            mouth.move(to: CGPoint(x: at.x - 3 * scale, y: mouthY + 1.5))
            mouth.addQuadCurve(to: CGPoint(x: at.x + 3 * scale, y: mouthY + 1.5), control: CGPoint(x: at.x, y: mouthY - 2.6 * scale))
        } else if content {
            if pose.mood == .asleep {
                mouth.move(to: CGPoint(x: at.x - 3 * scale, y: mouthY - 0.6))
                mouth.addQuadCurve(to: CGPoint(x: at.x + 3 * scale, y: mouthY - 0.6), control: CGPoint(x: at.x, y: mouthY + 2.8 * scale))
            } else {
                smile(4.5 * scale)
            }
        } else {
            switch pose.mood {
            case .training where pose.squint > 0.3, .almost, .cheering:
                smile((pose.mood == .cheering ? 5.8 : 4.5) * scale)
            case .training:
                mouth.move(to: CGPoint(x: at.x - 3.6 * scale, y: mouthY))
                mouth.addQuadCurve(to: CGPoint(x: at.x + 3.6 * scale, y: mouthY), control: CGPoint(x: at.x, y: mouthY + 3.8 * scale))
            case .unconfirmed:
                mouth.move(to: CGPoint(x: at.x - 4.2 * scale, y: mouthY + 1))
                for x in stride(from: -4.2, through: 4.2, by: 0.7) { mouth.addLine(to: CGPoint(x: at.x + x * scale, y: mouthY + 1 + sin(x * 1.5) * 1.05 * scale)) }
            case .late:
                mouth.move(to: CGPoint(x: at.x - 3.2 * scale, y: mouthY + 1))
                mouth.addQuadCurve(to: CGPoint(x: at.x + 3.2 * scale, y: mouthY + 1), control: CGPoint(x: at.x, y: mouthY + 0.2))
            case .sorry:
                mouth.move(to: CGPoint(x: at.x - 4 * scale, y: mouthY + 2))
                mouth.addQuadCurve(to: CGPoint(x: at.x + 4 * scale, y: mouthY + 2), control: CGPoint(x: at.x, y: mouthY - 2.2 * scale))
            case .asleep:
                mouth.addEllipse(in: CGRect(x: at.x - 1.4 * scale, y: mouthY - 1.4 * scale, width: 2.8 * scale, height: 2.8 * scale))
            }
        }
        context.stroke(mouth, with: .color(ink), style: width)
        if pose.mood == .late && !glaring && !wincing {
            let x: Double = at.x + 16.5 * scale, y: Double = at.y - 11 * scale
            var sweat = Path()
            sweat.move(to: CGPoint(x: x, y: y))
            sweat.addQuadCurve(to: CGPoint(x: x, y: y + 7.6), control: CGPoint(x: x + 4.4, y: y + 7))
            sweat.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - 4.4, y: y + 7))
            context.fill(sweat, with: .color(Color(red: 0.66, green: 0.88, blue: 1)))
            context.stroke(sweat, with: .color(Color(red: 0.2, green: 0.45, blue: 0.75).opacity(0.7)), lineWidth: 0.7)
        }
    }

    // The mark a drawn face wears when it has had enough: four small hooks about a cross.
    private static func vexed(_ context: inout GraphicsContext, at: CGPoint, size: Double) {
        var mark = Path()
        for quarter in 0..<4 {
            let angle: Double = Double(quarter) * .pi / 2 + .pi / 4
            mark.move(to: CGPoint(x: at.x + size * cos(angle - 0.5), y: at.y + size * sin(angle - 0.5)))
            mark.addQuadCurve(to: CGPoint(x: at.x + size * cos(angle + 0.5), y: at.y + size * sin(angle + 0.5)),
                              control: CGPoint(x: at.x + size * 0.42 * cos(angle), y: at.y + size * 0.42 * sin(angle)))
        }
        context.stroke(mark, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: size * 0.56, lineCap: .round, lineJoin: .round))
        context.stroke(mark, with: .color(Color(red: 0.86, green: 0.13, blue: 0.1)), style: StrokeStyle(lineWidth: size * 0.32, lineCap: .round, lineJoin: .round))
    }

    // Sparks drift off the crown, more of them the harder the machine works. A touch throws a handful.
    // Flat out, the fire has a second and taller one around it that never settles: a sheath of
    // light streaming upward, with streaks rising through it.
    private static func aura(_ body: inout GraphicsContext, _ pose: PetPose, _ fire: Fire, tones: Tones, surge: Double, t: Double) {
        var around = fire
        around.height = fire.height * 1.42
        around.half = fire.half * 1.36
        around.belly = fire.belly * 1.22
        around.pace = fire.pace * 1.7
        around.rate = fire.rate * 2.1
        around.licks = 1
        around.time = fire.time + 3.7    // its own moments, not the body's a size larger
        around.flecks = !pose.still
        let sheath = shapes(around, inset: 0)
        glow(&body, sheath, soft: 5.5, color: tones.tip.color, opacity: (pose.dark ? 0.75 : 0.6) * surge)
        let light = tones.tip.mixed(Tone(0xFFFFFF), 0.3).color, line = tones.line.color
        body.drawLayer { layer in
            layer.opacity = 0.52 * surge
            cel(&layer, sheath, soft: 1.5, cut: 0.5, color: light)
            layer.blendMode = .destinationOver
            cel(&layer, sheath, soft: 1.5, cut: 0.2, color: line)
        }
        guard !pose.still else { return }
        for index in 0..<7 {
            let seed: Double = (Double(index) * 0.618).truncatingRemainder(dividingBy: 1)
            let phase: Double = (t * (1.5 + 0.5 * sin(seed * 9)) + seed * 3).truncatingRemainder(dividingBy: 1)
            let x: Double = Double(foot.x) + (seed * 2 - 1) * around.half * 1.04
            let y: Double = max(fire.top + 9, Double(foot.y) - 6 - phase * around.height)
            let long: Double = 4 + 7 * sin(phase * .pi)
            var streak = Path()
            streak.move(to: CGPoint(x: x, y: y))
            streak.addLine(to: CGPoint(x: x, y: y - long))
            body.stroke(streak, with: .color(Color.white.opacity(0.9 * surge * sin(phase * .pi))), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
    }

    // One of the small flames that play around it: the same fire with two dots for eyes.
    private static func kid(_ context: inout GraphicsContext, _ kid: PetKid, tones: Tones, dark: Bool) {
        let r: Double = kid.size
        let wide: Double = r * (1 + 0.45 * kid.squash), tall: Double = r * 2.5 * (1 - 0.42 * kid.squash)
        let x: Double = Double(kid.at.x), y: Double = Double(kid.at.y)
        func flame(_ grow: Double) -> Path {
            let w: Double = wide + grow, h: Double = tall + grow * 1.5, base: Double = y + grow * 0.7
            let tip = CGPoint(x: x + kid.lean * r * 1.2, y: base - h)
            var path = Path()
            path.move(to: tip)
            path.addCurve(to: CGPoint(x: x + w, y: base - w * 0.9), control1: CGPoint(x: x + kid.lean * r * 0.5 + w * 0.2, y: base - h * 0.62),
                          control2: CGPoint(x: x + w, y: base - w * 1.75))
            path.addQuadCurve(to: CGPoint(x: x, y: base), control: CGPoint(x: x + w, y: base))
            path.addQuadCurve(to: CGPoint(x: x - w, y: base - w * 0.9), control: CGPoint(x: x - w, y: base))
            path.addCurve(to: tip, control1: CGPoint(x: x - w, y: base - w * 1.75), control2: CGPoint(x: x + kid.lean * r * 0.5 - w * 0.2, y: base - h * 0.62))
            path.closeSubpath()
            return path
        }
        // Its shadow on the ground, fainter the higher it is.
        let up: Double = max(0, 97 - y)
        bloom(context, in: CGRect(x: x - r * 1.5, y: 96.4, width: r * 3, height: 2.6), color: .black, opacity: (dark ? 0.5 : 0.3) * max(0, 1 - up / 12))
        bloom(context, in: CGRect(x: x - r * 3, y: y - r * 3.6, width: r * 6, height: r * 4.6), color: tones.tip.color, opacity: dark ? 0.5 : 0.28)
        context.fill(flame(0.95), with: .color(tones.line.color))
        context.fill(flame(0), with: .color(tones.tip.mixed(tones.mid, 0.55).color))
        context.fill(Path(ellipseIn: CGRect(x: x - wide * 0.72, y: y - wide * 1.58, width: wide * 1.44, height: wide * 1.52)), with: .color(tones.mid.mixed(tones.inner, 0.6).color))
        context.fill(Path(ellipseIn: CGRect(x: x - wide * 0.46, y: y - wide * 1.12, width: wide * 0.92, height: wide * 0.98)), with: .color(tones.inner.mixed(tones.core, 0.6).color))
        guard r >= 2.4 else { return }
        let dot: Double = max(0.6, r * 0.18)
        for side in [-1.0, 1.0] {
            let center = CGPoint(x: x + side * wide * 0.36 + kid.lean * r * 0.2, y: y - wide * 0.9)
            context.fill(Path(ellipseIn: CGRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2)), with: .color(ink))
            context.fill(Path(ellipseIn: CGRect(x: center.x - dot * 0.7, y: center.y - dot * 0.8, width: dot * 0.6, height: dot * 0.6)), with: .color(.white.opacity(0.9)))
        }
        // It is enjoying itself.
        var smile = Path()
        smile.move(to: CGPoint(x: x - wide * 0.2 + kid.lean * r * 0.2, y: y - wide * 0.52))
        smile.addQuadCurve(to: CGPoint(x: x + wide * 0.2 + kid.lean * r * 0.2, y: y - wide * 0.52), control: CGPoint(x: x + kid.lean * r * 0.2, y: y - wide * 0.3))
        context.stroke(smile, with: .color(ink), style: StrokeStyle(lineWidth: max(0.5, r * 0.11), lineCap: .round))
    }

    private static func sparks(_ context: inout GraphicsContext, _ pose: PetPose, time: Double, height: Double, half: Double, lean: Double, tone: Color) {
        if pose.still || pose.form.heat < 0.6 { return }
        let lively = pose.activity
        let count: Int = 1 + Int(lively * 3) + (pose.mood == .almost || pose.mood == .cheering ? 2 : 0)
        for index in 0..<count {
            let seed: Double = Double(index) * 1.618 + 0.3
            let pace: Double = 0.28 + 0.4 * lively + 0.1 * seed.truncatingRemainder(dividingBy: 1)
            let phase: Double = (time * pace + seed).truncatingRemainder(dividingBy: 1)
            let from: Double = (seed * 3.1).truncatingRemainder(dividingBy: 1) - 0.5
            let x: Double = foot.x + from * half * 1.5 + sin(seed * 7 + time * 2.4) * 3.4 * phase + lean * height * (0.6 + phase)
            let y: Double = foot.y - pose.lift - height * (0.7 + 0.5 * phase)
            let size: Double = 1.5 * (1 - phase * 0.7)
            let shown: Double = 1 - phase * phase
            // Each leaves a short tail down the way it came, and every third one twinkles.
            let swing: Double = cos(seed * 7 + time * 2.4) * 3.4 * phase * 0.5
            let long: Double = (1.6 + 2.2 * lively) * (1 - phase)
            var tail = Path()
            tail.move(to: CGPoint(x: x - size * 0.42, y: y))
            tail.addLine(to: CGPoint(x: x + size * 0.42, y: y))
            tail.addLine(to: CGPoint(x: x - swing * 0.6, y: y + long))
            tail.closeSubpath()
            context.fill(tail, with: .color(tone.opacity(0.32 * shown)))
            if index % 3 == 2 {
                context.fill(star(CGPoint(x: x, y: y), size * (1.1 + 0.7 * abs(sin(time * 5 + seed)))), with: .color(tone.opacity(shown)))
            } else {
                context.fill(Path(ellipseIn: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)), with: .color(tone.opacity(shown)))
            }
        }
        if pose.burst < 0.7 {
            let k: Double = pose.burst / 0.7
            for index in 0..<8 {
                let angle: Double = -.pi * (0.06 + 0.88 * Double(index) / 7)
                let far: Double = half * 0.9 + (11 + 5 * Double(index % 3)) * (1 - pow(1 - k, 2.4))
                let x: Double = foot.x + far * cos(angle)
                let y: Double = foot.y - height * 0.34 + far * sin(angle) * 1.1 + 10 * k * k
                let size: Double = 2.4 * (1 - k) + 0.5
                context.fill(Path(ellipseIn: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)), with: .color(tone.opacity(1 - k)))
            }
        }
    }

    static func draw(_ context: inout GraphicsContext, _ pose: PetPose) {
        let t: Double = pose.still ? 0.9 : pose.time
        let held: Double = pose.still ? 0.9 : pose.drawn ?? (pose.time * drawings).rounded(.down) / drawings
        let lively: Double = pose.still ? 0.3 : pose.activity
        var form = pose.form
        if pose.mood == .asleep && !pose.still { form.heat += 0.07 * sin(t * 0.9) }   // an ember breathes
        // Blown on it is bent low and all but out. In a huff it is rounder, bigger and redder.
        form.size *= (1 - 0.1 * pose.gust) * (1 + 0.17 * pose.puff)
        form.tall *= (1 - 0.42 * pose.gust) * (1 - 0.2 * pose.puff)
        form.heat = form.heat * (1 - 0.6 * pose.gust) + 0.2 * pose.puff
        let tones = tones(form, flare: pose.flare, anger: pose.puff, fuel: pose.fuel)
        let warmth: Double = min(1, max(0, form.heat + pose.flare * 0.3))
        let scale: Double = form.size * (1 + 0.04 * pose.near)
        let height: Double = 54 * scale * form.tall
        let half: Double = 22 * scale * (0.84 + 0.16 * min(1, form.tall)) * (1 + 0.07 * pose.puff)
        let lean: Double = pose.lean + (pose.mood == .sorry ? 0.16 : 0)
        var fire = Fire(time: held, pace: 3 + 3.6 * lively + 2 * pose.flare, rate: 0.75 + 0.85 * lively + 0.8 * pose.flare,
                        height: height, half: half, belly: min(height * 0.9, half * 1.36), lean: lean,
                        licks: min(1, max(0, (form.tall - 0.55) / 0.3)), flare: pose.flare,
                        top: foot.y - (foot.y - pose.lift - 4) / (1 - min(0, pose.squash)), flecks: !pose.still && !pose.plain && form.heat > 0.5)
        let outer = shapes(fire, inset: 0)
        // The shapes inside run a drawing behind the one around them, which is what makes a fire
        // look lit from within.
        fire.time = held - 1 / drawings
        let middle = shapes(fire, inset: 2.9 * scale)
        fire.time = held - 2 / drawings
        let inner = shapes(fire, inset: 6.2 * scale)
        fire.time = held - 3 / drawings
        let heart = shapes(fire, inset: 10.4 * scale, heart: true)

        if !pose.bare {
            bloom(context, in: CGRect(x: 20, y: 91.6, width: 56, height: 8.4), color: Color(red: 0.14, green: 0.06, blue: 0.05), opacity: pose.dark ? 0.62 : 0.3)
        }
        // Squash and stretch about the point it stands on. Flat out, it trembles with the effort.
        let surge: Double = min(1, max(0, pose.surge))
        var body = context
        body.translateBy(x: foot.x + (pose.still ? 0 : 0.45 * surge * sin(t * 52)), y: foot.y - pose.lift)
        body.scaleBy(x: 1 + pose.squash, y: 1 - pose.squash)
        body.translateBy(x: -foot.x, y: -foot.y)

        // The light it throws: a wide red one all round, and a close warm one in the shape of the fire.
        let pulse: Double = pose.still ? 0 : 0.05 * sin(t * 2.3)
        let aroundX: Double = Double(foot.x) + lean * height * 0.3 - half * 2.05, aroundY: Double = Double(foot.y) - height * 1.12 - 5
        bloom(body, in: CGRect(x: aroundX, y: aroundY, width: half * 4.1, height: height * 1.3 + 12), color: tones.tip.color,
              opacity: ((pose.dark ? 0.42 : 0.2) + pulse) * warmth)
        glow(&body, outer, soft: 4.2, color: tones.mid.mixed(tones.tip, 0.3).color, opacity: ((pose.dark ? 0.7 : 0.5) + pulse) * warmth)
        if surge > 0.02 && !pose.plain {
            var whole = fire
            whole.time = held
            aura(&body, pose, whole, tones: tones, surge: surge, t: t)
        }
        if !pose.bare { chip(&context, pose, light: tones.inner, warmth: warmth) }

        let soft: Double = 1.25
        let features: Double = 0.6 + 0.4 * scale
        let eyeUp: Double = max(fire.belly * 0.45, 7.4 * features)
        let eyes = CGPoint(x: foot.x + lean * height * 0.1 + pose.look.width * 1.6 * features, y: foot.y - eyeUp - pose.look.height * 0.9 * features)
        // Turning its back, the face goes round the side of it and out of sight.
        let swing: Double = min(1, abs(pose.turn)) * .pi / 2
        let aside: Double = (pose.turn < 0 ? -1 : 1) * half * 0.95 * sin(swing)
        body.drawLayer { flame in
            cel(&flame, outer, soft: soft, cut: 0.5, color: tones.tip.color)
            flame.blendMode = .sourceAtop
            // Redder toward the tips, warmer toward the foot.
            flame.fill(Path(CGRect(origin: .zero, size: size)),
                       with: .linearGradient(Gradient(colors: [tones.tip.faded(0), tones.base.color]),
                                             startPoint: CGPoint(x: foot.x, y: foot.y - height * 0.75), endPoint: CGPoint(x: foot.x, y: foot.y - height * 0.1)))
            cel(&flame, middle, soft: soft, cut: 0.5, color: tones.mid.color)
            cel(&flame, inner, soft: soft, cut: 0.5, color: tones.inner.color)
            // The heart of it: a fourth, palest shape with tongues of its own, and a soft light
            // behind the face.
            if !pose.plain && form.heat > 0.45 {
                cel(&flame, heart, soft: soft, cut: 0.5, color: tones.inner.mixed(tones.core, 0.72).color)
            }
            let heartX: Double = Double(eyes.x) + aside * 0.8 - half * 0.9, heartY: Double = Double(eyes.y) - half * 0.58
            if !pose.plain { bloom(flame, in: CGRect(x: heartX, y: heartY, width: half * 1.8, height: half * 1.3), color: tones.core.color, opacity: 0.8 * cos(swing)) }
            // The colored line a cel of fire is traced with, behind the rest.
            flame.blendMode = .destinationOver
            cel(&flame, outer, soft: soft, cut: 0.2, color: tones.line.color)
        }
        // The light of the inside, laid over its own edges.
        let lightX: Double = Double(foot.x) + lean * height * 0.08 - half * 0.95, lightY: Double = Double(foot.y) - fire.belly * 1.12
        bloom(body, in: CGRect(x: lightX, y: lightY, width: half * 1.9, height: fire.belly * 1.2), color: tones.inner.color, opacity: 0.26 * warmth, adding: true)

        let blush = Tone(0xF2452C).mixed(Tone(0xF07A8C), max(form.cool, pose.fuel.cold) * 1.4).color
        if pose.plain { return }
        if swing < 1.5 {
            var front = body
            if swing > 0 {
                // It stays on the body: what has gone past the edge is not seen.
                fire.time = held
                front.clip(to: Self.body(fire, inset: 1.4))
                front.translateBy(x: eyes.x + aside, y: 0)
                front.scaleBy(x: max(0.06, cos(swing)), y: 1)
                front.translateBy(x: -eyes.x, y: 0)
            }
            face(&front, pose, at: eyes, drop: min(8.6 * features, eyeUp - 2.4), scale: features, blush: blush)
        }

        sparks(&context, pose, time: held, height: height, half: half, lean: lean, tone: tones.inner.color)
        if pose.bare { return }   // a mark has no room for what floats beside it
        for small in pose.kids where small.size > 0.3 { kid(&context, small, tones: tones, dark: pose.dark) }
        let tip = CGPoint(x: foot.x + lean * height, y: foot.y - pose.lift - height)
        if pose.pleased > 0.05 && !pose.still {
            // Stroked, it gives off a few small sparks of its own.
            for index in 0..<3 {
                let phase: Double = (t * 0.85 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                let x: Double = Double(tip.x) + (Double(index) - 1) * half * 0.7 + sin(t * 2.6 + Double(index) * 2.1) * 2
                let y: Double = max(7, Double(tip.y) + 9 - phase * 17)
                let spark = star(CGPoint(x: x, y: y), 1.3 + 2.5 * sin(phase * .pi))
                let shown: Double = pose.pleased * sin(phase * .pi)
                context.stroke(spark, with: .color(tones.tip.faded(shown)), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
                context.fill(spark, with: .color(Color(red: 1, green: 0.86, blue: 0.36).opacity(shown)))
            }
        }
        if pose.puff > 0.2 {
            // Smoke off the top of it, and the mark of a temper beside it.
            for index in 0..<3 {
                let phase: Double = pose.still ? 0.2 + Double(index) * 0.28 : (t * 0.75 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                let radius: Double = 2.4 + 3.8 * phase
                let x: Double = Double(tip.x) + (Double(index) - 1) * 7 + sin(phase * 5 + Double(index)) * 2.5
                let y: Double = max(radius + 1, Double(tip.y) + 5 - phase * 17)
                bloom(context, in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2),
                      color: pose.dark ? Color.white : Color(white: 0.3), opacity: 0.6 * pose.puff * (1 - phase))
            }
            let away: Double = pose.turn > 0 ? -1 : 1
            let throb: Double = pose.still ? 1 : 1 + 0.14 * sin(t * 9)
            vexed(&context, at: CGPoint(x: foot.x + away * (half + 6.5), y: foot.y - pose.lift - height * 0.74), size: 4.6 * throb * min(1, pose.puff * 1.6))
        }
        switch pose.mood {
        case .unconfirmed:
            let bob: Double = pose.still ? 0 : sin(t * 2.2) * 1.5
            context.draw(Text("?").font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundColor(.orange),
                         at: CGPoint(x: foot.x + half + 9, y: foot.y - height * 0.8 + bob))
        case .asleep:
            for index in 0..<2 {
                let phase: Double = pose.still ? 0.3 + Double(index) * 0.35 : (t * 0.28 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                context.draw(Text("z").font(.system(size: 8 + phase * 5, weight: .bold, design: .rounded))
                    .foregroundColor((pose.dark ? Color.white : Color(white: 0.25)).opacity(0.8 * (1 - phase))),
                             at: CGPoint(x: foot.x + half * 0.7 + phase * 14, y: tip.y - 7 - phase * 20))
            }
        case .cheering:
            for index in 0..<4 {
                let angle: Double = Double(index) * 1.45 - 2.2
                let twinkle: Double = pose.still ? 0.8 : abs(sin(t * 2.4 + Double(index) * 1.3))
                let at = CGPoint(x: foot.x + (half + 13) * cos(angle), y: foot.y - height * 0.5 + height * 0.52 * sin(angle))
                context.fill(star(at, 2 + 3 * twinkle), with: .color(Color(red: 1, green: 0.8, blue: 0.3).opacity(0.55 + 0.45 * twinkle)))
            }
        case .sorry:
            for index in 0..<2 {
                let phase: Double = pose.still ? 0.3 + Double(index) * 0.4 : (t * 0.33 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                let radius: Double = 2.6 + 3.4 * phase
                let puff = CGRect(x: tip.x + sin(phase * 5 + Double(index)) * 3 - radius, y: tip.y - 4 - phase * 17 - radius, width: radius * 2, height: radius * 2)
                bloom(context, in: puff, color: pose.dark ? Color.white : Color(white: 0.3), opacity: 0.5 * (1 - phase))
            }
        default: break
        }
    }
}

// Momentum, and the small things it does by itself. Its size overshoots a touch on the way to a
// new one, the heat and shape follow a mood slowly, the tip trails when it is carried and swings
// back after, it squashes and flares when touched, the eyes follow the pointer, and when the
// pointer is away it looks about for itself.
//
// It can be teased, too. A pointer that sweeps past it fast blows it over and all but out, and it
// glares after the pointer once it has caught again. A pointer rubbed to and fro over its head is
// a stroke, and it shuts its eyes and gives off sparks. Poked too many times in a row it puffs up,
// turns its back for a few seconds and looks round once to see whether you are sorry.
final class PetPhysics {
    private var last: Date?
    private var clock = 0.0
    private var level = 0.0, levelSpeed = 0.0
    private var form: PetForm?
    private var sizeSpeed = 0.0
    private var lean = 0.0, leanSpeed = 0.0
    private var squash = 0.0, squashSpeed = 0.0
    private var look = CGSize.zero
    private var place: CGPoint?
    private var speed = CGVector.zero, drift = 0.0
    private var carried = 0.0
    private var near = 0.0
    private var flare = 0.0
    private var blinkAt = 2.5, twice = false, touched = -9.0
    private var mood: PetMood?
    private var fuel = PetFuel(), burning: PetFuel?
    private var playAt: Double?, playNext = 5.0, playWay = 1.0, playTwo = false
    private var pointer: CGPoint?
    private var pointerMoved = -9.0
    private var glance = CGSize.zero, glanceAt = 0.7, glanceUntil = 0.0
    private var drawnAt = -1.0, busyUntil = 0.0
    private var state: UInt64 = 0x2545F4914F6CDD1D
    // The pointer's last tenth of a second, by a clock that is not slowed for a late frame.
    private var wall = 0.0
    private var swept = [(at: Double, point: CGPoint)]()
    private var blownAt = -9.0, blow = 0.0, blowWay = 0.0, caught = true
    private var rubs = [Double](), rubWay = 0.0, rubRun = 0.0, rubSeen = -9.0, stroked = false, pleased = 0.0
    private var annoyed = 0.0, side = 1.0
    private var sulkAt: Double?, sulkWay = 1.0

    // How many pokes in quick succession it takes. Each is forgotten again in about a second.
    static let patience = 4.2

    // Its own dice, so a check draws the same thing every time.
    private func chance() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / Double(1 << 53)
    }

    // A touch: it squashes, springs back, flares up and throws sparks. One touch too many and it
    // has had enough.
    func poke() {
        if sulkAt != nil {
            squashSpeed += 0.7    // it feels it, and takes no notice
            return
        }
        annoyed += 1
        squashSpeed += 2.8
        if annoyed >= Self.patience, let mood, mood != .asleep {
            sulkAt = clock
            sulkWay = -side
            squashSpeed -= 4.2
            return
        }
        flare = 1
        touched = clock
    }

    private func ease(_ k: Double) -> Double {
        let c = min(1, max(0, k))
        return c * c * (3 - 2 * c)
    }

    // One hop of a small flame, from where it was to where it lands.
    private func hop(_ k: Double, from a: CGPoint, to b: CGPoint, high: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k - 4 * high * k * (1 - k))
    }
    // The whole game of one small flame: out of the fire's side and down beside the chip, a hop
    // or two on the spot, round the front of the chip to the other side, and back in with a leap.
    static let game = 3.36
    private func kid(_ time: Double, way: Double, half: Double, height: Double) -> PetKid? {
        guard time >= 0 else { return nil }
        let ground = 97.0, side = 48 + way * 34, other = 48 - way * 34
        let out = CGPoint(x: 48 + way * half * 0.75, y: 83.4 - height * 0.42)
        let home = CGPoint(x: 48 - way * half * 0.3, y: 83.4 - height * 0.5)
        // Where each hop lands, how long it takes and how high it goes.
        let hops: [(CGPoint, Double, Double)] = [
            (CGPoint(x: side, y: ground), 0.5, 7), (CGPoint(x: side - way * 3, y: ground), 0.42, 9), (CGPoint(x: side, y: ground), 0.36, 5),
            (CGPoint(x: 48 + way * 12, y: ground), 0.38, 6), (CGPoint(x: 48 - way * 12, y: ground), 0.38, 6), (CGPoint(x: other, y: ground), 0.38, 6),
            (CGPoint(x: other + way * 3, y: ground), 0.36, 5), (home, 0.58, 13)]
        var from = out, left = time
        for (index, stop) in hops.enumerated() {
            if left < stop.1 {
                let k: Double = left / stop.1
                let first = index == 0, last = index == hops.count - 1
                var small = PetKid()
                small.at = hop(k, from: from, to: stop.0, high: stop.2)
                // It grows out of the fire as it leaves and is taken back in as it lands in it.
                small.size = 5 * ease(first ? k / 0.45 : last ? (1 - k) / 0.3 : 1)
                let edge: Double = min(k, 1 - k)
                let landing: Double = (first && k < 0.5) || (last && k > 0.5) ? 0 : max(0, 1 - edge / 0.16)
                small.squash = 0.55 * landing - 0.25 * sin(k * .pi)
                small.lean = max(-1, min(1, Double(stop.0.x - from.x) / 14))
                return small
            }
            left -= stop.1
            from = stop.0
        }
        return nil
    }

    func step(_ now: Date, target: Double, frame: CGRect, pointer at: CGPoint, mood: PetMood, fuel wanted: PetFuel = PetFuel(), idle: Bool = false) -> PetPose {
        let real = min(0.5, max(0, last.map { now.timeIntervalSince($0) } ?? 0))
        let dt = min(0.05, real)
        last = now
        clock += dt
        wall += real
        // What it burns changes over a couple of seconds and starts with a flare, the way a fire
        // takes to something new. The first thing it is given it simply burns.
        if let before = burning {
            if before != wanted {
                flare = max(flare, 0.6)
                squashSpeed -= 1.1
            }
            fuel = fuel.moved(toward: wanted, by: dt / 1.8)
        } else {
            fuel = wanted
        }
        burning = wanted
        if let before = self.mood, before != mood {
            squashSpeed += 1.5
            flare = max(flare, 0.7)
            // What the run has to say comes before a sulk.
            if let began = sulkAt { sulkAt = min(began, clock - 4.7) }
        }
        self.mood = mood
        levelSpeed += ((target - level) * 26 - levelSpeed * 7.5) * dt
        level += levelSpeed * dt
        let aim = PetForm.of(mood, level: target)
        var shape = form ?? aim
        sizeSpeed += ((aim.size - shape.size) * 60 - sizeSpeed * 9) * dt
        shape.size += sizeSpeed * dt
        let follow = min(1, dt * 3.2)
        shape.tall += (aim.tall - shape.tall) * follow
        shape.heat += (aim.heat - shape.heat) * follow
        shape.cool += (aim.cool - shape.cool) * follow
        form = shape
        let center = CGPoint(x: frame.midX, y: frame.maxY)
        if dt > 0, let place {
            let moved = CGVector(dx: (center.x - place.x) / dt, dy: (center.y - place.y) / dt)
            leanSpeed -= (moved.dx - speed.dx) * 0.003
            // Pulled up it squashes for a moment, let fall it stretches.
            squashSpeed += min(0.6, abs(moved.dx - speed.dx) * 0.0004) + min(0.5, max(-0.5, (moved.dy - speed.dy) * 0.0006))
            speed = moved
            drift += (moved.dx - drift) * min(1, dt * 8)
            let going: Double = hypot(moved.dx, moved.dy) > 30 ? 1 : 0
            carried += (going - carried) * min(1, dt * (going > carried ? 12 : 3.5))
        }
        place = center

        // Where it stands on the screen, and how tall it is there.
        let unit: Double = frame.width > 0 ? frame.width / 176 : 1
        let ground = CGPoint(x: frame.midX, y: frame.maxY - 83.4 * unit)
        let tall: Double = 54 * shape.size * shape.tall * unit
        let broad: Double = 22 * shape.size * unit
        side = at.x >= ground.x ? 1 : -1
        let before = pointer
        if let before, hypot(at.x - before.x, at.y - before.y) > 1.5 { pointerMoved = clock }
        pointer = at

        // Blown on. The pointer has to come from one side of it and go on past the other, fast: one
        // that stops on it, or sets off from it, is not a wind.
        swept.append((wall, at))
        while swept.count > 1, wall - swept[1].at >= 0.1 { swept.removeFirst() }
        if let from = swept.first, clock - blownAt > 2.6, carried < 0.1 {
            let span: Double = wall - from.at
            let mx: Double = at.x - from.point.x, my: Double = at.y - from.point.y, long: Double = hypot(mx, my)
            if span > 0.02, span < 0.3, long > span * 1000 {
                let ox: Double = ground.x - from.point.x, oy: Double = ground.y + tall * 0.5 - from.point.y
                let along: Double = (ox * mx + oy * my) / long
                let off: Double = abs(ox * my - oy * mx) / long
                let reach: Double = broad + 24 * unit
                if along > 20 * unit, long - along > 20 * unit, off < reach {
                    let hard: Double = min(1, (long / span - 1000) / 1800)
                    let strength: Double = (0.5 + 0.5 * hard) * (1 - 0.35 * off / reach)
                    blownAt = clock
                    blowWay = mx / long
                    if mood == .asleep {
                        // An ember glows when it is blown on.
                        flare = max(flare, 0.55 + 0.45 * strength)
                        leanSpeed += blowWay * strength * 2
                        blow = 0
                    } else {
                        blow = strength
                        caught = false
                        leanSpeed += blowWay * strength * 6.5
                        // The screen's up is up: a sweep downward presses it flat.
                        squashSpeed += -my / long * strength * 2.4 + 0.6 * strength
                    }
                }
            }
        }
        // Bent over while the wind lasts, then catching again with a flare, then a look.
        let gone: Double = clock - blownAt
        var gust = 0.0, wince = 0.0, glare = 0.0
        if blow > 0 {
            gust = blow * (gone < 0.16 ? ease(gone / 0.16) : gone < 0.5 ? 1 : 1 - ease((gone - 0.5) / 0.4))
            wince = gone < 0.56 ? 1 : 0
            glare = gone < 0.56 ? 0 : gone < 2 ? 1 : max(0, 1 - (gone - 2) / 0.4)
            if gone > 0.56, !caught {
                caught = true
                flare = max(flare, 0.9)
                squashSpeed -= 1.5
            }
            if gone > 2.4 { blow = 0 }
        }

        // Stroked: the pointer going to and fro over its head.
        let onHead: Bool = abs(at.x - ground.x) < broad + 8 * unit && at.y > ground.y + tall * 0.34 && at.y < ground.y + tall + 13 * unit
        if let before, real > 0 {
            let mx: Double = at.x - before.x
            let fast: Double = hypot(mx, at.y - before.y) / real
            if onHead, fast < 1000 {
                rubSeen = clock
                if abs(mx) / real > 28 {
                    let way: Double = mx > 0 ? 1 : -1
                    if rubWay != 0, way != rubWay {
                        if rubRun >= 5 * unit { rubs.append(clock) }
                        rubRun = 0
                    }
                    rubWay = way
                    rubRun += abs(mx)
                }
            } else if clock - rubSeen > 0.35 {
                rubWay = 0
                rubRun = 0
                rubs.removeAll()
            }
        }
        rubs.removeAll { clock - $0 > 1.3 }
        let stroking: Bool = rubs.count >= 2 && clock - rubSeen < 0.35 && carried < 0.1 && wince == 0
        if stroking, !stroked {
            squashSpeed += 0.9
            // Made up to, it comes round sooner.
            if let began = sulkAt, clock - began > 1.2 { sulkAt = min(began, clock - 4.7) }
        }
        stroked = stroking
        pleased += ((stroking ? 1 : 0) - pleased) * min(1, dt * (stroking ? 7 : 2.4))

        // In a huff: puffed up at once, its back turned, one look round, and then round again.
        annoyed = max(0, annoyed - dt * 0.9)
        var puff = 0.0, turn = 0.0, huff = 0.0, peeking = false, sulking = false
        if let began = sulkAt {
            let s: Double = clock - began
            func over(_ a: Double, _ b: Double) -> Double { ease((s - a) / (b - a)) }
            puff = s < 5 ? over(0, 0.28) : 1 - over(5, 5.5)
            if s < 0.85 { turn = 0 }
            else if s < 1.2 { turn = over(0.85, 1.2) }
            else if s < 2.7 { turn = 1 }
            else if s < 3 { turn = 1 - 0.48 * over(2.7, 3) }
            else if s < 3.5 { turn = 0.52 }
            else if s < 3.7 { turn = 0.52 + 0.48 * over(3.5, 3.7) }
            else if s < 4.7 { turn = 1 }
            else { turn = 1 - over(4.7, 5.2) }
            turn *= sulkWay
            huff = s < 5.2 ? 1 : 1 - over(5.2, 5.7)
            peeking = s >= 2.7 && s < 3.7
            sulking = s >= 0.85 && s < 4.9
            if s - dt < 3.5, s >= 3.5 { squashSpeed += 1.3 }   // and round again, with a toss
            if s >= 5.7 {
                sulkAt = nil
                annoyed = 0
            }
        }

        // While it is carried the tip trails behind, and swings a few times once it is let go. A
        // wind holds it over for as long as it blows.
        var trail = min(0.36, max(-0.36, -drift * 0.0018))
        if blow > 0 { trail += blowWay * 0.42 * blow * max(0, 1 - gone / 0.5) }
        leanSpeed += ((trail - lean) * 70 - leanSpeed * 5.5) * dt
        lean = min(0.62, max(-0.62, lean + leanSpeed * dt))
        squashSpeed += (-squash * 150 - squashSpeed * 7) * dt
        squash = min(0.17, max(-0.17, squash + squashSpeed * dt))
        flare *= exp(-dt * 3)

        // Where it looks: at the pointer while that is about, down the road while it is carried,
        // and otherwise wherever it likes for a moment.
        let eyes = CGPoint(x: frame.midX, y: frame.maxY - 68 * unit)
        let dx = at.x - eyes.x, dy = at.y - eyes.y, far = max(1, hypot(dx, dy))
        // With its back turned the pointer may come as close as it likes.
        let close: Double = sulking ? 0 : max(0, min(1, 1 - (far - 30 * unit) / (110 * unit)))
        near += (close - near) * min(1, dt * 7)
        // With little to do it plays: a small flame hops out of it, sometimes two, and it watches
        // them go round. Anything that happens to it ends the game.
        let free: Bool = mood == .training && sulkAt == nil && carried < 0.1 && blow == 0 && !stroking && close < 0.4
        if !free { playAt = nil; playNext = max(playNext, clock + 3) }
        if playAt == nil, free, idle, clock >= playNext {
            playAt = clock
            playWay = chance() < 0.5 ? -1 : 1
            playTwo = chance() < 0.45
        }
        var small = [PetKid]()
        if let began = playAt, let shape = form {
            let high: Double = 54 * shape.size * shape.tall, wide: Double = 22 * shape.size * (0.84 + 0.16 * min(1, shape.tall))
            let whole: Double = Self.game + (playTwo ? 0.42 : 0)
            for late in playTwo ? [0, 0.42] : [0] {
                if let one = kid(clock - began - late, way: playWay, half: wide, height: high) { small.append(one) }
                // Each is swallowed with a small gulp of flame.
                let back: Double = began + late + Self.game
                if clock >= back, clock - dt < back { flare = max(flare, 0.38); squashSpeed += 1.3 }
            }
            if clock - began >= whole {
                playAt = nil
                playNext = clock + 5 + chance() * 7
            }
        }
        var aimLook = CGSize.zero
        if peeking {
            aimLook = CGSize(width: -sulkWay * 0.95, height: -0.05)
        } else if sulking {
            aimLook = CGSize(width: sulkWay * 0.5, height: 0)
        } else if glare > 0 {
            // After whatever blew on it, however far that has got.
            aimLook = CGSize(width: dx / far * 0.95, height: dy / far * 0.95)
        } else if carried > 0.4 {
            aimLook = CGSize(width: speed.dx > 0 ? 0.85 : -0.85, height: 0.1)
        } else if far < 150 * unit || (clock - pointerMoved < 2.5 && far < 700) {
            let reach = min(1, far / (160 * unit))
            aimLook = CGSize(width: dx / far * reach, height: dy / far * reach)
        } else if let watched = small.first {
            // Its eyes are on the one that went first.
            aimLook = CGSize(width: max(-0.95, min(0.95, Double(watched.at.x - 48) / 26)), height: max(-0.85, min(0.5, Double(66 - watched.at.y) / 34)))
        } else {
            if clock >= glanceAt {
                // Now and then up at its own tip, otherwise off to one side.
                glance = chance() < 0.22 ? CGSize(width: (chance() - 0.5) * 0.3, height: 0.85)
                                         : CGSize(width: (chance() < 0.5 ? -1 : 1) * (0.55 + 0.4 * chance()), height: (chance() - 0.4) * 0.5)
                glanceUntil = clock + 0.7 + chance() * 1.1
                glanceAt = glanceUntil + 1.6 + chance() * 3.6
            }
            if clock < glanceUntil { aimLook = glance }
        }
        let quick = min(1, dt * 13)
        look.width += (aimLook.width - look.width) * quick
        look.height += (aimLook.height - look.height) * quick
        if clock >= blinkAt + 0.17 {
            // Now and then it blinks twice, never three times.
            twice = !twice && chance() < 0.22
            blinkAt = clock + (twice ? 0.1 : 2 + chance() * 3.4)
        }
        let since = clock - blinkAt

        var pose = PetPose(mood: mood, form: shape)
        pose.level = level
        pose.near = near
        // It leans a little toward a pointer that comes close, into the hand that strokes it, and
        // trembles when it is running late.
        let nuzzle: Double = 0.1 * pleased * min(1, max(-1, (at.x - ground.x) / (22 * unit)))
        pose.lean = lean + look.width * near * 0.05 + nuzzle + (mood == .late ? 0.012 * sin(clock * 19) : 0)
        pose.look = look
        pose.blink = since >= 0 && since < 0.17 ? 1 - abs(since / 0.085 - 1) : 0
        pose.flare = flare
        pose.fuel = fuel
        pose.surge = fuel.white
        pose.kids = small
        pose.carried = carried
        pose.burst = clock - touched
        pose.gust = gust
        pose.wince = wince
        // Its patience shows on its face before it runs out.
        pose.cross = max(glare, huff, min(1, max(0, (annoyed - 2.2) / 1.4)))
        pose.pleased = pleased
        pose.puff = puff
        pose.turn = turn
        pose.squint = pose.cross > 0.4 ? 0 : max(0, 1 - pose.burst / 0.5)
        pose.time = clock
        // Breathing, slower and deeper asleep. Stroked, it settles under the hand and purrs.
        var breath: Double = mood == .asleep ? 0.03 * sin(clock * 1.5) : 0.014 * sin(clock * 2.3)
        breath += pleased * (0.03 + 0.008 * sin(clock * 17))
        // In a huff it heaves.
        if puff > 0 { breath += 0.022 * puff * sin(clock * 5.2) }
        if mood == .cheering {
            // A finished run gets a hop every so often: down first, long in the air, flat on landing.
            let beat = clock.truncatingRemainder(dividingBy: 1.6)
            if beat < 0.14 {
                breath += 0.1 * sin(beat / 0.14 * .pi)
            } else if beat < 0.56 {
                let air = sin((beat - 0.14) / 0.42 * .pi)
                pose.lift = air * 8
                breath -= 0.07 * air
            } else if beat < 0.74 {
                breath += 0.09 * sin((beat - 0.56) / 0.18 * .pi)
            }
        }
        pose.squash = squash + breath
        // The fire is a new drawing once the last has been held long enough, however often it is asked for.
        if clock - drawnAt >= 0.85 / PetArt.drawings { drawnAt = clock }
        pose.drawn = drawnAt
        // While nothing but the fire moves, a frame for each drawing is enough. Every frame is wanted
        // only while it is settling, watching the pointer, blinking, hopping or being teased.
        let settling = abs(squash) > 0.004 || abs(squashSpeed) > 0.03 || abs(lean - trail) > 0.004 || abs(leanSpeed) > 0.03
            || abs(sizeSpeed) > 0.004 || abs(levelSpeed) > 0.004 || flare > 0.03 || carried > 0.02 || fuel != burning || playAt != nil
        let teased = gust > 0.01 || sulkAt != nil || abs((stroking ? 1 : 0) - pleased) > 0.02 || stroking
        // Asleep its eyes are shut, so where they would look and when they would blink does not count.
        let awake = mood != .asleep
        let watching = (awake && abs(aimLook.width - look.width) + abs(aimLook.height - look.height) > 0.012) || abs(close - near) > 0.012
            || (close > 0 && clock - pointerMoved < 0.3)
        let hopping = mood == .cheering && (clock.truncatingRemainder(dividingBy: 1.6) < 0.8 || clock.truncatingRemainder(dividingBy: 1.6) > 1.5)
        if settling || teased || watching || hopping || (awake && abs(clock - blinkAt - 0.05) < 0.2) { busyUntil = clock + 0.3 }
        pose.busy = clock < busyUntil
        return pose
    }
}

// The pet on paper, for the interface check: every mood on one sheet, and ten seconds of it being
// visited, touched and carried as an animated image.
enum PetSheet {
    struct Colors { var accent: Color, done: Color, failed: Color }

    private static func pose(_ mood: PetMood, _ level: Double, _ gauge: Color, _ activity: Double, time: Double, dark: Bool) -> PetPose {
        var pose = PetPose(mood: mood, form: PetForm.of(mood, level: level), level: level, gauge: gauge)
        pose.activity = activity
        pose.time = time
        pose.look = CGSize(width: 0.35, height: -0.2)
        pose.dark = dark
        return pose
    }

    @MainActor static func view(dark: Bool, colors: Colors) -> some View {
        var cells = [(String, PetPose)]()
        func add(_ label: String, _ mood: PetMood, _ level: Double, _ gauge: Color, _ activity: Double, _ change: (inout PetPose) -> Void = { _ in }) {
            var pose = pose(mood, level, gauge, activity, time: 1.3 + Double(cells.count) * 0.37, dark: dark)
            change(&pose)
            cells.append((label, pose))
        }
        add("training", .training, 0.55, colors.accent, 0.5)
        add("almost done", .almost, 0.92, colors.accent, 0.85)
        add("lost contact", .unconfirmed, 0.36, .orange, 0.05)
        add("past its estimate", .late, 0.96, .yellow, 0.5)
        add("finished", .cheering, 1, colors.done, 0.6) { $0.lift = 5; $0.squash = -0.05 }
        add("failed", .sorry, 0, colors.failed, 0.1)
        add("asleep", .asleep, 0, Color(red: 0.62, green: 0.66, blue: 0.74), 0)
        add("just started", .training, 0.04, colors.accent, 0.5)
        for moment in 0..<3 {
            add(moment == 0 ? "a drawing" : moment == 1 ? "the next" : "the one after", .training, 0.7, colors.accent, 0.6) { $0.time = 6 + Double(moment) / PetArt.drawings }
        }
        add("carried", .training, 0.7, colors.accent, 0.6) { $0.lean = -0.24; $0.carried = 1; $0.look = CGSize(width: -0.85, height: 0.1) }
        add("touched", .training, 0.7, colors.accent, 0.6) { $0.squash = 0.14; $0.burst = 0.1; $0.squint = 0.8; $0.flare = 0.8; $0.near = 1 }
        add("flaring up", .training, 0.7, colors.accent, 0.6) { $0.squash = -0.1; $0.burst = 0.3; $0.squint = 0.4; $0.flare = 0.5; $0.near = 1 }
        add("blown on", .training, 0.7, colors.accent, 0.6) { $0.gust = 0.9; $0.wince = 1; $0.lean = 0.52; $0.squash = 0.05 }
        add("and the look after", .training, 0.7, colors.accent, 0.6) { $0.cross = 1; $0.flare = 0.6; $0.squash = -0.07; $0.look = CGSize(width: 0.95, height: 0.1) }
        add("stroked", .training, 0.7, colors.accent, 0.6) { $0.pleased = 1; $0.squash = 0.04; $0.lean = 0.05; $0.near = 1 }
        add("poked too often", .training, 0.7, colors.accent, 0.6) { $0.puff = 1; $0.cross = 1; $0.look = CGSize(width: 0.3, height: 0.2) }
        add("its back turned", .training, 0.7, colors.accent, 0.6) { $0.puff = 1; $0.cross = 1; $0.turn = -1 }
        add("a look round", .training, 0.7, colors.accent, 0.6) { $0.puff = 1; $0.cross = 1; $0.turn = -0.52; $0.look = CGSize(width: 0.95, height: -0.05) }
        add("an ember blown on", .asleep, 0, Color(red: 0.62, green: 0.66, blue: 0.74), 0) { $0.flare = 0.9; $0.near = 0.8; $0.lean = 0.2 }
        // What it burns, which is how the machine under the run is working.
        add("GPU nearly idle", .training, 0.7, colors.accent, 0.15) { $0.fuel.red = 1 }
        add("an ordinary load", .training, 0.7, colors.accent, 0.5)
        add("GPU busy", .training, 0.7, colors.accent, 0.85) { $0.fuel.blue = 1 }
        add("flat out", .training, 0.7, colors.accent, 1) { $0.fuel.white = 1; $0.surge = 1 }
        add("CPU doing the work", .training, 0.7, colors.accent, 0.45) { $0.fuel.green = 1 }
        add("memory nearly full", .training, 0.7, colors.accent, 0.6) { $0.fuel.violet = 1 }
        add("changing color", .training, 0.7, colors.accent, 0.7) { $0.fuel.blue = 0.5; $0.flare = 0.45; $0.squash = -0.06 }
        // With little to do it plays.
        add("little to do: playing", .training, 0.7, colors.accent, 0.2) {
            $0.fuel.red = 1
            $0.look = CGSize(width: 0.9, height: -0.6)
            $0.kids = [PetKid(at: CGPoint(x: 83, y: 90), size: 5, squash: -0.2, lean: 0.2), PetKid(at: CGPoint(x: 13, y: 97), size: 5, squash: 0.4, lean: -0.5)]
        }
        let shown = cells
        return VStack(spacing: 14) {
            ForEach(0..<(shown.count + 6) / 7, id: \.self) { row in
                HStack(spacing: 14) {
                    ForEach(0..<min(7, shown.count - row * 7), id: \.self) { column in
                        let cell = shown[row * 7 + column]
                        VStack(spacing: 4) {
                            Canvas { context, _ in PetArt.draw(&context, cell.1) }
                                .frame(width: PetArt.size.width, height: PetArt.size.height)
                            Text(cell.0).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.padding(20).background(dark ? Color(white: 0.2) : Color(red: 0.86, green: 0.88, blue: 0.9)).environment(\.colorScheme, dark ? .dark : .light)
    }

    // The frames of the animated image. On the left one flame is visited by a pointer, touched,
    // carried off and set down, with the same momentum as on the desktop. On the right another
    // goes through its moods.
    @MainActor static func frames(dark: Bool, colors: Colors, rate: Double = 30, seconds: Double = 11) -> [CGImage] {
        let stage = CGSize(width: 276, height: 128)
        let home = CGPoint(x: 34, y: 12), other = CGPoint(x: 174, y: 12)
        let played = PetPhysics(), shown = PetPhysics()
        let moods: [(PetMood, Double, Color, String)] = [
            (.training, 0.45, colors.accent, "training"), (.almost, 0.93, colors.accent, "almost done"), (.cheering, 1, colors.done, "finished"),
            (.asleep, 0, Color(red: 0.62, green: 0.66, blue: 0.74), "asleep"), (.unconfirmed, 0.4, .orange, "lost contact"),
            (.late, 0.96, .yellow, "past its estimate"), (.sorry, 0, colors.failed, "failed"),
        ]
        func ease(_ k: Double) -> Double { let c = min(1, max(0, k)); return c * c * (3 - 2 * c) }
        func glide(_ t: Double, _ stops: [(Double, CGPoint)]) -> CGPoint {
            guard let first = stops.first, t > first.0 else { return stops[0].1 }
            for index in 1..<stops.count where t <= stops[index].0 {
                let a = stops[index - 1], b = stops[index], k = ease((t - a.0) / (b.0 - a.0))
                return CGPoint(x: a.1.x + (b.1.x - a.1.x) * k, y: a.1.y + (b.1.y - a.1.y) * k)
            }
            return stops[stops.count - 1].1
        }
        // The pointer's path across the stage, in the stage's own points.
        let path: [(Double, CGPoint)] = [
            (2.2, CGPoint(x: 300, y: 10)), (3.1, CGPoint(x: 132, y: 70)), (3.8, CGPoint(x: 112, y: 30)), (4.3, CGPoint(x: 84, y: 58)),
            (5.5, CGPoint(x: 84, y: 58)), (5.95, CGPoint(x: 38, y: 54)), (6.6, CGPoint(x: 116, y: 60)), (7.05, CGPoint(x: 84, y: 58)),
            (7.8, CGPoint(x: 84, y: 58)), (8.7, CGPoint(x: 150, y: 150)),
        ]
        var images = [CGImage]()
        var poked = false
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for frame in 0..<Int(seconds * rate) {
            let t = Double(frame) / rate
            let pointer = glide(t, path)
            let held = t >= 5.5 && t < 7.05
            let carriedBy: Double = held ? pointer.x - 84 : 0
            let place = CGPoint(x: home.x + carriedBy, y: home.y)
            if t >= 4.45, !poked { played.poke(); poked = true }
            // The momentum works in screen points, where up is up.
            func screen(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: 1000 - point.y) }
            func window(_ corner: CGPoint) -> CGRect { CGRect(x: corner.x - 40, y: 1000 - corner.y - 165, width: 176, height: 165) }
            var first = played.step(start.addingTimeInterval(t), target: 0.62, frame: window(place), pointer: screen(pointer), mood: .training)
            first.gauge = colors.accent
            first.dark = dark
            first.activity = 0.55
            let turn = moods[min(moods.count - 1, Int(t / seconds * Double(moods.count)))]
            var second = shown.step(start.addingTimeInterval(t), target: turn.1, frame: window(other), pointer: CGPoint(x: -4000, y: -4000), mood: turn.0)
            second.gauge = turn.2
            second.dark = dark
            second.activity = turn.0 == .asleep || turn.0 == .unconfirmed ? 0.05 : turn.0 == .almost ? 0.85 : 0.5
            let click: Double = t >= 4.45 ? t - 4.45 : 9
            let scene = Canvas { context, _ in
                var left = context
                left.translateBy(x: place.x, y: place.y)
                PetArt.draw(&left, first)
                var right = context
                right.translateBy(x: other.x, y: other.y)
                PetArt.draw(&right, second)
                context.draw(Text(turn.3).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary), at: CGPoint(x: other.x + 48, y: 119))
                context.draw(Text(held ? "carried" : click < 1 ? "touched" : t > 2.2 && t < 8.7 ? "visited" : "by itself")
                    .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary), at: CGPoint(x: home.x + 48, y: 119))
                cursor(&context, at: pointer, click: click, held: held)
            }.frame(width: stage.width, height: stage.height)
                .background(dark ? Color(white: 0.2) : Color(red: 0.86, green: 0.88, blue: 0.9)).environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: scene)
            renderer.scale = 2
            if let image = renderer.cgImage { images.append(image) }
        }
        return images
    }

    // The pointer, and the ring a click leaves.
    private static func cursor(_ context: inout GraphicsContext, at pointer: CGPoint, click: Double, held: Bool = false) {
        if click < 0.35 {
            let ring = 4 + 30 * click
            context.stroke(Path(ellipseIn: CGRect(x: pointer.x - ring, y: pointer.y - ring, width: ring * 2, height: ring * 2)),
                           with: .color(Color.primary.opacity(0.5 * (1 - click / 0.35))), lineWidth: 1.2)
        }
        var arrow = Path()
        arrow.move(to: pointer)
        arrow.addLine(to: CGPoint(x: pointer.x, y: pointer.y + 13))
        arrow.addLine(to: CGPoint(x: pointer.x + 3.4, y: pointer.y + 10))
        arrow.addLine(to: CGPoint(x: pointer.x + 6, y: pointer.y + 15.4))
        arrow.addLine(to: CGPoint(x: pointer.x + 8, y: pointer.y + 14.4))
        arrow.addLine(to: CGPoint(x: pointer.x + 5.5, y: pointer.y + 9.2))
        arrow.addLine(to: CGPoint(x: pointer.x + 9.6, y: pointer.y + 9.2))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(held ? Color(white: 0.25) : .black))
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
    }

    // The pet being teased, with the same momentum as on the desktop: a pointer sweeps past and
    // blows it over, comes back and strokes its head, and then pokes it until it has had enough.
    @MainActor static func teased(dark: Bool, colors: Colors, rate: Double = 30, seconds: Double = 16.6) -> [CGImage] {
        let stage = CGSize(width: 200, height: 128)
        let home = CGPoint(x: 52, y: 12)
        let played = PetPhysics()
        let pokes: [Double] = [8.8, 9.0, 9.2, 9.4, 9.6, 11.6]
        var done = 0
        var images = [CGImage]()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        func ease(_ k: Double) -> Double { let c = min(1, max(0, k)); return c * c * (3 - 2 * c) }
        func glide(_ t: Double, _ a: (Double, CGPoint), _ b: (Double, CGPoint)) -> CGPoint {
            let k = ease((t - a.0) / (b.0 - a.0))
            return CGPoint(x: a.1.x + (b.1.x - a.1.x) * k, y: a.1.y + (b.1.y - a.1.y) * k)
        }
        for frame in 0..<Int(seconds * rate) {
            let t = Double(frame) / rate
            var pointer = CGPoint(x: 260, y: 66)
            if t < 1 {
                pointer = CGPoint(x: -40, y: 60)
            } else if t < 1.18 {
                // The sweep is at an even speed: it is the speed that makes it a wind.
                pointer = CGPoint(x: -40 + 300 * (t - 1) / 0.18, y: 60 + 6 * (t - 1) / 0.18)
            } else if t < 3.5 {
                pointer = CGPoint(x: 260, y: 66)
            } else if t < 4.2 {
                pointer = glide(t, (3.5, CGPoint(x: 260, y: 66)), (4.2, CGPoint(x: 100, y: 44)))
            } else if t < 7 {
                pointer = CGPoint(x: 100 + 13 * sin((t - 4.2) * 4 * .pi), y: 44 + 1.5 * sin((t - 4.2) * 9))
            } else if t < 7.6 {
                pointer = glide(t, (7, CGPoint(x: 100, y: 44)), (7.6, CGPoint(x: 168, y: 96)))
            } else if t < 8.2 {
                pointer = CGPoint(x: 168, y: 96)
            } else if t < 8.6 {
                pointer = glide(t, (8.2, CGPoint(x: 168, y: 96)), (8.6, CGPoint(x: 106, y: 68)))
            } else {
                pointer = CGPoint(x: 106, y: 68)
            }
            while done < pokes.count, t >= pokes[done] {
                played.poke()
                done += 1
            }
            let click: Double = done > 0 ? t - pokes[done - 1] : 9
            let window = CGRect(x: home.x - 40, y: 1000 - home.y - 165, width: 176, height: 165)
            var pose = played.step(start.addingTimeInterval(t), target: 0.62, frame: window, pointer: CGPoint(x: pointer.x, y: 1000 - pointer.y), mood: .training)
            pose.gauge = colors.accent
            pose.dark = dark
            pose.activity = 0.55
            let said: String = t < 1 ? "by itself" : t < 3.5 ? "blown on" : t < 4.2 ? "by itself" : t < 7.4 ? "stroked" : t < 8.8 ? "by itself"
                : t < 9.6 ? "poked, and poked" : t < 15.3 ? "has had enough" : "over it"
            let scene = Canvas { context, _ in
                var pet = context
                pet.translateBy(x: home.x, y: home.y)
                PetArt.draw(&pet, pose)
                context.draw(Text(said).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary), at: CGPoint(x: home.x + 48, y: 119))
                cursor(&context, at: pointer, click: click)
            }.frame(width: stage.width, height: stage.height)
                .background(dark ? Color(white: 0.2) : Color(red: 0.86, green: 0.88, blue: 0.9)).environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: scene)
            renderer.scale = 2
            if let image = renderer.cgImage { images.append(image) }
        }
        return images
    }

    // The fire going through everything it can burn, as the load under a run changes. Each change
    // is the one the desktop shows: a flare, a pale moment, then the new color.
    @MainActor static func fueled(dark: Bool, colors: Colors, rate: Double = 30) -> [CGImage] {
        let stage = CGSize(width: 200, height: 128)
        let home = CGPoint(x: 52, y: 12)
        let turns: [(at: Double, fuel: PetFuel, says: String, activity: Double)] = [
            (0, PetFuel(red: 1), "GPU nearly idle at 4%: it plays", 0.15), (9.6, PetFuel(), "an ordinary load", 0.5),
            (12, PetFuel(blue: 1), "GPU busy at 92%", 0.85), (15, PetFuel(white: 1), "flat out: GPU 99%, memory 95%", 1),
            (20, PetFuel(violet: 1), "memory nearly full at 94%", 0.6), (23, PetFuel(green: 1), "CPU at 88% while the GPU waits", 0.45),
            (26, PetFuel(), "an ordinary load", 0.5)]
        let played = PetPhysics()
        var images = [CGImage]()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var lively = 0.5
        for frame in 0..<Int(28 * rate) {
            let t = Double(frame) / rate
            let turn = turns.last { $0.at <= t } ?? turns[0]
            let window = CGRect(x: home.x - 40, y: 1000 - home.y - 165, width: 176, height: 165)
            var pose = played.step(start.addingTimeInterval(t), target: 0.62, frame: window, pointer: CGPoint(x: -4000, y: -4000), mood: .training, fuel: turn.fuel, idle: turn.activity < 0.2)
            lively += (turn.activity - lively) * min(1, 1.5 / rate)
            pose.gauge = colors.accent
            pose.dark = dark
            pose.activity = lively
            let scene = Canvas { context, _ in
                var pet = context
                pet.translateBy(x: home.x, y: home.y)
                PetArt.draw(&pet, pose)
                context.draw(Text(turn.says).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary), at: CGPoint(x: home.x + 48, y: 119))
            }.frame(width: stage.width, height: stage.height)
                .background(dark ? Color(white: 0.2) : Color(red: 0.86, green: 0.88, blue: 0.9)).environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: scene)
            renderer.scale = 2
            if let image = renderer.cgImage { images.append(image) }
        }
        return images
    }

    @MainActor static func reel(to url: URL, dark: Bool, colors: Colors, teased: Bool = false, fueled: Bool = false) -> Bool {
        let images = fueled ? self.fueled(dark: dark, colors: colors) : teased ? self.teased(dark: dark, colors: colors) : frames(dark: dark, colors: colors)
        guard !images.isEmpty, let file = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, images.count, nil) else { return false }
        CGImageDestinationSetProperties(file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        // A GIF keeps time in hundredths of a second, so thirty frames a second plays a tenth fast.
        let timing = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.03, kCGImagePropertyGIFUnclampedDelayTime: 0.03]] as CFDictionary
        for image in images { CGImageDestinationAddImage(file, image, timing) }
        return CGImageDestinationFinalize(file)
    }
}
