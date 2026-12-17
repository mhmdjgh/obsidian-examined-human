import Foundation

/// The App Group the app shares with its widgets and share extension: coach choice, nudge settings, the
/// streak snapshot and a pending launch route. Never journal text or the database.
///
/// Sideloading tools may rename the group when they re-sign the app for a personal team, so the name is
/// read from this bundle's own provisioning profile first, then from Info.plist (`EHAppGroup`).
enum AppGroup {
    static let identifier: String? = {
        var names: [String] = []
        if let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") {
            names += provisionedGroups(profile)
        }
        if let declared = Bundle.main.object(forInfoDictionaryKey: "EHAppGroup") as? String, !declared.isEmpty {
            names.append(declared)
        }
        return names.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    /// Shared settings. Without a usable group the app keeps them to itself and widgets show their placeholder.
    static let defaults: UserDefaults = identifier.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    /// The group's entitlement as signed into this bundle's provisioning profile (absent in simulator builds).
    private static func provisionedGroups(_ url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil),
              let root = plist as? [String: Any],
              let entitlements = root["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups
    }
}
