import Foundation

@objc public protocol ApkServiceProtocol {
    /// Parse APK and return JSON-encoded ApkInfo in reply.
    func parseAPK(atPath path: String, reply: @escaping (Data?, String?) -> Void)
}

public enum ApkServiceName {
    public static let bundleID = "com.example.ApkQuickLook.Service"
}
