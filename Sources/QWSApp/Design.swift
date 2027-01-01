import AppKit
import SwiftUI

/// One visual language for every page: blue = your work time, orange = the 5-hour window (open → refresh).
/// Fixed hues (not the system accent colour) and text colours chosen for ≥ 4.5 : 1 contrast on their fills
/// (review 12-26 measured 1.7–2.4 : 1 for the previous light-on-light labels).
enum Palette {
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    // Work time (blue).
    static let workFill = dynamic(light: 0xDBEAFE, dark: 0x1E3A5F)
    static let workStroke = dynamic(light: 0x3B82F6, dark: 0x60A5FA)
    static let workText = dynamic(light: 0x1E40AF, dark: 0xBFDBFE)
    static let work = workStroke
    // 5-hour windows and refreshes (orange).
    static let windowFill = dynamic(light: 0xFFEDD5, dark: 0x4A2A12)
    static let windowStroke = dynamic(light: 0xFB923C, dark: 0xFB923C)
    static let windowText = dynamic(light: 0x9A3412, dark: 0xFDBA74)
    /// Solid fill behind white text (white on it ≈ 5.2 : 1).
    static let refreshSolid = Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)
    static let refresh = windowStroke
    /// "Continue after this window" (12-27): its own colour, distinct from refresh red.
    static let continueMark = dynamic(light: 0x7C3AED, dark: 0xA78BFA)
    static let continueBadgeFill = dynamic(light: 0xEADDFB, dark: 0xC8B5E8)
    static let continueBadgeText = dynamic(light: 0x512C7A, dark: 0x382054)
    /// Use intensity bars (statistics, plan habit chart).
    static let intensity = dynamic(light: 0x0D9488, dark: 0x2DD4BF)
    static let good = dynamic(light: 0x15803D, dark: 0x4ADE80)
    static let warn = dynamic(light: 0xB45309, dark: 0xFBBF24)
    static let track = Color.secondary.opacity(0.08)
    static let grid = Color.secondary.opacity(0.12)
}

/// White rounded panel on the grey window background.
struct Card<Content: View>: View {
    var title: String?
    var trailing: AnyView?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || trailing != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
                    Spacer()
                    trailing
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5))
    }
}

/// Small rounded label, e.g. "自动开窗已开启".
struct Pill: View {
    var text: String
    var color: Color
    var systemImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 9, weight: .bold)) }
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

/// A switch row: title + one-line explanation on the left, switch on the right.
struct SwitchRow: View {
    var title: String
    /// Optional one-line note; only where the title alone could mislead (e.g. it spends quota).
    var detail: String? = nil
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(disabled)
        }
    }
}

/// Left-aligned legend chip.
struct LegendItem: View {
    enum Shape { case bar, dot, line }
    var color: Color
    var text: String
    var shape: Shape = .bar

    var body: some View {
        HStack(spacing: 4) {
            switch shape {
            case .bar: RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 7)
            case .dot: Circle().strokeBorder(color, lineWidth: 1.5).background(Circle().fill(Color.white)).frame(width: 8, height: 8)
            case .line: Rectangle().fill(color).frame(width: 2, height: 10)
            }
            Text(text)
        }
    }
}


/// A filled accent button that keeps its colour when the window is inactive (the system prominent style turned
/// white-on-white in an inactive sheet, so the button looked gone).
struct SolidButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).frame(height: 28)
            .background(Capsule().fill(Color(red: 0.05, green: 0.36, blue: 0.80)))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(Capsule())
    }
}
