import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import notify

/// Thin boundary around the process-owned power assertion and IOKit's power-source notifications.
struct IdleSleepSystem {
    var powerSource: () -> String? = {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return nil }
        return source as String // The supplying source, not the battery's charging status.
    }
    var observe: (@escaping @MainActor () -> Void) -> (() -> Void)? = { changed in
        var token: Int32 = 0
        // This key signals AC/battery/UPS transitions, not every change in charge percentage.
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, .main) { _ in
            MainActor.assumeIsolated { changed() }
        }
        guard status == NOTIFY_STATUS_OK else { return nil }
        return { _ = notify_cancel(token) }
    }
    var acquire: () -> IOPMAssertionID? = {
        var id = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "5hSmoo: automatic opening on AC power" as CFString, &id)
        return status == kIOReturnSuccess ? id : nil
    }
    var release: (IOPMAssertionID) -> Bool = { id in
        let status = IOPMAssertionRelease(id)
        return status == kIOReturnSuccess || status == kIOReturnNotFound
    }
}

@MainActor
final class IdleSleepController {
    private let system: IdleSleepSystem
    private var assertion: IOPMAssertionID?
    private var cancelObservation: (() -> Void)?
    private var onPowerChange: (@MainActor () -> Void)?
    private var observationNumber: UInt = 0

    init(system: IdleSleepSystem = IdleSleepSystem()) { self.system = system }

    func start(onPowerChange: @escaping @MainActor () -> Void) {
        self.onPowerChange = onPowerChange
        ensureMonitoring()
    }

    func setEligible(_ eligible: Bool) {
        guard eligible, onPowerChange != nil else { releaseAssertion(); return }
        // An ordinary config refresh/wake retries a failed registration or acquisition; no extra timer.
        ensureMonitoring()
        guard cancelObservation != nil, system.powerSource() == kIOPMACPowerKey else {
            releaseAssertion()
            return
        }
        if assertion == nil { assertion = system.acquire() }
    }

    private func ensureMonitoring() {
        guard cancelObservation == nil else { return }
        observationNumber &+= 1
        let number = observationNumber
        cancelObservation = system.observe { [weak self] in
            // A notification queued before stop must not call into a restarted app model.
            guard let self, self.cancelObservation != nil, self.observationNumber == number else { return }
            self.onPowerChange?() // Ask the owner for fresh eligibility; never reapply a cached preference.
        }
    }

    func stop() {
        onPowerChange = nil
        cancelObservation?()
        cancelObservation = nil
        releaseAssertion()
    }

    private func releaseAssertion() {
        // Keep the handle on a transient release error; the next reconciliation/stop can retry it.
        if let assertion, system.release(assertion) { self.assertion = nil }
    }

    deinit {
        cancelObservation?()
        if let assertion { _ = system.release(assertion) }
    }
}
