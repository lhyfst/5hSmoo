import Foundation
#if os(Windows)
import WinSDK
#endif

/// The worker owns at most one SystemRequired request. Injectable only in-module (XCTest); no environment overrides.
struct WindowsIdleSleepSystem {
    typealias Handle = UnsafeMutableRawPointer
    var acLineStatus: () -> UInt8?
    var lastWake: () -> UInt64?
    var uptime: () -> TimeInterval
    var create: () -> Handle?
    var set: (Handle) -> Bool
    var clear: (Handle) -> Bool
    var close: (Handle) -> Bool
}

public final class WindowsIdleSleep {
    private let system: WindowsIdleSleepSystem
    private var handle: WindowsIdleSleepSystem.Handle?
    private var wake: UInt64?
    private var retryAt: TimeInterval = 0

    init(system: WindowsIdleSleepSystem) { self.system = system }
    #if os(Windows)
    public convenience init() { self.init(system: .live) }
    #endif

    /// Only the connected, lease-owning worker passes a config with a verified installation grant. A nil config
    /// revokes immediately. Never start another thread or write a file; use the scheduler's existing tick.
    public func reconcile(activeConfig config: AppConfig?, store: ConfigStore, at now: Date) {
        guard let config, config.keepAwakeOnAC, config.activeProfile?.refreshTimes.isEmpty == false,
              system.acLineStatus() == 1, // SYSTEM_POWER_STATUS.ACLineStatus: 0 = DC, 255 = unknown.
              config.allowsIdleSleepPrevention(at: now, ledgerCorrupt: !ledgerReadable(store)),
              let currentWake = system.lastWake() else { stop(); return }
        // Windows may drop SystemRequired on user-initiated sleep; an old handle is not evidence it survived.
        if currentWake != wake { stop(); wake = currentWake }
        guard handle == nil else { return }
        let uptime = system.uptime()
        guard uptime >= retryAt else { return }
        retryAt = uptime + 30
        guard let created = system.create() else { return }
        guard system.set(created) else { _ = system.close(created); return }
        handle = created
    }

    private func ledgerReadable(_ store: ConfigStore) -> Bool {
        // fileExists also returns false when Windows denies attribute access. Only an explicitly missing file is
        // equivalent to an empty ledger; access/sharing errors must release power, not masquerade as a new install.
        do {
            let data = try Data(contentsOf: store.anchorsURL)
            _ = try ConfigStore.decoder.decode(AnchorLedger.self, from: data)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return true }
        catch { return false }
    }

    public func stop() {
        if let handle {
            _ = system.clear(handle)
            _ = system.close(handle) // Always close, even if the OS already discarded the request during sleep.
            self.handle = nil
        }
        wake = nil
        retryAt = 0
    }

    deinit { stop() }
}

#if os(Windows)
/// Swift's WinSDK exposes LastWakeTime but not powerbase.h. Resolve the documented read-only PowrProf API
/// from System32, once and only when eligible. An unavailable function or a failed query means no request.
private final class LastSystemWake {
    private typealias Query = @convention(c) (POWER_INFORMATION_LEVEL, UnsafeMutableRawPointer?, ULONG,
                                              UnsafeMutableRawPointer?, ULONG) -> LONG
    private let library: HMODULE?
    private let query: Query?
    init() {
        library = "powrprof.dll".withCString(encodedAs: UTF16.self) {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }
        query = library.flatMap { GetProcAddress($0, "CallNtPowerInformation") }.map { unsafeBitCast($0, to: Query.self) }
    }
    func read() -> UInt64? {
        var value: UInt64 = 0
        guard let query, query(LastWakeTime, nil, 0, &value, ULONG(MemoryLayout<UInt64>.size)) == 0 else { return nil }
        return value
    }
    deinit { if let library { _ = FreeLibrary(library) } }
}

extension WindowsIdleSleepSystem {
    private static let lastSystemWake = LastSystemWake()
    static let live = Self(acLineStatus: {
        var status = SYSTEM_POWER_STATUS()
        return GetSystemPowerStatus(&status) ? status.ACLineStatus : nil
    }, lastWake: { lastSystemWake.read() }, uptime: { TimeInterval(GetTickCount64()) / 1000 }, create: {
        let reason = tr("5hSmoo：接电时自动开窗", "5hSmoo: automatic opening on AC power")
        return reason.withCString(encodedAs: UTF16.self) { text -> Handle? in
            var context = REASON_CONTEXT()
            context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
            context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
            context.Reason.SimpleReasonString = UnsafeMutablePointer(mutating: text) // PowerCreateRequest only reads it.
            let handle = PowerCreateRequest(&context)
            return handle == INVALID_HANDLE_VALUE ? nil : handle
        }
    }, set: { PowerSetRequest($0, PowerRequestSystemRequired) },
       clear: { PowerClearRequest($0, PowerRequestSystemRequired) }, close: { CloseHandle($0) })
}
#endif
