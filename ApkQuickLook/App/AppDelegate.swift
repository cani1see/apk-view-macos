import Cocoa

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false)
        window.title = "ApkQuickLook"
        window.center()

        let label = NSTextField(wrappingLabelWithString: """
        APK Quick Look is installed.

        1. Finder will now preview .apk files (press Space on a file).
        2. Finder icons will show the app's launcher icon.

        If previews don't appear immediately, run:
            qlmanage -r
            qlmanage -r cache
        """)
        label.frame = frame.insetBy(dx: 24, dy: 24)
        label.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(label)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
