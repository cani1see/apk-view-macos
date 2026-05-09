import QuickLookThumbnailing
import AppKit

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let url = request.fileURL
        Task {
            do {
                let info = try await ApkXPCClient.fetchInfo(for: url)
                guard let b64 = info.iconPNGBase64,
                      let data = Data(base64Encoded: b64),
                      let nsImage = NSImage(data: data) else {
                    handler(nil, NSError(domain: "ApkThumbnail", code: -1))
                    return
                }

                let reply = QLThumbnailReply(contextSize: request.maximumSize,
                                             currentContextDrawing: { () -> Bool in
                    let size = request.maximumSize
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
            } catch {
                handler(nil, error)
            }
        }
    }
}
