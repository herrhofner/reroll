import SwiftUI

/// Text in the system language. The English text is the key, translations are in lang/.
func tr(_ key: String, _ values: CVarArg...) -> String { String(format: NSLocalizedString(key, comment: ""), arguments: values) }

enum Status {
    case loading, online, working, failed
    var color: NSColor {
        switch self {
        case .loading: .systemGray
        case .online: NSColor(red: 0.07, green: 0.95, blue: 0.55, alpha: 1)
        case .working: NSColor(red: 1, green: 0.29, blue: 0.05, alpha: 1)
        case .failed: NSColor(red: 1, green: 0.93, blue: 0.1, alpha: 1)
        }
    }
}

@MainActor final class Model: ObservableObject {
    @Published var status = Status.loading
    @Published var ip = ""
    @Published var text = tr("Loading")
    @Published var up: Double? // bytes per second
    @Published var down: Double?
    @Published var mac: String? // on the home network
    @Published var v6: String? // public IPv6 of this Mac
    @Published var copied: String?
    @Published var name = tr("Router") // or Fritzbox
    @Published var home = false
    @Published var renewable = true
    @Published var router: String?
    @Published var tip: CGFloat = Bubble.size.width / 2 // x position of the tip, points at the menu bar symbol
}

/// Rounded shape that flows into a tip at the top.
struct BubbleShape: Shape {
    var tip: CGFloat
    func path(in r: CGRect) -> Path {
        let top = r.minY + Bubble.tipHeight
        var p = Path(roundedRect: CGRect(x: r.minX, y: top, width: r.width, height: r.maxY - top), cornerRadius: 22, style: .continuous)
        p.move(to: CGPoint(x: tip - 26, y: top + 1))
        p.addCurve(to: CGPoint(x: tip, y: r.minY), control1: CGPoint(x: tip - 10, y: top + 1), control2: CGPoint(x: tip - 6, y: top - 5))
        p.addCurve(to: CGPoint(x: tip + 26, y: top + 1), control1: CGPoint(x: tip + 6, y: top - 5), control2: CGPoint(x: tip + 10, y: top + 1))
        p.closeSubpath()
        return p
    }
}

struct Bar: View {
    let status: Status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let color = Color(nsColor: status.color)
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.16))
            if status == .working && !reduceMotion {
                // The duration is unknown, so show a moving piece instead of made-up progress.
                TimelineView(.animation) { t in
                    let path = (1 - cos(t.date.timeIntervalSinceReferenceDate * 2.4)) / 2
                    Capsule().fill(color).frame(width: g.size.width * 0.35).offset(x: g.size.width * 0.65 * path)
                }
            } else if status != .loading {
                Capsule().fill(color)
            }
        }
        .frame(height: 5)
    }
}

struct Bubble: View {
    nonisolated static let size = CGSize(width: 288, height: 250), tipHeight: CGFloat = 16, margin: CGFloat = 28
    @ObservedObject var m: Model
    let renew: () -> Void, copy: (String) -> Void, openRouter: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("Current IP"))
                Spacer()
                Button(action: openRouter) {
                    HStack(spacing: 3) { Text(m.name); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                }
                .buttonStyle(Quiet()).disabled(m.router == nil).opacity(m.router == nil ? 0.5 : 1).accessibilityLabel(tr("Open %@ in browser", m.name))
            }
            Button { copy(m.ip) } label: {
                HStack(spacing: 8) {
                    Text(m.ip.isEmpty ? "–" : m.ip).font(.system(size: 26, weight: .medium, design: .monospaced)).kerning(-0.8).lineLimit(1).minimumScaleFactor(0.7)
                    if !m.ip.isEmpty {
                        CopyMark(on: m.copied == m.ip, size: 12)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(m.ip.isEmpty)
            .accessibilityLabel(m.copied == m.ip ? tr("Copied") : tr("Copy IP %@", m.ip))
            .opacity(m.status == .working ? 0.4 : 1)
            .padding(.top, 3)
            Bar(status: m.status).padding(.top, 11)
            Text(m.text).opacity(0.65).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).padding(.top, 9)
            HStack {
                Text("↑ \(mbit(m.up))").accessibilityLabel(tr("Upload %@", mbit(m.up)))
                Spacer()
                Text("↓ \(mbit(m.down))").accessibilityLabel(tr("Download %@", mbit(m.down)))
            }
            .monospacedDigit().padding(.top, 4)
            .opacity(m.status == .working ? 0.4 : 1)
            AddressRow(name: tr("Local IP"), value: m.mac, copied: m.copied, copy: copy).padding(.top, 10)
            AddressRow(name: "IPv6", value: m.v6, copied: m.copied, copy: copy).padding(.top, 3)
            Button(m.renewable ? tr("Reroll IP") : tr("Renewal not possible"), action: renew)
                .buttonStyle(Pill())
                .disabled(m.status == .working || m.ip.isEmpty || !m.home || !m.renewable)
                .padding(.top, 12)
        }
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, Self.tipHeight)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(BubbleShape(tip: m.tip).fill(.black).shadow(color: .black.opacity(0.35), radius: 12, y: 6))
        .padding([.horizontal, .bottom], Self.margin) // room for the shadow
        .environment(\.colorScheme, .dark)
    }
}

struct CopyMark: View {
    let on: Bool, size: CGFloat
    var body: some View {
        Image(systemName: on ? "checkmark" : "square.on.square")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(on ? Color(nsColor: Status.online.color) : .white.opacity(0.55))
            .frame(width: size + 2) // same width for both symbols, else the text jumps
    }
}

struct AddressRow: View {
    let name: String, value: String?, copied: String?, copy: (String) -> Void
    var body: some View {
        Button { if let value { copy(value) } } label: {
            HStack(spacing: 6) {
                Text(name).opacity(0.65)
                Spacer(minLength: 10)
                Text(value ?? tr("none")).font(.system(size: 11.5, design: value == nil ? .default : .monospaced)).truncationMode(.middle)
                if let value { CopyMark(on: copied == value, size: 9) }
            }
            .lineLimit(1).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(value == nil).help(value ?? "")
        .accessibilityLabel(value == nil ? "\(name): " + tr("none") : copied == value ? tr("Copied") : tr("Copy %@ %@", name, value!))
    }
}

func mbit(_ bytesPerSecond: Double?) -> String {
    guard let b = bytesPerSecond else { return "–" }
    return (b * 8 / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbit/s"
}

func connected(since seconds: Int?) -> String {
    guard let seconds else { return tr("Connected") }
    if seconds < 60 { return tr("Connected just now") }
    // Hours up to two days, "1 day" would be too coarse.
    let unit: Duration.UnitsFormatStyle.Unit = seconds < 3600 ? .minutes : seconds < 172_800 ? .hours : .days
    return tr("Connected for %@", Duration.seconds(seconds).formatted(.units(allowed: [unit], width: .abbreviated, fractionalPart: .hide(rounded: .down))))
}

struct Quiet: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Content(c: c) }
    struct Content: View {
        let c: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View { c.label.opacity(hover ? 1 : 0.55).contentShape(Rectangle()).onHover { hover = $0 } }
    }
}

struct Pill: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Content(c: c) }
    struct Content: View {
        let c: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var on
        @State private var hover = false
        var body: some View {
            c.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? .black : .white.opacity(0.4))
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(Capsule().fill(.white.opacity(!on ? 0.14 : c.isPressed ? 0.7 : hover ? 0.86 : 1)))
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// Router for the menu bar, coarse on purpose: housing, one dot, two arcs. Orange while renewing.
func symbol(_ z: Status) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 17), flipped: false) { _ in
        let color = z == .working ? z.color : .black
        color.setStroke()
        color.setFill()
        let housing = NSBezierPath(roundedRect: NSRect(x: 1, y: 1.25, width: 16, height: 6.5), xRadius: 2.25, yRadius: 2.25)
        housing.lineWidth = 1.5
        housing.stroke()
        NSBezierPath(ovalIn: NSRect(x: 12.25, y: 3.5, width: 2, height: 2)).fill()
        for radius in [3.0, 6.25] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 9, y: 8.75), radius: radius, startAngle: 42, endAngle: 138)
            arc.lineWidth = 1.5
            arc.lineCapStyle = .round
            arc.stroke()
        }
        return true
    }
    image.isTemplate = z != .working
    return image
}
