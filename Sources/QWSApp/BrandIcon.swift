import AppKit
import QWSCore
import SwiftUI

/// 5hSmoo brand (launch scope 12-26 §5).
enum Brand {
    static let name = "5hSmoo"
    static var subtitle: String { tr("Codex 五小时额度助手", "5-hour quota planner for Codex") }
}

/// The monochrome menu-bar mark (Resources/Brand/MenuBar.svg): two opposed, slanted bars. Drawn as a vector template
/// image, so it follows light/dark menu bars and stays crisp at 16–18 pt. States differ by shape, not colour:
/// running = solid, idle = solid with the lower bar hollow, paused = hollow with a slash, attention = solid + dot.
enum MenuBarIcon {
    enum State { case running, idle, paused, attention }

    /// The SVG path `M4 3H18L14 8Q13 9 11 9H4C0 9 0 3 4 3Z` and its mirror, in a 20×20 box (y down).
    static func upper() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(4, 3)); p.line(to: pt(18, 3)); p.line(to: pt(14, 8))
        p.curve(to: pt(11, 9), controlPoint1: pt(13.33, 8.67), controlPoint2: pt(12.33, 9))
        p.line(to: pt(4, 9))
        p.curve(to: pt(4, 3), controlPoint1: pt(0, 9), controlPoint2: pt(0, 3))
        p.close()
        return p
    }

    static func lower() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(16, 17)); p.line(to: pt(2, 17)); p.line(to: pt(6, 12))
        p.curve(to: pt(9, 11), controlPoint1: pt(6.67, 11.33), controlPoint2: pt(7.67, 11))
        p.line(to: pt(16, 11))
        p.curve(to: pt(16, 17), controlPoint1: pt(20, 11), controlPoint2: pt(20, 17))
        p.close()
        return p
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: 20 - y) }

    static func image(_ state: State, points: CGFloat = 18) -> NSImage {
        let img = NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
            let scale = rect.width / 20
            let t = AffineTransform(scaleByX: scale, byY: scale)
            let up = upper(); up.transform(using: t)
            let low = lower(); low.transform(using: t)
            NSColor.black.setFill()
            NSColor.black.setStroke()
            switch state {
            case .running, .attention:
                up.fill(); low.fill()
            case .idle:
                up.fill()
                low.lineWidth = 1.3 * scale; low.stroke()
            case .paused:
                up.lineWidth = 1.3 * scale; up.stroke()
                low.lineWidth = 1.3 * scale; low.stroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 3 * scale, y: 2 * scale)); slash.line(to: NSPoint(x: 17 * scale, y: 18 * scale))
                slash.lineWidth = 1.6 * scale; slash.lineCapStyle = .round; slash.stroke()
            }
            if state == .attention {
                // Cut-out dot at the top right, readable without colour.
                let r = 3.2 * scale
                let dot = NSBezierPath(ovalIn: NSRect(x: rect.width - 2 * r, y: rect.height - 2 * r, width: 2 * r, height: 2 * r))
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.bounds.insetBy(dx: -1.2 * scale, dy: -1.2 * scale)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                dot.fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// The colour app icon (瓷白斜切) drawn natively, for the about line, onboarding header and README screenshots.
struct AppIconView: View {
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let icon = NSApp?.applicationIconImage, Bundle.main.bundleURL.pathExtension == "app" {
                Image(nsImage: icon).resizable()
            } else {
                Canvas { ctx, s in
                    let k = s.width / 100
                    let base = Path(roundedRect: CGRect(x: 1 * k, y: 1 * k, width: 98 * k, height: 98 * k), cornerRadius: 23 * k)
                    ctx.fill(base, with: .linearGradient(Gradient(colors: [.white, Color(red: 0.91, green: 0.92, blue: 0.95)]),
                                                         startPoint: CGPoint(x: 24 * k, y: 0), endPoint: CGPoint(x: 78 * k, y: 100 * k)))
                    var up = Path()
                    up.move(to: CGPoint(x: 29 * k, y: 22 * k)); up.addLine(to: CGPoint(x: 81.5 * k, y: 22 * k))
                    up.addLine(to: CGPoint(x: 66.8 * k, y: 41.1 * k))
                    up.addQuadCurve(to: CGPoint(x: 56.5 * k, y: 46 * k), control: CGPoint(x: 62 * k, y: 46 * k))
                    up.addLine(to: CGPoint(x: 29 * k, y: 46 * k))
                    up.addArc(center: CGPoint(x: 29 * k, y: 34 * k), radius: 12 * k, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
                    ctx.fill(up, with: .linearGradient(Gradient(colors: [Color(red: 0.27, green: 0.62, blue: 1), Color(red: 0.13, green: 0.28, blue: 0.86)]),
                                                       startPoint: CGPoint(x: 20 * k, y: 25 * k), endPoint: CGPoint(x: 85 * k, y: 40 * k)))
                    var low = Path()
                    low.move(to: CGPoint(x: 71 * k, y: 78 * k)); low.addLine(to: CGPoint(x: 18.5 * k, y: 78 * k))
                    low.addLine(to: CGPoint(x: 33.2 * k, y: 58.9 * k))
                    low.addQuadCurve(to: CGPoint(x: 43.5 * k, y: 54 * k), control: CGPoint(x: 38 * k, y: 54 * k))
                    low.addLine(to: CGPoint(x: 71 * k, y: 54 * k))
                    low.addArc(center: CGPoint(x: 71 * k, y: 66 * k), radius: 12 * k, startAngle: .degrees(270), endAngle: .degrees(90), clockwise: false)
                    ctx.fill(low, with: .linearGradient(Gradient(colors: [Color(red: 0.96, green: 0.35, blue: 0.13), Color(red: 1, green: 0.67, blue: 0.25)]),
                                                        startPoint: CGPoint(x: 15 * k, y: 75 * k), endPoint: CGPoint(x: 80 * k, y: 58 * k)))
                }
            }
        }
        .frame(width: size, height: size)
    }
}
