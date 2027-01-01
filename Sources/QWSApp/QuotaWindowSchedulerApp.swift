import AppKit
import QWSCodex
import QWSCore
import SwiftUI

@main
enum Entry {
    static func main() {
        // Headless check used in development: print what the menu would show, then exit.
        if CommandLine.arguments.contains("--self-test") {
            selfTest()
            return
        }
        #if DEBUG
        // Development: render the menu-bar panel to a PNG (it cannot be screenshotted without clicking).
        if let i = CommandLine.arguments.firstIndex(of: "--render-panel"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { renderPanel(to: CommandLine.arguments[i + 1]) }
            return
        }
        #endif
        QuotaWindowSchedulerApp.main()
    }

    #if DEBUG
    @MainActor static func renderPanel(to path: String) {
        let view = MenuPanel().environmentObject(AppModel.shared).background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("render failed"); exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("rendered \(path)")
    }
    #endif

    static func selfTest() {
        do {
            let s = try StatusService.snapshot(store: ConfigStore(), live: !CommandLine.arguments.contains("--offline"),
                                               clientVersion: AppModel.version)
            let cal = s.config.plan.calendar()
            print("5hSmoo \(AppModel.version)")
            if let path = AppModel.cliPath { print("CLI: \(path)") }
            print("5 小时窗：\(UIText.window(s.window, cal))")
            print("策略：\(UIText.strategyName(s.config.strategy))\(s.config.paused ? " · 已暂停" : "")")
            print("下一步：\(s.action.reason.message)")
            print("今天专注段：\(s.today.count) 段；预计刷新 \(s.forecast.filter { $0.kind == .refresh }.count) 次")
            let stats = StatsCalculator.compute(samples: ConfigStore().loadHistory(), plan: s.config.plan, now: Date())
            print(stats.summaryText(calendar: cal))
            if let e = s.readError { print("读取错误：\(e)") }
        } catch {
            print("self-test 失败：\(error)")
            exit(1)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only: no Dock icon even when launched as a bare executable.
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        // Development: `--dark` / `--light` forces the appearance for screenshot checks.
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        #endif
        let model = AppModel.shared
        model.start()
        // First run (nothing configured yet): show the one-minute setup right away.
        if model.needsOnboarding || CommandLine.arguments.contains("--open-main") {
            MainWindowController.shared.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // closing the main window keeps the app running; Quit stops it.
    }
}

/// The main window is owned by AppKit so it can be opened from anywhere (launch, menu panel) deterministically.
/// A click anywhere outside the text field being edited ends the edit (SwiftUI only does this for clicks that land
/// on another focusable control, so clicking a card, a label or empty space left the field active).
/// Timeline selection is separate from text focus and must not consume clicks intended for another control.
final class MainNSWindow: NSWindow {
    weak var timelineSelection: TimelineSelectionBoundary?
    private var dismissAfterClick: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            dismissAfterClick = timelineSelection?.dismissal(for: event.locationInWindow)
        }
        if event.type == .leftMouseDown, let editor = firstResponder as? NSTextView, editor.isFieldEditor,
           let field = editor.delegate as? NSView {
            let hit = contentView?.superview?.hitTest(event.locationInWindow)
            if hit.map({ !($0 === field || $0.isDescendant(of: field)) }) ?? true { makeFirstResponder(nil) }
        }
        super.sendEvent(event)
        // A native control can track and consume mouse-up within sendEvent(mouseDown).
        // Otherwise wait for mouse-up so collapsing the footer cannot move a button out from under the click.
        if event.type == .leftMouseUp || (event.type == .leftMouseDown && currentEvent?.type == .leftMouseUp) {
            let dismiss = dismissAfterClick
            dismissAfterClick = nil
            dismiss?()
        }
    }

    override func resignKey() {
        super.resignKey()
        dismissAfterClick = nil
        timelineSelection?.dismiss()
    }
}

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()
    private var window: NSWindow?

    /// A menu-bar app has no Dock icon; while the main window is open it shows one (and appears in ⌘-Tab), and hides it
    /// again when the window closes.
    func windowWillClose(_ notification: Notification) {
        AppModel.shared.cancelPlanCreation()
        NSApp.setActivationPolicy(.accessory)
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: MainWindow().environmentObject(AppModel.shared))
            // The window keeps one size: content scrolls instead of resizing the window per tab (review 12-26 v2).
            host.sizingOptions = []
            let w = MainNSWindow(contentViewController: host)
            w.title = Brand.name
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            let visible = NSScreen.main?.visibleFrame.size ?? MainWindow.preferredSize
            let size = CGSize(width: min(MainWindow.preferredSize.width, visible.width - 40),
                              height: min(MainWindow.preferredSize.height, visible.height - 40))
            w.setContentSize(size)
            w.contentMinSize = CGSize(width: min(640, size.width), height: min(480, size.height))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Title follows the language; size and position stay as they are.
    func languageChanged() {
        window?.title = Brand.name
    }
}

struct QuotaWindowSchedulerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environmentObject(model)
        } label: {
            Image(nsImage: MenuBarIcon.image(model.menuIconState))
        }
        .menuBarExtraStyle(.window)
    }
}
