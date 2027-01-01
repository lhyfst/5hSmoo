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
        let work = URL(fileURLWithPath: env["QWS_UI_WORK"] ?? root.appendingPathComponent(".build/ui-qa").path, isDirectory: true).standardizedFileURL
        require(work.resolvingSymlinksInPath().path.hasPrefix(root.appendingPathComponent(".build").resolvingSymlinksInPath().path + "/"), "scratch must stay in .build")
        guard CommandLine.arguments.count == 2 else { require(false, "use plan.sh"); return }
        let run = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        guard let language = Lang(rawValue: env["QWS_LANG"] ?? "") else { require(false, "expected zh or en"); return }
        let fixture = run.appendingPathComponent(language.rawValue, isDirectory: true)
        let home = fixture.appendingPathComponent("smoo"), codex = fixture.appendingPathComponent("codex")
        let fake = root.appendingPathComponent("tools/fake-codex/codex").path
        require(run.deletingLastPathComponent().path == work.path && run.lastPathComponent.hasPrefix("run.") &&
                env["QWS_HOME"] == home.path && env["CODEX_HOME"] == codex.path && env["QWS_REQUIRE_FAKE"] == "1" &&
                env["QWS_CODEX"] == fake && CodexRuntimeLocator.candidates(configured: nil).map(\.path) == [fake], "expected isolated run and bundled fake only")
        require(try fm.contentsOfDirectory(atPath: home.path).isEmpty && fm.contentsOfDirectory(atPath: codex.path).isEmpty, "fixture directories must be empty")
        let store = ConfigStore(directory: home)
        let config = try store.update(by: "fixture") { config in
            var plan = RefreshProfile.standardDay(name: language == .zh ? "晚间续跑示例" : "Evening continuation demo")
            require(plan.continueAt.isEmpty, "the public template must not authorize continuation")
            plan.continueAt = [LocalTime(20)] // Explicit opt-in on the demo copy only.
            config.upsertProfile(plan, activate: true)
            // Show the selected-opening controls on a synthetic plan. The master switch stays off.
            config.automation.autoContinue = true
            config.automation.autoContinueSince = Date(timeIntervalSince1970: 100)
            config.plan.timeZoneIdentifier = "UTC"
        }
        try addExampleHistory(to: store, calendar: config.plan.calendar(), now: Date())
        require(!config.automation.backgroundRequests && config.automation.autoContinue && !config.opening.everyScheduled, "only the selected-opening preview may be enabled")
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .aqua)
        let model = AppModel(store: store) // Cached model only. Never call start() or refresh().
        let view = VStack(spacing: 0) { PlanView(); OpeningFooter() }
            .environmentObject(model).frame(width: 680).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = MainNSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 1010), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        // AppKit needs a window number for native control tracking. Never display pixels, intercept input,
        // or activate: only this process sends events directly to its own transparent backing window.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        require(model.language == language, "unexpected interface language")

        // OCR only our own view's bitmap. Its normalized coordinates, like the window's, start at the bottom left.
        func render() -> NSBitmapImageRep {
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        func locate(_ text: String, exact: Bool = true, inRow row: ClosedRange<CGFloat>? = nil) throws -> CGPoint {
            let end = Date().addingTimeInterval(15)
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            request.recognitionLanguages = language == .zh ? ["zh-Hans", "en-US"] : ["en-US"]
            func comparable(_ label: String) -> String { label.lowercased().filter { !$0.isWhitespace } }
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.10))
                let image = render().cgImage!
                // Vision may skip a column of small controls in a dense view. Retry in two overlapping halves;
                // Vision returns box coordinates relative to its region, not to the whole image.
                for roi in [CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 0, y: 0, width: 0.6, height: 1), CGRect(x: 0.4, y: 0, width: 0.6, height: 1)] {
                    request.regionOfInterest = roi
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    if let box = request.results?.first(where: { observation in
                        guard let string = observation.topCandidates(1).first?.string else { return false }
                        if let row, !row.contains(observation.boundingBox.midY * host.bounds.height) { return false }
                        return exact ? comparable(string) == comparable(text) : comparable(string).contains(comparable(text))
                    })?.boundingBox {
                        return CGPoint(x: (roi.minX + box.midX * roi.width) * host.bounds.width, y: box.midY * host.bounds.height)
                    }
                }
            } while Date() < end
            try render().representation(using: .png, properties: [:])?.write(to: fixture.appendingPathComponent("ocr-failure.png"))
            fputs("plan-check: could not find \(text); visible text: \(request.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])\n", stderr)
            exit(1)
        }
        func click(_ point: CGPoint) {
            // Only enqueue events in *this process* and only deliver them to the fixture window.
            func mouse(_ type: NSEvent.EventType, at location: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            // AppKit can rescale synthetic events in the local queue on a locked multi-display desktop.
            // Measure the mapping without delivering the probes; never change the OCR target or click twice.
            func mapped(_ location: CGPoint) -> CGPoint {
                NSApp.postEvent(mouse(.leftMouseDown, at: location), atStart: true)
                guard let probe = NSApp.nextEvent(matching: .leftMouseDown, until: Date().addingTimeInterval(0.2), inMode: .default, dequeue: true),
                      probe.windowNumber == window.windowNumber else { require(false, "missing fixture event"); return .zero }
                return probe.locationInWindow
            }
            let a = mapped(CGPoint(x: 100, y: 100)), b = mapped(CGPoint(x: 400, y: 400))
            require(b.x > a.x && b.y > a.y, "invalid event coordinate mapping")
            let location = CGPoint(x: 100 + (point.x - a.x) * 300 / (b.x - a.x), y: 100 + (point.y - a.y) * 300 / (b.y - a.y))
            let actual = mapped(location)
            require(hypot(actual.x - point.x, actual.y - point.y) < 0.5, "fixture event missed its target")
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(mouse(type, at: location), atStart: false)
            }
            while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                if event.windowNumber == window.windowNumber { window.sendEvent(event) }
            }
        }
        func openingPicker(in view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl, picker.segmentCount == 2,
               picker.label(forSegment: 0) == tr("开窗", "Open"), picker.label(forSegment: 1) == tr("开窗＋继续", "Open + continue") { return picker }
            return view.subviews.lazy.compactMap { openingPicker(in: $0) }.first
        }
        let fourWeeks = tr("8 天有读数", "8 days with readings"), use = tr("采用", "Use")
        _ = try locate(fourWeeks, exact: false)
        _ = try locate(tr("指定开窗点", "Selected openings"))
        _ = try locate(use)
        let openings = [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)]
        func checkOpening(_ time: LocalTime) throws {
            click(try locate(time.description, exact: time != LocalTime(20)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            _ = render() // Opening the editor can change the fitting height.
            guard let picker = openingPicker(in: host) else { require(false, "no native action picker at \(time)"); return }
            let row = picker.convert(picker.bounds, to: nil)
            // Verify the *edited* time next to the picker as well as its value: earlier clicks cannot stand in for this one.
            _ = try locate(time.description, exact: false, inRow: row.minY...row.maxY)
            require(picker.selectedSegment == (time == LocalTime(20) ? 1 : 0), "incorrect native action at \(time)")
        }
        for time in openings { try checkOpening(time) }
        // Capture *before* applying the recommendation, with the native 20:00 action visibly selected.
        // Normalize the display-dependent bitmap to standard sRGB. The preview doesn't need a monitor profile.
        guard let image = render().cgImage,
              let rgb = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            require(false, "could not allocate preview bitmap"); return
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        rgb.setFillColor(CGColor(gray: 1, alpha: 1)); rgb.fill(bounds) // Fractional fitting heights can leave subpixel transparent margins.
        rgb.draw(image, in: bounds)
        guard let pixels = rgb.makeImage(), let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            require(false, "could not encode PNG"); return
        }
        click(try locate(tr("1 周", "1 wk")))
        _ = try locate(tr("6 天有读数", "6 days with readings"), exact: false)
        click(try locate(tr("4 周", "4 wk")))
        _ = try locate(fourWeeks, exact: false)
        let before = try store.load().activeProfile!
        require(before.openingTimes == openings && before.continueAt == [LocalTime(20)], "only the 20:00 opening should be marked")
        click(try locate(use))
        // Vision sometimes reads the first character of this small button as 撒. Verify the
        // action itself below by checking the entire draft and the unchanged file.
        let undo = try locate(tr("销", "Undo"), exact: false)
        require(try model.hasChanges && store.load().activeProfile == before, "Use must only update the draft")
        let adopted = model.draft.profile!
        require(adopted.recommendationSource == .workTime && adopted.openingTimes != before.openingTimes && adopted.workBlocks == before.workBlocks &&
                !adopted.openingTimes.contains(LocalTime(20)) && adopted.continueAt.isEmpty, "applying a recommendation must drop the retired 20:00 mark")
        click(undo)
        _ = try locate(use)
        require(try !model.hasChanges && model.draft.profile == before && store.load().activeProfile == before, "Undo must restore the four openings, work hours and explicit 20:00 continuation")
        try checkOpening(LocalTime(20))
        click(try locate(OpeningMode.automatic.displayName))
        _ = try locate(tr("历史使用", "Usage history"))
        require(try model.hasChanges && model.draft.settings.mode == .automatic && store.load() == config, "switching modes must only update the draft")
        click(try locate(tr("还原", "Revert")))
        _ = try locate(use)
        require(!model.hasChanges && model.draft.settings.mode == .scheduled, "Revert restores the last saved mode")
        click(try locate(tr("跳过", "Skip")))
        _ = try locate(tr("未保存", "Unsaved changes"), exact: false)
        require(try model.hasChanges && store.load() == config, "missed-opening selection must wait for Save")
        click(try locate(tr("保存", "Save")))
        _ = try locate(tr("保存成功", "Saved successfully"), exact: false)
        require(try !model.hasChanges && store.load().opening.missed == .skip && store.load().activeProfile == before, "Save must commit only the selected change")
        let committed = try store.load()
        require(!committed.automation.backgroundRequests && committed.automation.autoContinue && !committed.opening.everyScheduled, "saving skipped openings must not change grants")
        click(try locate(tr("每次开窗", "Every opening")))
        require(model.draft.settings.everyScheduled && model.draft.profile?.continueAt == [LocalTime(20)], "every opening must preserve the underlying marks")
        click(try locate("05:00", exact: false))
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        _ = render()
        require(openingPicker(in: host)?.selectedSegment == 1 && openingPicker(in: host)?.isEnabled == false, "every opening must show a non-editable continuation at 05:00")
        click(try locate(tr("指定开窗点", "Selected openings")))
        try checkOpening(LocalTime(5))
        click(try locate(OpeningMode.automatic.displayName))
        require(!model.draft.continuation, "mode changes must not transfer resume permission")
        model.setContinuation(true)
        click(try locate(tr("指定时段", "Time range")))
        _ = try locate(tr("次日", "Next day"), exact: false)
        require(try model.draft.settings.restricted && store.load() == committed, "time range must remain a draft until saved")
        model.revertDraft()
        require(!model.hasChanges && model.draft.settings.mode == .scheduled, "revert must restore scheduled mode")
        require(try window.alphaValue == 0 && window.ignoresMouseEvents && store.load().automation == committed.automation && model.snapshot?.source == "none" &&
                fm.contentsOfDirectory(atPath: codex.path).isEmpty && ["fake.log", "fake.json"].allSatisfy { !fm.fileExists(atPath: fixture.appendingPathComponent($0).path) }, "offline boundary changed")
        let destination = run.appendingPathComponent("Plan-evening-\(language.rawValue).png")
        try png.write(to: destination)
        print("PASS [\(language.rawValue)]: 05:00, 10:00, 15:00 open only; 20:00 open + continue. Native Use/Undo restored the plan; provider untouched.\nPreview: \(destination.path)")
    }
}
