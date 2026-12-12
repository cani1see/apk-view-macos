import Foundation
import CryptoKit

public enum ApkCache {
    public static func key(forAPKAt url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date else { return nil }

        var hasher = SHA256()
        hasher.update(data: Data(url.path.utf8))
        withUnsafeBytes(of: size.int64Value) { hasher.update(bufferPointer: $0) }
        withUnsafeBytes(of: mtime.timeIntervalSince1970) { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func load(for url: URL) -> ApkInfo? {
        guard let key = key(forAPKAt: url),
              let dir = AppGroup.cacheDirectory else { return nil }
        let file = dir.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(ApkCacheEntry.self, from: data) else {
            return nil
        }
        return entry.info
    }

    /// Stores `info` for `url`. Pass the key captured *before* parsing as
    /// `expectedKey`: if the file changed meanwhile (e.g. a Gradle rebuild),
    /// the result describes the old file and is discarded.
    public static func store(_ info: ApkInfo, for url: URL, expectedKey: String?) {
        guard let key = key(forAPKAt: url), key == expectedKey,
              let dir = AppGroup.cacheDirectory,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let entry = ApkCacheEntry(sourceSize: size, sourceMTime: mtime, info: info)
        let file = dir.appendingPathComponent(key + ".json")
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: file, options: .atomic)
        }
    }

    @discardableResult
    public static func delete(for url: URL) -> Bool {
        guard let key = key(forAPKAt: url),
              let dir = AppGroup.cacheDirectory else { return false }
        let file = dir.appendingPathComponent(key + ".json")
        do {
            try FileManager.default.removeItem(at: file)
            return true
        } catch {
            return false
        }
    }
}
