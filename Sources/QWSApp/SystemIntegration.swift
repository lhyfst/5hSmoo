import AppKit
import Foundation
import QWSCore
import ServiceManagement
import UserNotifications

/// Both features need a real .app bundle; a bare `swift run` executable has neither a login item identity
/// nor a notification identity (UNUserNotificationCenter would crash).
enum AppBundle {
    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }
}

/// "Open at login" through the user-visible Login Items list (System Settings → General → Login Items).
enum LoginItem {
    static var isAvailable: Bool { AppBundle.isBundled }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    static var needsApproval: Bool {
        isAvailable && SMAppService.mainApp.status == .requiresApproval
    }

    static func set(_ enabled: Bool) throws {
        guard isAvailable else { return }
        if enabled {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// ConfigStore replaces config.json atomically, so watch its directory rather than a stale file inode.
final class ScheduleDirectoryMonitor {
    private let source: DispatchSourceFileSystemObject

    init?(directory: URL, changed: @escaping @MainActor (_ invalidated: Bool) -> Void) {
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let invalidated = !self.source.data.intersection([.rename, .delete, .revoke]).isEmpty
            MainActor.assumeIsolated { changed(invalidated) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}

enum Notifier {
    static var isAvailable: Bool { AppBundle.isBundled }

    static func requestAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ notice: AppNotice) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        let request = UNNotificationRequest(identifier: notice.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
