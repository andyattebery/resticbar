import Foundation
import ServiceManagement

/// What macOS says about a launchd job file in ~/Library/LaunchAgents.
public enum BackgroundStatus: String, Equatable {
    case enabled
    /// The owner switched the app's background activity off in System Settings. launchd then has no such job.
    case requiresApproval
    case notRegistered
    case notFound
    case unknown

    public var words: String {
        switch self {
        case .enabled: return "enabled"
        case .requiresApproval: return "requires approval"
        case .notRegistered: return "not registered"
        case .notFound: return "not found"
        case .unknown: return "unknown"
        }
    }
}

/// macOS's record of background items. A test passes a stand-in.
public protocol BackgroundItems {
    func status(ofJobFile file: URL) -> BackgroundStatus
}

public struct SystemBackgroundItems: BackgroundItems {
    public init() {}

    public func status(ofJobFile file: URL) -> BackgroundStatus {
        switch SMAppService.statusForLegacyPlist(at: file) {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }
}
