import AppKit
import SwiftUI
import Vision
import QWSCore
import QWSCodex
@testable import QWSApp

private func require(_ condition: Bool, _ message: String) {
    guard condition else { fputs("plan-check: FAIL: \(message)\n", stderr); exit(1) }
}

// Generate anonymous quota readings, not chart points. Sample eight past UTC days at the normal
// ten-minute cadence; rolling five-hour windows reset at different clock hours on successive days.
private func addExampleHistory(to store: ConfigStore, calendar: Calendar, now: Date) throws {
    let start = calendar.startOfDay(for: now).addingTimeInterval(-8 * 86_400)
    var used = 0.0
    for step in 0..<(8 * 24 * 6) {
        let time = start.addingTimeInterval(Double(step * 600))
        let hour = (Double(step % 144) - 0.5) / 6 // midpoint of the preceding ten minutes
        func peak(_ center: Double, _ width: Double) -> Double { exp(-0.5 * pow((hour - center) / width, 2)) }
        let rate = 0.004 + 0.14 * peak(10.25, 1.3) + 0.18 * peak(15.5, 1.5) + 0.10 * peak(20.75, 1.25)
        used = step.isMultiple(of: 30) ? 0.1 : used + rate * 100 / 6
        let window = WindowReading(usedPercent: used, windowMinutes: 300, resetsAt: time.addingTimeInterval(Double((30 - step % 30) * 600)))
        let reading = QuotaReading(readAt: time, short: window, weekly: nil)
        try store.appendHistory(HistorySample(reading: reading, strategy: nil, paused: true))
    }
    // Use the same aggregation and segment rules as PlanView. No join across a reset or missing reading.
    let history = store.loadHistory()
    for (days, expectedDays) in [(7, 6), (28, 8)] {
        let p = UsageSeries.intensity(history, days: days, now: now, calendar: calendar)
        require(p.daysWithData == expectedDays && p.runs(for: .intensity).map(\.count) == [48] &&
                p.slots.allSatisfy { $0.observed > 0.8 && !$0.hadLimitedReading }, "\(days)-day mean must cover all 48 half-hours in one run")
        func rate(_ hour: Int) -> Double { p.slots[hour * 2].windowsPerHour }
        require(rate(10) > rate(12) && rate(15) > rate(10) && rate(20) > rate(18) && rate(3) < rate(12), "expected morning, afternoon and evening peaks with quieter breaks")
        print("PASS: \(days)-day mean: \(p.daysWithData) observed days, one run (00:00–24:00, 48 slots), peak \(String(format: "%.3f", p.peak)) windows/h")
    }
}

@main @MainActor private enum PlanCheck {
    static func main() throws {
        let fm = FileManager.default, env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let work = root.appendingPathComponent(".build/ui-qa").standardizedFileURL
        guard CommandLine.arguments.count == 2 else { require(false, "use plan.sh"); return }
        let run = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        let home = run.appendingPathComponent("smoo"), codex = run.appendingPathComponent("codex")
        let fake = root.appendingPathComponent("tools/fake-codex/codex").path
        require(run.deletingLastPathComponent().path == work.path && run.lastPathComponent.hasPrefix("run.") &&
                env["QWS_HOME"] == home.path && env["CODEX_HOME"] == codex.path && env["QWS_REQUIRE_FAKE"] == "1" &&
                env["QWS_CODEX"] == fake && CodexRuntimeLocator.candidates(configured: nil).map(\.path) == [fake], "expected isolated run and bundled fake only")
        require(try fm.contentsOfDirectory(atPath: home.path).isEmpty && fm.contentsOfDirectory(atPath: codex.path).isEmpty, "fixture directories must be empty")
        let store = ConfigStore(directory: home)
        let config = try store.update(by: "fixture") { config in
            var plan = RefreshProfile.standardDay(name: "Example day")
            require(plan.continueAt.isEmpty, "the public template must not authorize continuation")
            plan.continueAt = [LocalTime(20)] // Explicit opt-in on the demo copy only.
            config.upsertProfile(plan, activate: true)
            config.plan.timeZoneIdentifier = "UTC"
        }
        try addExampleHistory(to: store, calendar: config.plan.calendar(), now: Date())
        require(!config.automation.openingAccepted && !config.automation.autoContinue, "automation must be off")
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .aqua)
        let model = AppModel(store: store) // Cached model only. Never call start() or refresh().
        let view = PlanView().environmentObject(model).frame(width: 680).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = MainNSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 615), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        // OCR only our own view's bitmap. Its normalized coordinates, like the window's, start at the bottom left.
        func render() -> NSBitmapImageRep {
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        func locate(_ text: String, exact: Bool = true) throws -> CGPoint {
            let end = Date().addingTimeInterval(15)
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false; request.recognitionLanguages = ["en-US"]
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.10))
                try VNImageRequestHandler(cgImage: render().cgImage!, options: [:]).perform([request])
                if let box = request.results?.first(where: { observation in
                    guard let string = observation.topCandidates(1).first?.string else { return false }
                    return exact ? string == text : string.contains(text)
                })?.boundingBox {
                    return CGPoint(x: box.midX * host.bounds.width, y: box.midY * host.bounds.height)
                }
            } while Date() < end
            fputs("plan-check: could not find \(text); visible text: \(request.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])\n", stderr)
            exit(1)
        }
        func click(_ point: CGPoint) {
            // Only enqueue events in *this process* and only deliver them to the fixture window.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                NSApp.postEvent(event, atStart: false)
            }
            while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                if event.windowNumber == window.windowNumber { window.sendEvent(event) }
            }
        }
        _ = try locate("8 days with readings", exact: false) // Default: four-week chart.
        let use = try locate("Use")
        // Normalize the display-dependent bitmap to standard sRGB. The preview doesn't need a monitor profile.
        guard let image = render().cgImage,
              let rgb = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            require(false, "could not allocate preview bitmap"); return
        }
        rgb.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let pixels = rgb.makeImage(), let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            require(false, "could not encode PNG"); return
        }
        click(try locate("1 wk"))
        _ = try locate("6 days with readings", exact: false)
        click(try locate("4 wk"))
        _ = try locate("8 days with readings", exact: false)
        let before = try store.load().activeProfile!
        require(before.openingTimes == [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)] &&
                before.continueAt == [LocalTime(20)], "only the 20:00 opening should be marked")
        click(use)
        let undo = try locate("Undo")
        let adopted = try store.load().activeProfile!
        require(adopted.recommendationSource == .workTime && adopted.openingTimes != before.openingTimes && adopted.workBlocks == before.workBlocks &&
                !adopted.openingTimes.contains(LocalTime(20)) && adopted.continueAt.isEmpty, "applying a recommendation must drop the retired 20:00 mark")
        click(undo)
        _ = try locate("Use")
        require(try store.load().activeProfile == before, "Undo must restore the four openings, work hours and explicit 20:00 continuation")
        click(try locate("20:00", exact: false))
        _ = try locate("Open + continue", exact: false)
        func openingPicker(in view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl, picker.segmentCount == 2, picker.label(forSegment: 1) == "Open + continue" { return picker }
            return view.subviews.lazy.compactMap { openingPicker(in: $0) }.first
        }
        require(openingPicker(in: host)?.selectedSegment == 1, "20:00 must still show Open + continue in the native editor")
        require(try store.load().automation == config.automation && model.snapshot?.source == "none" &&
                fm.contentsOfDirectory(atPath: codex.path).isEmpty && ["fake.log", "fake.json"].allSatisfy { !fm.fileExists(atPath: run.appendingPathComponent($0).path) }, "offline boundary changed")
        let destination = run.appendingPathComponent("Plan-preview.png")
        try png.write(to: destination)
        print("PASS: native recommendation/undo restored the marked opening on disk and in PlanView; provider untouched.\nPreview: \(destination.path)")
    }
}
