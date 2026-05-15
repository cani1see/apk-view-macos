import Cocoa
import WebKit
import UniformTypeIdentifiers

final class ApkViewerWindowController: NSWindowController {
    private var webView: WKWebView!
    private var dropView: DropView!
    private var currentURL: URL?

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "ApkQuickLook"
        window.center()
        window.setFrameAutosaveName("ApkViewer")
        self.init(window: window)
        setup()
    }

    private func setup() {
        guard let content = window?.contentView else { return }

        let web = WKWebView(frame: content.bounds)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        content.addSubview(web)
        self.webView = web

        let drop = DropView(frame: content.bounds)
        drop.autoresizingMask = [.width, .height]
        drop.onOpen = { [weak self] url in self?.show(url: url) }
        content.addSubview(drop)
        self.dropView = drop

#if DEBUG
        installDebugToolbar()
#endif

        showEmpty()
    }

#if DEBUG
    private func installDebugToolbar() {
        let toolbar = NSToolbar(identifier: "ApkViewerDebug")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        window?.toolbar = toolbar
    }

    @objc private func clearCacheClicked(_ sender: Any?) {
        guard let url = currentURL else { return }
        let deleted = ApkCache.delete(for: url)
        Log.write("debug: clear cache for \(url.lastPathComponent) deleted=\(deleted)")
        show(url: url)
    }
#endif

    func show(url: URL) {
        currentURL = url
        window?.title = url.lastPathComponent
        webView.loadHTMLString(loadingHTML(name: url.lastPathComponent), baseURL: nil)
        dropView.isHidden = true

        ApkParseEngine.parseProgressively(
            at: url,
            onMetadata: { [weak self] info in
                DispatchQueue.main.async {
                    self?.webView.loadHTMLString(PreviewHTML.render(info), baseURL: nil)
                }
            },
            onIcon: { [weak self] info in
                DispatchQueue.main.async {
                    self?.webView.loadHTMLString(PreviewHTML.render(info), baseURL: nil)
                }
            },
            onError: { [weak self] error in
                DispatchQueue.main.async {
                    self?.webView.loadHTMLString(self?.errorHTML(error) ?? "", baseURL: nil)
                }
            })
    }

    func showEmpty() {
        currentURL = nil
        webView.loadHTMLString(emptyHTML(), baseURL: nil)
        dropView.isHidden = false
    }

    private func loadingHTML(name: String) -> String {
        let escaped = name
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <html><body style="font:13px -apple-system;display:flex;align-items:center;
        justify-content:center;height:100vh;color:#888;color-scheme:light dark">
        Loading \(escaped)…
        </body></html>
        """
    }

    private func emptyHTML() -> String {
        """
        <html><body style="font:13px -apple-system;display:flex;align-items:center;
        justify-content:center;height:100vh;color:#888;color-scheme:light dark">
        <div style="text-align:center">
          <div style="font-size:48px">📦</div>
          <div style="margin-top:8px">Drop an .apk here, or use File → Open…</div>
        </div></body></html>
        """
    }

    private func errorHTML(_ error: Error) -> String {
        let msg = String(describing: error)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <html><body style="font:13px -apple-system;padding:32px;color:#c00;color-scheme:light dark">
        <h3>Can not load package</h3><pre>\(msg)</pre>
        </body></html>
        """
    }
}

#if DEBUG
extension ApkViewerWindowController: NSToolbarDelegate {
    private static let clearCacheItemID = NSToolbarItem.Identifier("clearCache")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.clearCacheItemID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.clearCacheItemID]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.clearCacheItemID else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = "Clear Cache"
        item.paletteLabel = "Clear Cache"
        item.toolTip = "Delete cached parse result for this APK and re-render"
        item.image = NSImage(systemSymbolName: "arrow.clockwise",
                             accessibilityDescription: "Clear Cache")
        item.target = self
        item.action = #selector(clearCacheClicked(_:))
        return item
    }
}
#endif

/// Transparent overlay that accepts file drops on top of the WKWebView.
/// Mouse events fall through to the web view so the user can select/copy
/// text in the preview; only drag-and-drop events are captured.
final class DropView: NSView {
    var onOpen: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // Returning nil here lets clicks, drags-to-select, scrolls etc. pass
    // through to whatever is underneath (the WKWebView). Dragging-in
    // events still hit us because NSView's drag handling uses a separate
    // path that doesn't go through hitTest.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if firstAPK(in: sender) != nil {
            layer?.backgroundColor = NSColor.controlAccentColor
                .withAlphaComponent(0.15).cgColor
            return .copy
        }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        layer?.backgroundColor = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        layer?.backgroundColor = nil
        guard let url = firstAPK(in: sender) else { return false }
        onOpen?(url)
        return true
    }

    private func firstAPK(in info: NSDraggingInfo) -> URL? {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: opts) as? [URL] else {
            return nil
        }
        return urls.first { $0.pathExtension.lowercased() == "apk" }
    }
}
