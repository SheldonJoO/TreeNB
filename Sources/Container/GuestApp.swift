import Foundation

enum GuestAppPreferences {
    private static let defaults = UserDefaults.standard
    static let favoritesKey = "TNBGuestFavoriteBundleNames"
    static let launchesKey = "TNBGuestLastLaunchDates"

    static var favoriteBundleNames: [String] {
        get { defaults.stringArray(forKey: favoritesKey) ?? [] }
        set { defaults.set(newValue, forKey: favoritesKey) }
    }

    static var lastLaunchDates: [String: TimeInterval] {
        get { defaults.dictionary(forKey: launchesKey) as? [String: TimeInterval] ?? [:] }
        set { defaults.set(newValue, forKey: launchesKey) }
    }

    static func toggleFavorite(_ bundleName: String) {
        var names = Set(favoriteBundleNames)
        if names.remove(bundleName) == nil { names.insert(bundleName) }
        favoriteBundleNames = names.sorted()
    }

    static func recordLaunch(_ bundleName: String, at date: Date = Date()) {
        var dates = lastLaunchDates
        dates[bundleName] = date.timeIntervalSince1970
        lastLaunchDates = dates
    }
}

struct GuestApp: Identifiable, Hashable {
    enum SortOrder: String, CaseIterable, Identifiable {
        case name = "名称"
        case recent = "最近使用"
        case installed = "安装时间"
        case size = "占用空间"

        var id: String { rawValue }
    }

    let id: String
    let bundleName: String
    let bundleIdentifier: String
    let displayName: String
    let version: String
    let build: String
    let installedAt: Date?
    let modifiedAt: Date?
    let appSize: Int64
    let dataSize: Int64
    let containerCount: Int
    let iconPath: String?
    let isJITNeeded: Bool
    let isShared: Bool
    let pluginIsolation: Bool
    let patchRevision: Int
    let source: String

    var totalSize: Int64 { appSize + dataSize }
    var isFavorite: Bool { GuestAppPreferences.favoriteBundleNames.contains(bundleName) }
    var lastLaunchDate: Date? {
        GuestAppPreferences.lastLaunchDates[bundleName].map(Date.init(timeIntervalSince1970:))
    }
    var signingState: String {
        if patchRevision < 0 { return "待签名" }
        return isJITNeeded ? "需要 JIT" : "已签名"
    }

    init?(metadata: [String: Any]) {
        guard let bundleName = metadata["bundleName"] as? String,
              !bundleName.isEmpty else { return nil }
        id = bundleName
        self.bundleName = bundleName
        bundleIdentifier = metadata["bundleIdentifier"] as? String ?? "未知"
        displayName = metadata["displayName"] as? String ?? ((bundleName as NSString).deletingPathExtension)
        version = metadata["version"] as? String ?? "未知"
        build = metadata["build"] as? String ?? "未知"
        installedAt = metadata["installedAt"] as? Date
        modifiedAt = metadata["modifiedAt"] as? Date
        appSize = (metadata["appSize"] as? NSNumber)?.int64Value ?? 0
        dataSize = (metadata["dataSize"] as? NSNumber)?.int64Value ?? 0
        containerCount = (metadata["containerCount"] as? NSNumber)?.intValue ?? 0
        iconPath = metadata["iconPath"] as? String
        isJITNeeded = (metadata["isJITNeeded"] as? NSNumber)?.boolValue ?? false
        isShared = (metadata["isShared"] as? NSNumber)?.boolValue ?? false
        pluginIsolation = (metadata["pluginIsolation"] as? NSNumber)?.boolValue ?? false
        patchRevision = (metadata["patchRevision"] as? NSNumber)?.intValue ?? -1
        source = metadata["source"] as? String ?? "手动导入"
    }
}
