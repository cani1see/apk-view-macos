# ApkQuickLook (macOS)

macOS Quick Look preview + thumbnail for Android `.apk` files, ported from the
Windows [QuickLook.Plugin.ApkViewer](https://github.com/QL-Win/QuickLook.Plugin.ApkViewer).

## Architecture

```
HostApp.app  (declares UTI, holds everything, one-time activation)
 ├── PlugIns/
 │    ├── ApkPreview.appex        (QLPreviewingController, WKWebView HTML)
 │    │    └── XPCServices/ApkService.xpc
 │    └── ApkThumbnail.appex      (QLThumbnailProvider, PNG draw)
 │         └── XPCServices/ApkService.xpc
 └── App Group container: Library/Caches/ApkQuickLook/<sha>.json
```

Flow:

1. Finder invokes the preview/thumbnail extension with the APK URL.
2. Extension checks the App Group cache keyed by `sha256(path, size, mtime)`.
3. On miss, it opens an NSXPC connection to `ApkService.xpc` (embedded inside the .appex).
4. The service runs `aapt2 dump badging`, parses the output, unzips the best-density icon with `/usr/bin/unzip -p`, and returns a JSON `ApkInfo`.
5. Extension writes the result to the cache and renders HTML / draws the icon.

## Requirements

- macOS 13+
- Xcode 15+
- `$ANDROID_HOME` pointing to an Android SDK with `build-tools/*/aapt2`
  (falls back to `$ANDROID_SDK_ROOT` or `~/Library/Android/sdk`)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build

```bash
brew install xcodegen
xcodegen generate
open ApkQuickLook.xcodeproj
```

In Xcode:

1. Select each target → Signing & Capabilities → set your Team.
2. Make sure the App Group `group.com.example.ApkQuickLook` exists for your
   team (or change `APP_GROUP_ID` in `project.yml` + `AppGroup.swift` to a new id).
3. Build & Run the `ApkQuickLook` scheme once to register the extensions with
   Launch Services.

The first build runs `Scripts/setup-aapt.sh`, which copies `aapt2` from
`$ANDROID_HOME/build-tools/<highest>/aapt2` into
`ApkService/Resources/aapt2` and strips the quarantine bit.

## Verify

```bash
# Trigger a preview without Finder:
qlmanage -p /path/to/app.apk

# Refresh the extension registration:
qlmanage -r
qlmanage -r cache
pluginkit -m | grep ApkQuickLook
```

## Layout

```
Shared/                    model, parser, cache, XPC protocol, client
ApkService/                XPC service (aapt2 runner, zip icon extractor)
PreviewExtension/          QLPreviewingController + HTML template
ThumbnailExtension/        QLThumbnailProvider
HostApp/                   activation-only host app
Scripts/setup-aapt.sh      copies aapt2 from $ANDROID_HOME
project.yml                XcodeGen spec — source of truth
```

## Notes / limitations

- Only `aapt2` badging is used. If the APK has no launcher icon in its
  manifest the preview falls back to a generic SVG placeholder.
- The XPC service runs in an App Sandbox with `files.user-selected.read-only`,
  inheriting the Quick Look sandbox's access to the APK path. It shells out to
  the bundled `aapt2` and to `/usr/bin/unzip`, both of which are allowed.
- The cache key includes file size + mtime, so overwriting an APK in place
  correctly invalidates.
