import Foundation

final class AaptRunner {
    enum RunError: Error {
        case aaptNotFound
        case aaptFailed(status: Int32, stderr: String)
    }

    static func aaptURL() -> URL? {
        if let url = Bundle.main.url(forResource: "aapt2", withExtension: nil) {
            return url
        }
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL,
           let items = try? fm.contentsOfDirectory(at: res, includingPropertiesForKeys: nil) {
            return items.first { $0.lastPathComponent.hasPrefix("aapt") }
        }
        return nil
    }

    static func dumpBadging(apk: URL) throws -> [String] {
        guard let tool = aaptURL() else { throw RunError.aaptNotFound }

        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let process = Process()
        process.executableURL = tool
        process.arguments = ["dump", "badging", apk.path]

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()

        if process.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            if outData.isEmpty {
                throw RunError.aaptFailed(status: process.terminationStatus, stderr: msg)
            }
        }

        let text = String(data: outData, encoding: .utf8) ?? ""
        return text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
    }
}
