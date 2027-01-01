import QWSCodex
import QWSCore
import SwiftUI

/// The panel reflects the committed configuration, never a pending draft in Settings.
struct MenuPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Brand.name).font(.headline)
                Spacer()
                if let s = model.snapshot {
                    Text(model.needsOnboarding ? tr("待设置", "Not set up") : s.config.opening.mode.displayName)
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if model.needsOnboarding {
                Text(tr("点「设置」选择开窗方式。", "Choose an opening mode in Settings."))
            } else if let s = model.snapshot {
                let cal = s.config.plan.calendar()
                Text(UIText.window(s.window, cal)).font(.callout.monospacedDigit())
                Text(status(s, cal)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.lastError { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
            Divider()
            HStack(spacing: 8) {
                if model.snapshot != nil, !model.needsOnboarding {
                    Toggle(tr("启用", "Enable"), isOn: Binding(get: { model.automationSwitch }, set: model.setAutomationSwitch))
                        .toggleStyle(.switch)
                        .help(tr("立即启停已保存的开窗设置", "Start or stop the saved opening mode immediately"))
                }
                Spacer()
                Button(tr("设置", "Settings")) { MainWindowController.shared.show() }
                Button(tr("退出", "Quit")) { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14).frame(width: 320)
        .onAppear { model.reloadCached() }
    }

    private func status(_ s: StatusSnapshot, _ cal: Calendar) -> String {
        if let block = model.blockingMessage(s) { return block }
        if model.isAnchoring { return tr("正在开窗…", "Opening…") }
        if let next = s.forecast.first(where: { $0.kind == .appAnchor }) {
            return tr("下次开窗 ", "Next opening ") + UIText.time(next.time, cal, now: s.now)
        }
        return s.action.reason.message
    }
}
