import Foundation

final class ApkServiceImpl: NSObject, ApkServiceProtocol {
    func parseAPK(atPath path: String, reply: @escaping (Data?, String?) -> Void) {
        let url = URL(fileURLWithPath: path)
        do {
            let info = try ApkParseEngine.parse(at: url)
            let data = try JSONEncoder().encode(info)
            reply(data, nil)
        } catch {
            Log.write("service.parseAPK error \(error)")
            reply(nil, String(describing: error))
        }
    }
}
