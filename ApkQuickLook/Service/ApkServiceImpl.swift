import Foundation

final class ApkServiceImpl: NSObject, ApkServiceProtocol {
    func parseAPK(atPath path: String, reply: @escaping (Data?, String?) -> Void) {
        let url = URL(fileURLWithPath: path)
        Log.write("service.parseAPK start path=\(path)")

        if let cached = ApkCache.load(for: url),
           let data = try? JSONEncoder().encode(cached) {
            Log.write("service.parseAPK cache hit")
            reply(data, nil)
            return
        }

        var info = ApkInfo()
        do {
            let lines = try AaptRunner.dumpBadging(apk: url)
            Log.write("service.parseAPK aapt ok lines=\(lines.count)")
            info = ApkParser.parse(badging: lines)

            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                info.packageSize = size.int64Value
            }

            if let png = IconExtractor.extractIcon(apk: url,
                                                   preferred: info.iconRelativePath,
                                                   aaptBadging: lines) {
                info.iconPNGBase64 = png.base64EncodedString()
            } else {
                Log.write("service.parseAPK icon extract failed preferred=\(info.iconRelativePath)")
            }

            ApkCache.store(info, for: url)

            let data = try JSONEncoder().encode(info)
            reply(data, nil)
        } catch {
            Log.write("service.parseAPK error \(error)")
            reply(nil, String(describing: error))
        }
    }
}
