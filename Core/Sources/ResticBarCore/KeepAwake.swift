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
    private let name: String
    private var assertion: IOPMAssertionID = 0
    private var held = false

    /// `name` is what macOS lists it under.
    public init(name: String = "ResticBar backup") {
        self.name = name
    }

    public func begin() {
        guard !held else { return }
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 name as CFString, &assertion)
        held = result == kIOReturnSuccess
    }

    public func end() {
        guard held else { return }
        IOPMAssertionRelease(assertion)
        held = false
    }
}
