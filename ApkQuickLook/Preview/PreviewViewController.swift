import Cocoa
import Quartz

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var iconView: NSImageView!
    private var titleLabel: NSTextField!
    private var packageLabel: NSTextField!
    private var bodyLabel: NSTextField!
    private var permissionsLabel: NSTextField!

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
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        v.wantsLayer = true

        iconView = NSImageView(frame: .zero)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 18
        iconView.layer?.masksToBounds = true

        titleLabel = NSTextField(wrappingLabelWithString: "(loading)")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
        titleLabel.maximumNumberOfLines = 1
        titleLabel.isSelectable = true

        packageLabel = NSTextField(wrappingLabelWithString: "")
        packageLabel.translatesAutoresizingMaskIntoConstraints = false
        packageLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        packageLabel.textColor = .secondaryLabelColor
        packageLabel.isSelectable = true

        let hdrText = NSStackView(views: [titleLabel, packageLabel])
        hdrText.translatesAutoresizingMaskIntoConstraints = false
        hdrText.orientation = .vertical
        hdrText.alignment = .leading
        hdrText.spacing = 4

        let header = NSStackView(views: [iconView, hdrText])
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 16

        bodyLabel = NSTextField(wrappingLabelWithString: "")
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        bodyLabel.isSelectable = true

        let permsHeader = NSTextField(labelWithString: "PERMISSIONS")
        permsHeader.translatesAutoresizingMaskIntoConstraints = false
        permsHeader.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        permsHeader.textColor = .secondaryLabelColor

        permissionsLabel = NSTextField(wrappingLabelWithString: "")
        permissionsLabel.translatesAutoresizingMaskIntoConstraints = false
        permissionsLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        permissionsLabel.textColor = .labelColor
        permissionsLabel.isSelectable = true

        let permsScroll = NSScrollView()
        permsScroll.translatesAutoresizingMaskIntoConstraints = false
        permsScroll.hasVerticalScroller = true
        permsScroll.drawsBackground = false
        permsScroll.documentView = permissionsLabel
        permsScroll.contentView.documentView = permissionsLabel

        let stack = NSStackView(views: [header, bodyLabel, permsHeader, permsScroll])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)

        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            stack.topAnchor.constraint(equalTo: v.topAnchor),
            stack.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 96),
            iconView.heightAnchor.constraint(equalToConstant: 96),
            permsScroll.widthAnchor.constraint(equalTo: stack.widthAnchor,
                                               constant: -stack.edgeInsets.left - stack.edgeInsets.right),
            permsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            permissionsLabel.widthAnchor.constraint(equalTo: permsScroll.widthAnchor),
        ])

        self.view = v
    }

    func preparePreviewOfFile(at url: URL) async throws {
        Log.write("preview.preparePreviewOfFile \(url.path)")
        do {
            let info = try await ApkXPCClient.fetchInfo(for: url)
            await MainActor.run { self.apply(info: info) }
        } catch {
            Log.write("preview error \(error)")
            await MainActor.run {
                self.titleLabel.stringValue = "Can not load package"
                self.packageLabel.stringValue = ""
                self.bodyLabel.stringValue = String(describing: error)
                self.permissionsLabel.stringValue = ""
                self.iconView.image = nil
            }
            // do not rethrow - QL would replace our view with the default one
        }
    }

    private func apply(info: ApkInfo) {
        titleLabel.stringValue = info.appName.isEmpty ? "(unknown)" : info.appName
        packageLabel.stringValue = info.packageName

        if let b64 = info.iconPNGBase64,
           let data = Data(base64Encoded: b64),
           let image = NSImage(data: data) {
            iconView.image = image
            iconView.contentTintColor = nil
        } else {
            let cfg = NSImage.SymbolConfiguration(pointSize: 72, weight: .regular)
            iconView.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                     accessibilityDescription: "Icon unavailable")?
                .withSymbolConfiguration(cfg)
            iconView.contentTintColor = .systemYellow
        }

        var lines: [String] = []
        lines.append("Version    \(info.versionName) (\(info.versionCode))")
        lines.append("Min SDK    \(info.minSDK)")
        lines.append("Target SDK \(info.targetSDK)")
        lines.append("Size       \(info.packageSize.prettySize(2))")
        if !info.supportedABIs.isEmpty {
            lines.append("ABIs       \(info.supportedABIs.joined(separator: ", "))")
        }
        if !info.supportScreens.isEmpty {
            lines.append("Screens    \(info.supportScreens.joined(separator: ", "))")
        }
        bodyLabel.stringValue = lines.joined(separator: "\n")

        if info.permissions.isEmpty {
            permissionsLabel.stringValue = "(no permissions requested)"
            permissionsLabel.textColor = .secondaryLabelColor
        } else {
            permissionsLabel.stringValue = info.permissions.joined(separator: "\n")
            permissionsLabel.textColor = .labelColor
        }
    }
}
