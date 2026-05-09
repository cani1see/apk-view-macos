import QuickLookThumbnailing
import AppKit

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let url = request.fileURL
        Log.write("thumbnail.provide \(url.lastPathComponent) size=\(request.maximumSize)")

        // Fast path: serve from the App Group cache without any XPC round-trip.
        if let cached = ApkCache.load(for: url) {
            Log.write("thumbnail cache hit")
            reply(with: cached, request: request, handler: handler)
            return
        }

        // Cache miss: defer to the XPC service. `fetchInfo` is async — bridge
        // manually to a completion so the QL thumbnail handler fires exactly
        // once, even if the caller never awaits this function.
        ApkXPCClient.fetchInfoCompletion(for: url) { [weak self] result in
            switch result {
            case .success(let info):
                self?.reply(with: info, request: request, handler: handler)
            case .failure(let err):
                Log.write("thumbnail xpc error \(err)")
                handler(nil, err)
            }
        }
    }

    private func reply(with info: ApkInfo,
                       request: QLFileThumbnailRequest,
                       handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        guard let b64 = info.iconPNGBase64,
              let data = Data(base64Encoded: b64),
              let nsImage = NSImage(data: data) else {
            Log.write("thumbnail no icon")
            handler(nil, NSError(domain: "ApkThumbnail", code: -1))
            return
        }

        let size = request.maximumSize
        let reply = QLThumbnailReply(contextSize: size, currentContextDrawing: {
            let imgSize = nsImage.size
            let scale = min(size.width / imgSize.width,
                            size.height / imgSize.height)
            let drawn = NSSize(width: imgSize.width * scale,
                               height: imgSize.height * scale)
            let origin = NSPoint(x: (size.width - drawn.width) / 2,
                                 y: (size.height - drawn.height) / 2)
            nsImage.draw(in: NSRect(origin: origin, size: drawn))
            return true
        })
        handler(reply, nil)
    }
}
