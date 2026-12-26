import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Whether the Mac runs on mains power.
public protocol PowerSource {
    func isOnMains() -> Bool
}

/// Keeps the Mac from going to sleep by itself. It doesn't prevent sleep when the lid closes.
public protocol KeepAwake {
    func begin()
    func end()
}

public struct SystemPowerSource: PowerSource {
    public init() {}

    public func isOnMains() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else {
            return false
        }
        return (type as String) == kIOPMACPowerKey
    }
}

public final class SystemKeepAwake: KeepAwake {
    public static let assertionName = "ResticBar backup"
    private var assertion: IOPMAssertionID = 0
    private var held = false

    public init() {}

    public func begin() {
        guard !held else { return }
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 SystemKeepAwake.assertionName as CFString, &assertion)
        held = result == kIOReturnSuccess
    }

    public func end() {
        guard held else { return }
        IOPMAssertionRelease(assertion)
        held = false
    }
}
