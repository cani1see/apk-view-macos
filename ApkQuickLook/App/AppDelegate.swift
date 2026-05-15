import Cocoa
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: ApkViewerWindowController?

    func applicationDidFinishLaunching(_ note: Notification) {
        Log.write("app didFinishLaunching argc=\(CommandLine.arguments.count)")
        installMenu()
        installKeyboardShortcutMonitor()
        NSApp.activate(ignoringOtherApps: true)

        // Check if this is first launch and guide user to enable QuickLook extension
        checkAndPromptExtensionSetup()

        // `./ApkQuickLook foo.apk` for quick testing.
        let args = CommandLine.arguments.dropFirst()
        if let path = args.first(where: { $0.lowercased().hasSuffix(".apk") }) {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) {
                show(url: url)
            }
        }
    }

    private func checkAndPromptExtensionSetup() {
        let defaults = UserDefaults.standard
        let hasShownSetupKey = "hasShownQuickLookExtensionGuide"

        guard !defaults.bool(forKey: hasShownSetupKey) else { return }

        // Mark as shown so we don't prompt again
        defaults.set(true, forKey: hasShownSetupKey)

        // Delay slightly to let the app fully launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.showExtensionSetupGuide()
        }
    }

    private func showExtensionSetupGuide() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("extension.setup.title", comment: "Extension setup guide title")
        alert.informativeText = NSLocalizedString("extension.setup.message", comment: "Extension setup guide message")
        alert.alertStyle = .informational
        alert.addButton(withTitle: NSLocalizedString("extension.setup.button.open", comment: "Open system settings button"))
        alert.addButton(withTitle: NSLocalizedString("extension.setup.button.later", comment: "Later button"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openQuickLookExtensionSettings()
        }
    }

    private func openQuickLookExtensionSettings() {
        // Open Extensions pane in System Settings (macOS 13+)
        if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") {
            NSWorkspace.shared.open(url)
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

    /// Forward Cmd-C / Cmd-A to the first responder without surfacing an Edit
    /// menu. AppKit normally needs a menu item bound to the keyEquivalent for
    /// the shortcut to dispatch — without one, the system beeps. This monitor
    /// intercepts the key event and sends the corresponding selector down the
    /// responder chain. If nothing handles it, we silently swallow the event
    /// so there's no beep.
    private func installKeyboardShortcutMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let chars = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            let selector: Selector?
            switch chars {
            case "c": selector = #selector(NSText.copy(_:))
            case "a": selector = #selector(NSResponder.selectAll(_:))
            default: selector = nil
            }
            guard let sel = selector else { return event }
            // Try to dispatch to the first responder. Returns false if no
            // responder along the chain handles the selector.
            if NSApp.sendAction(sel, to: nil, from: nil) {
                return nil  // consumed, prevent default beep
            }
            return event
        }
    }
}
