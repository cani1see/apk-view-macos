import Cocoa
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: ApkViewerWindowController?

    func applicationDidFinishLaunching(_ note: Notification) {
        Log.write("app didFinishLaunching argc=\(CommandLine.arguments.count)")
        installMenu()
        NSApp.activate(ignoringOtherApps: true)

        // `./ApkQuickLook foo.apk` for quick testing.
        let args = CommandLine.arguments.dropFirst()
        if let path = args.first(where: { $0.lowercased().hasSuffix(".apk") }) {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) {
                show(url: url)
            }
        }
    }

    /// Called when the app launches with no documents (user double-clicks the app, etc.).
    /// We open the empty drop-zone window here. When the app is launched WITH documents
    /// (Finder double-click on .apk, command-line arg, etc.) AppKit doesn't call this,
    /// so we don't end up with a stray empty window.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        show(url: nil)
        return false
    }

    /// Triggered when the user opens .apk files via Finder / drag-onto-dock-icon.
    func application(_ sender: NSApplication, open urls: [URL]) {
        Log.write("app open urls=\(urls.map(\.path))")
        guard let first = urls.first else { return }
        show(url: first)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @IBAction func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if #available(macOS 11.0, *) {
            if let apkType = UTType("public.archive.apk") {
                panel.allowedContentTypes = [apkType]
            } else {
                panel.allowedFileTypes = ["apk"]
            }
        } else {
            panel.allowedFileTypes = ["apk"]
        }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.show(url: url)
        }
    }

    private func show(url: URL?) {
        if controller == nil {
            controller = ApkViewerWindowController()
        }
        controller?.showWindow(nil)
        if let url = url {
            controller?.show(url: url)
        }
    }

    private func installMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "About ApkQuickLook",
                                   action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                                   keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit ApkQuickLook",
                                   action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(NSMenuItem(title: "Open…",
                                    action: #selector(openDocument(_:)),
                                    keyEquivalent: "o"))
        fileMenu.addItem(NSMenuItem(title: "Close",
                                    action: #selector(NSWindow.performClose(_:)),
                                    keyEquivalent: "w"))
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        NSApp.mainMenu = main
    }
}
