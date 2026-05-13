import Foundation

public struct ApkInfo: Codable, Equatable {
    public var appName: String = ""
    public var packageName: String = ""
    public var versionName: String = ""
    public var versionCode: String = ""
    public var minSDK: Int = 0
    public var targetSDK: Int = 0
    public var packageSize: Int64 = 0
    public var supportedABIs: [String] = []
    public var supportScreens: [String] = []
    public var permissions: [String] = []
    public var splits: [String] = []
    public var iconRelativePath: String = ""
    public var iconPNGBase64: String?

    public var isEmpty: Bool { packageName.isEmpty && appName.isEmpty }

    public init() {}
}

public struct ApkCacheEntry: Codable {
    public let sourceSize: Int64
    public let sourceMTime: TimeInterval
    public let info: ApkInfo
    public init(sourceSize: Int64, sourceMTime: TimeInterval, info: ApkInfo) {
        self.sourceSize = sourceSize
        self.sourceMTime = sourceMTime
        self.info = info
    }
}

public extension Int64 {
    func prettySize(_ digits: Int = 2) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(self)
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return String(format: "%.\(digits)f %@", v, units[i])
    }
}
