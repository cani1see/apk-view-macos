import Cocoa
import Quartz
import WebKit

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var webView: WKWebView!

    override init(nibName: NSNib.Name?, bundle: Bundle?) {
        super.init(nibName: nibName, bundle: bundle)
        Log.write("preview init")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        Log.write("preview init(coder)")
    }

    override func loadView() {
        Log.write("preview loadView")
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 750, height: 520))
        v.autoresizingMask = [.width, .height]
        let web = WKWebView(frame: v.bounds)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        v.addSubview(web)
        self.webView = web
        self.view = v
    }

    func preparePreviewOfFile(at url: URL) async throws {
        Log.write("preview.preparePreviewOfFile \(url.path)")
        do {
            let info = try await ApkXPCClient.fetchInfo(for: url)
            let html = PreviewHTML.render(info)
            await MainActor.run {
                self.webView.loadHTMLString(html, baseURL: nil)
            }
        } catch {
            Log.write("preview error for \(url.path): \(error)")
            await MainActor.run {
                self.webView.loadHTMLString(Self.errorHTML(String(describing: error)),
                                            baseURL: nil)
            }
            // Do NOT rethrow — Quick Look replaces our view with the default
            // icon preview if preparePreviewOfFile throws.
        }
    }

    private static func errorHTML(_ msg: String) -> String {
        let escaped = msg
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <html><body style="font:13px -apple-system;padding:32px;color:#c00">
        <h3>Can not load package</h3><pre>\(escaped)</pre></body></html>
        """
    }
}
