import AppKit
import SwiftUI
import WidgetCore

// The desktop pet: a small flame that lives on a chip. Its body is the fire itself, so what it has
// to say is said by the whole shape. It grows as the run gets on, burns pale when contact is lost
// and sinks to an ember when nothing runs. The strip on the chip is the run's progress in the run's
// state color. What it reports is the same estimate as everywhere else, and it never cheers for an
// ending nothing confirmed. How it is drawn and how it moves is in PetArt.swift.
// What the fire burns right now, for the pet on the desktop and its mark inside the app. It is
// told about the machine under the nearest run at every sample, and `FlameChooser` keeps the
// color from changing back and forth.
@MainActor final class PetFire: ObservableObject {
    static let shared = PetFire()
    @Published private(set) var fuel = FlameFuel.amber
    @Published private(set) var reason: String?
    // Little to do, which is when it plays. It is read at each drawing and announces nothing.
    private(set) var light = false
    private var chooser = FlameChooser()
    private var machine: String?

    func read(_ load: Workload, machine: String, now: Date = Date()) {
        if self.machine != machine {
            if self.machine != nil { chooser.retarget() }
            self.machine = machine
        }
        let next = chooser.update(load, at: now), why = next.reason(chooser.load)
        light = chooser.light
        if next != fuel { fuel = next }
        if why != reason { reason = why }
    }

    // Only a run that is being followed has a load to show. An ending, a failure and an ember keep
    // their own fire, and a run out of contact keeps the color it last had under the pale.
    static func burning(_ fuel: FlameFuel, _ mood: PetMood) -> PetFuel {
        guard mood == .training || mood == .almost || mood == .late || mood == .unconfirmed else { return PetFuel() }
        switch fuel {
        case .amber: return PetFuel()
        case .red: return PetFuel(red: 1)
        case .blue: return PetFuel(blue: 1)
        case .white: return PetFuel(white: 1)
        case .green: return PetFuel(green: 1)
        case .violet: return PetFuel(violet: 1)
        }
    }
}

struct PetView: View {
    let rows: [RunForecasts.Row]
    let finale: RunForecasts.Finale?
    let last: (text: String, at: Date)?
    let activity: Double?
    let colors: [String]
    let fields: [RunField]
    let frame: () -> CGRect
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @ObservedObject private var fire = PetFire.shared
    @State private var physics = PetPhysics()
    @State private var index = 0
    @State private var spoken: Date?
    @State private var brisk = false
    private var reduced: Bool { systemReduced || checkReducedMotion }
    static let width = 176.0

    static func mood(_ rows: [RunForecasts.Row], _ finale: RunForecasts.Finale?, now: Date) -> PetMood {
        // An exit with an unknown result is an ending, not a success. Only a reported completion cheers.
        if let finale { return finale.outcome == .completed ? .cheering : finale.outcome == .failed ? .sorry : .training }
        guard let row = rows.first else { return .asleep }
        switch row.tone(now) {
        case .unconfirmed: return .unconfirmed
        case .late: return .late
        case .waiting: return .training
        case .live:
            let left = row.forecast?.finish.map { $0.timeIntervalSince(now) } ?? .infinity
            return (row.forecast?.fraction ?? 0) >= 0.9 || left <= 600 ? .almost : .training
        }
    }
    // The run's progress. Between readings it moves at the estimated pace, for ten minutes at most,
    // and it is full only for a completion that was reported.
    static func level(_ rows: [RunForecasts.Row], _ finale: RunForecasts.Finale?, now: Date) -> Double {
        if let finale { return finale.outcome == .completed ? 1 : 0 }
        guard let row = rows.first, let forecast = row.forecast else { return 0 }
        guard row.alive, let finish = forecast.finish, finish > forecast.observed else { return min(1, forecast.fraction) }
        let since = min(600, max(0, now.timeIntervalSince(forecast.observed)))
        return min(0.99, forecast.fraction + (1 - forecast.fraction) * since / finish.timeIntervalSince(forecast.observed))
    }
    static func color(_ mood: PetMood, _ rows: [RunForecasts.Row], _ palette: BenchPalette, now: Date, dark: Bool) -> Color {
        switch mood {
        case .cheering: return BenchPalette.ink("1F9D74", dark: dark)
        case .sorry: return BenchPalette.ink("C33F43", dark: dark)
        case .asleep: return Color(red: 0.62, green: 0.66, blue: 0.74)
        default: return rows.first?.tone(now).color(palette) ?? palette.accent
        }
    }

    private func tap() {
        physics.poke()
        brisk = true
        if finale != nil { dismiss(); spoken = nil; return }
        if let spoken, Date().timeIntervalSince(spoken) < 6, rows.count > 1 { index = (index + 1) % rows.count }
        let stamp = Date()
        withAnimation(reduced ? nil : .benchNavigation) { spoken = stamp }
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if spoken == stamp { withAnimation(reduced ? nil : .benchNavigation) { spoken = nil } }
        }
    }
    // What it says when touched, or on its own when a run has just ended.
    private func speech(_ now: Date) -> (title: String, text: String)? {
        if let finale { return (finale.name, finale.label) }
        guard spoken != nil else { return nil }
        guard !rows.isEmpty else {
            return ("Nothing is running", last.map { $0.text + " · " + Forecast.span(now.timeIntervalSince($0.at)) + " ago" } ?? "Tracked runs show up here.")
        }
        let row = rows[min(index, rows.count - 1)]
        return (row.run.name, row.forecast?.line(now: now, alive: row.alive, fields: fields) ?? "no estimate yet")
    }
    // The one thing to read without touching it.
    private func caption(_ now: Date) -> String? {
        if let finale { return finale.outcome == .completed ? "done" : finale.outcome == .unknown ? "exited" : "stopped" }
        guard let row = rows.first else { return nil }
        guard let forecast = row.forecast else { return "no estimate" }
        return forecast.brief(now: now, alive: row.alive)
    }

    var body: some View {
        let now = Date(), dark = scheme == .dark
        let palette = BenchPalette(colors, dark: dark)
        let mood = Self.mood(rows, finale, now: now)
        let tint = Self.color(mood, rows, palette, now: now, dark: dark)
        let said = speech(now), brief = caption(now)
        let burning: PetFuel = PetFire.burning(fire.fuel, mood)
        let why: String = burning == PetFuel() ? "" : fire.reason.map { ", " + $0 } ?? ""
        let heard: String = (brief ?? "asleep") + why
        VStack(spacing: 1) {
            // A calm fire is drawn once for each of its drawings, and an ember less often still. It
            // goes to every frame only while something else is moving.
            TimelineView(.animation(minimumInterval: brisk ? 1.0 / 30 : mood == .asleep ? 1.0 / 8 : 1 / PetArt.drawings, paused: reduced)) { timeline in
                Canvas { context, _ in
                    let level = Self.level(rows, finale, now: timeline.date)
                    var pose = physics.step(timeline.date, target: level, frame: frame(), pointer: NSEvent.mouseLocation, mood: mood, fuel: burning, idle: fire.light)
                    if pose.busy != brisk {
                        let busy = pose.busy
                        DispatchQueue.main.async { brisk = busy }
                    }
                    if reduced {
                        pose = PetPose(mood: mood, form: PetForm.of(mood, level: level), level: level, still: true)
                        pose.fuel = burning
                    }
                    pose.gauge = tint
                    pose.dark = dark
                    pose.activity = mood == .asleep || mood == .unconfirmed ? 0.05 : mood == .almost ? max(0.7, activity ?? 0.5) : activity ?? 0.35
                    PetArt.draw(&context, pose)
                }
            }.frame(width: PetArt.size.width, height: PetArt.size.height)
                .background(WidgetTarget(action: tap)).contentShape(Rectangle())
                .accessibilityElement().accessibilityLabel("Simmer pet").accessibilityValue(heard)
                .accessibilityAddTraits(.isButton)
            // The caption under it opens into the details in place, so nothing jumps.
            ZStack(alignment: .top) {
                if said != nil || brief != nil {
                    VStack(alignment: .center, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle().fill(tint).frame(width: 6, height: 6)
                            Text(said?.title ?? brief ?? "").rolling(brief ?? "").font(.system(size: 11, weight: .semibold, design: .rounded))
                                .monospacedDigit().lineLimit(1).truncationMode(.middle)
                        }
                        if let said {
                            Text(said.text).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                        }
                    }.padding(.horizontal, 10).padding(.vertical, said == nil ? 4 : 7).frame(maxWidth: Self.width - 8)
                        .fixedSize(horizontal: said == nil, vertical: true)
                        .background(dark ? Color(white: 0.16).opacity(0.95) : Color.white.opacity(0.95), in: RoundedRectangle(cornerRadius: said == nil ? 11 : 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: said == nil ? 11 : 12, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                }
            }.frame(width: Self.width, height: 64, alignment: .top)
        }.frame(width: Self.width)
    }

    // The pet on paper for the interface check, in this app's own colors.
    @MainActor static func paper(dark: Bool) -> PetSheet.Colors {
        PetSheet.Colors(accent: BenchPalette(Config().palette, dark: dark).accent,
                        done: BenchPalette.ink("1F9D74", dark: dark), failed: BenchPalette.ink("C33F43", dark: dark))
    }
    @MainActor static func sheet(dark: Bool) -> some View { PetSheet.view(dark: dark, colors: paper(dark: dark)) }
}


// The pet as a small mark inside the app: its fire and its face without the chip, in the mood of
// the runs it is shown beside. It is one calm drawing and not a film, so it costs nothing while a
// window stays open.
struct PetMark: View {
    let mood: PetMood
    var level = 0.7
    var height = 34.0
    var fuel = PetFuel()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let scale = height / 60
        // The light it throws reaches past the mark itself. The drawing is given room for it and
        // then laid over its neighbors, or the light would end at a straight edge.
        let room = 16.0
        Canvas { context, _ in
            var pose = PetPose(mood: mood, form: PetForm.of(mood, level: level), level: level)
            pose.still = true
            pose.bare = true
            pose.fuel = fuel
            pose.dark = scheme == .dark
            context.translateBy(x: room, y: room)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -24, y: -26)
            PetArt.draw(&context, pose)
        }.frame(width: 48 * scale + room * 2, height: height + room * 2).padding(-room)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
