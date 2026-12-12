import Foundation

final class AaptRunner {
    enum RunError: Error {
        case aaptNotFound
        case aaptFailed(status: Int32, stderr: String)
        case timedOut(seconds: TimeInterval)
    }

    /// Per-invocation limit. `dump resources` on a large APK takes a few
    /// seconds; anything far beyond that is a hung aapt2 we must not wait on.
    static let timeout: TimeInterval = 30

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
        try run(["dump", "badging", apk.path])
    }

    static func dumpResources(apk: URL) throws -> [String] {
        try run(["dump", "resources", apk.path])
    }

    /// `assetPath` is a path inside the APK like "AndroidManifest.xml" or "res/BW.xml".
    static func dumpXmlTree(apk: URL, assetPath: String) throws -> [String] {
        try run(["dump", "xmltree", "--file", assetPath, apk.path])
    }

    private static func run(_ args: [String]) throws -> [String] {
        guard let tool = aaptURL() else { throw RunError.aaptNotFound }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let process = Process()
        process.executableURL = tool
        process.arguments = args

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        try process.run()

        // Drain pipes concurrently to avoid deadlock when output exceeds the
        // pipe buffer (~64KB). `dumpResources` on a typical APK can emit hundreds
        // of KB and would otherwise block aapt2's write while we wait for exit.
        let outQ = DispatchQueue(label: "aapt.stdout")
        let errQ = DispatchQueue(label: "aapt.stderr")
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        outQ.async {
            outData = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        errQ.async {
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()  // SIGTERM; escalate if it's ignored
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            _ = group.wait(timeout: .now() + 2)  // pipes close once aapt2 is gone
            Log.write("aapt2 timed out after \(timeout)s: \(args.prefix(2).joined(separator: " "))")
            throw RunError.timedOut(seconds: timeout)
        }
        group.wait()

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
