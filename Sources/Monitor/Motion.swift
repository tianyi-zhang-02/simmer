import SwiftUI
import AppKit

let checkReducedMotion = CommandLine.arguments.contains("--check-reduced")
// Opens the first run's details on Overview, so a check can capture them.
let checkDetails = CommandLine.arguments.contains("--check-details")

extension Animation {
    static var benchNavigation: Animation { .spring(response:0.29,dampingFraction:0.91) }
    // For a quantity settling on its value: it carries a little past and comes back.
    static var benchSettle: Animation { .spring(response:0.52,dampingFraction:0.8) }
}

// A quantity drawn as a length or an arc has some inertia: it starts from nothing when its page
// comes up and settles on its value, and settles again when the value moves. A change too small to
// see is taken at once, so a reading that twitches at every sample does not keep the window drawing.
struct Settled<Content: View>: View {
    let value: Double
    var least = 0.012
    @ViewBuilder let content: (Double) -> Content
    @State private var shown = 0.0
    @State private var began = false
    @Environment(\.accessibilityReduceMotion) private var systemReduced

    var body: some View {
        let reduced = systemReduced || checkReducedMotion
        content(reduced ? value : shown).task(id: value) {
            guard !reduced else { return }
            if began && abs(value - shown) < least { shown = value; return }
            let first = !began
            began = true
            withAnimation(first ? .benchSettle.delay(0.12) : .benchSettle) { shown = value }
        }
    }
}

// Only explicit navigation changes replay the entrance, never a sampling tick.
private struct Entrance<Key: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private var reduced: Bool { systemReduced || checkReducedMotion }
    @State private var ready = false
    let key: Key
    let delay: Double
    let wipe: Bool

    func body(content: Content) -> some View {
        content
            .opacity(ready || reduced ? 1 : 0)
            .offset(y: ready || reduced || wipe ? 0 : 10)
            .mask(alignment: .leading) {
                Rectangle().padding(.vertical, -12).scaleEffect(x: ready || reduced || !wipe ? 1 : 0, anchor: .leading)
            }
            .task(id: key) {
                guard !reduced else { ready = true; return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { ready = false }
                do { try await Task.sleep(nanoseconds: UInt64((delay + 0.016) * 1e9)) }
                catch { return }
                withAnimation(.timingCurve(0.2, 0.75, 0.22, 1, duration: wipe ? 0.42 : 0.29)) {
                    ready = true
                }
            }
    }
}

// For a value that changes now and then, such as the pet's caption. Rolling the digits redraws the
// whole window for most of a second, so a reading that changes at every sample must not use it.
private struct RollingValue: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private var reduced: Bool { systemReduced || checkReducedMotion }
    let value: String
    func body(content: Content) -> some View {
        if #available(macOS 14, *), !reduced {
            content.contentTransition(.numericText())
                .animation(.easeOut(duration: 0.30), value: value)
        } else {
            content
        }
    }
}

extension View {
    func enter<Key: Equatable>(_ key: Key, after delay: Double = 0, wipe: Bool = false) -> some View {
        modifier(Entrance(key: key, delay: delay, wipe: wipe))
    }
    func rolling(_ value: String) -> some View { modifier(RollingValue(value: value)) }
}

// Bridge two independent windows without relaying out the live table each frame.
extension Delegate {
    func presentDashboard(_ panel: NSWindow) {
        guard !checkReducedMotion, !panel.isVisible, !panel.isMiniaturized, window.isVisible,
              window.screen == panel.screen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let host, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let source = window.frame
        let target = panel.frame
        let region = source.union(target).insetBy(dx: -16, dy: -16)
        let bridge = NSPanel(contentRect: region, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        bridge.backgroundColor = .clear
        bridge.isOpaque = false
        bridge.hasShadow = false
        bridge.ignoresMouseEvents = true
        bridge.level = .normal
        bridge.animationBehavior = .none
        let canvas = NSView(frame: CGRect(origin: .zero, size: region.size))
        canvas.wantsLayer = true
        bridge.contentView = canvas
        let shell = CALayer()
        shell.frame = source.offsetBy(dx: -region.minX, dy: -region.minY)
        shell.cornerCurve = .continuous
        shell.cornerRadius = 28 * source.width / 310
        shell.backgroundColor = NSColor.windowBackgroundColor.cgColor
        shell.masksToBounds = true
        let face = CALayer()
        face.frame = shell.bounds
        face.contents = bitmap.cgImage
        shell.addSublayer(face)
        canvas.layer?.addSublayer(shell)
        bridge.orderFrontRegardless()
        bridge.displayIfNeeded()
        CATransaction.flush()
        panel.animationBehavior = .none
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.order(.above, relativeTo: bridge.windowNumber)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.34)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.24, 0.78, 0.22, 1))
        shell.frame = target.offsetBy(dx: -region.minX, dy: -region.minY)
        shell.cornerRadius = 18
        face.position = CGPoint(x: target.width / 2, y: target.height / 2)
        face.opacity = 0
        CATransaction.commit()
        if CommandLine.arguments.contains("--check") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                print("Transition widths:", source.width, shell.presentation()?.bounds.width ?? 0, target.width)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                bridge.animator().alphaValue = 0
            } completionHandler: {
                bridge.orderOut(nil)
                panel.alphaValue = 1
                panel.animationBehavior = .default
            }
        }
    }
}
