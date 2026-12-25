import Foundation

enum AppIdentity {
    static let fallbackDisplayName = "Illucet"
    static let storageDirectoryName = "Illucet"
    static let backgroundSessionIdentifier = "com.local.illucet.downloads"
    static let uploadSessionIdentifier: String = {
        let base = (Bundle.main.bundleIdentifier ?? "com.local.illucet") + ".uploads"
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return base + ".fixture" }
        #endif
        return base
    }()
    static let backgroundProcessingIdentifier = "com.local.illucet.processing"
    static let liveActivityAttributesName = "IllucetProgress"
    static let URLScheme = "illucet"

    static var displayName: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleDisplayName"
        ) as? String ?? fallbackDisplayName
    }
}
