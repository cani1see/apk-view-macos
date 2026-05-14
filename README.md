# ApkQuickLook (macOS)

macOS Quick Look preview + thumbnail for Android `.apk`, `.apks`, `.apkm`, and `.xapk` files.

![Preview screenshot](https://img.shields.io/badge/macOS-13%2B-blue)

## Features

- Quick Look preview (press Space in Finder) showing app name, icon, version, SDK, ABIs, permissions
- Finder thumbnails using the APK's launcher icon
- Supports standard `.apk` files and split APK bundles (`.apks`, `.apkm`, `.xapk`)
- Adaptive icon rendering (vector drawable + color/bitmap layers composited with rounded-rect mask)
- Tolerant parsing for obfuscated APKs (mangled resource tables, renamed types, missing extensions)
- Fast path: reads icon directly from ZIP + resources.arsc without shelling out to aapt2
- First-launch guide to enable the QuickLook extension (localized: English / 简体中文)

## Supported Formats

| Extension | Format | Source |
|-----------|--------|--------|
| `.apk` | Standard Android package | — |
| `.apks` | Split APKs (SAI) | [SAI](https://github.com/nicholasgasior/sai) |
| `.apkm` | Split APKs (APKMirror) | [APKMirror](https://apkmirror.com) |
| `.xapk` | Split APKs (APKPure) | [APKPure](https://apkpure.com) |

## Architecture

```
ApkQuickLook.app  (host app, declares UTIs, file associations)
 ├── PlugIns/
 │    ├── ApkPreview.appex        (QLPreviewingController → HTML preview)
 │    │    └── XPCServices/ApkService.xpc
 │    └── ApkThumbnail.appex      (QLThumbnailProvider → icon PNG)
 │         └── XPCServices/ApkService.xpc
 └── App Group: group.ml.craz.ApkQuickLook
      └── Library/Caches/ApkQuickLook/<sha>.json
```

### Icon Resolution Pipeline

```
1. Fast path (no aapt2):
   BinaryManifestParser → ResourceTableParser → ZipReader → PNG/WebP/JPEG

2. aapt2 path (fallback):
   aapt2 dump badging → IconResolver → resolveIconEntry (bitmap)
                                      → resolveAdaptiveIconLayers (vector/color composite)
                                      → resolveStandaloneVector (single vector drawable)

3. resources.arsc fallback (obfuscated APKs):
   ResourceTableParser.resolve() with TYPE_REFERENCE chain following
```

### Split APK Parsing

For `.apks`/`.apkm`/`.xapk` containers:
1. Read JSON manifest from the outer ZIP (`meta.sai_v2.json` / `info.json` / `manifest.json`)
2. Extract `icon.png` directly from the container (if present)
3. Fall back to extracting `base.apk` to a temp file and running the full APK parse pipeline

## Requirements

- macOS 13+
- Xcode 15+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- [librsvg](https://wiki.gnome.org/Projects/LibRsvg) (for icon generation): `brew install librsvg`
- Android SDK with `build-tools/*/aapt2` (optional, used as fallback)

## Build

```bash
brew install xcodegen librsvg
xcodegen generate
xcodebuild -scheme ApkQuickLook -configuration Release build
```

Or open in Xcode:

```bash
xcodegen generate
open ApkQuickLook.xcodeproj
```

### Install

```bash
cp -R ~/Library/Developer/Xcode/DerivedData/ApkQuickLook-*/Build/Products/Release/ApkQuickLook.app /Applications/
```

The first build:
- Runs `Scripts/svg_to_icns.sh` to generate `AppIcon.icns` from `Scripts/AppIcon.svg`
- Runs `Scripts/setup-aapt.sh` to copy `aapt2` from `$ANDROID_HOME`

### Enable Extensions

After installing, launch the app once. A dialog will guide you to:
1. Open System Settings → Extensions → Quick Look
2. Enable "APK Preview" and "APK Thumbnail"

## Verify

```bash
# Preview without Finder:
qlmanage -p /path/to/app.apk

# Refresh extension registration:
qlmanage -r && qlmanage -r cache
```

## Project Layout

```
ApkQuickLook/
├── App/                     Host app (window, menu, first-launch guide)
│   ├── en.lproj/            English localization
│   ├── zh-Hans.lproj/       Chinese localization
│   └── AppIcon.icns         Generated from Scripts/AppIcon.svg
├── Preview/                 QLPreviewingController (HTML + native)
├── Thumbnail/               QLThumbnailProvider
├── Service/                 XPC service (aapt2 runner)
└── Shared/                  Core parsing logic
    ├── ApkParseEngine.swift       Orchestration (cache → parse → icon)
    ├── ApkParser.swift            aapt2 badging output parser
    ├── BinaryManifestParser.swift Tolerant binary XML manifest parser
    ├── ResourceTableParser.swift  Tolerant resources.arsc parser
    ├── IconExtractor.swift        Icon extraction pipeline
    ├── IconResolver.swift         Resource ID → file path resolution
    ├── AdaptiveIconCompositor.swift  Adaptive icon layer compositing
    ├── VectorDrawableParser.swift    Android vector drawable → model
    ├── VectorDrawableRenderer.swift  Model → CGImage (SVG path rendering)
    ├── SplitApkParser.swift       APKS/APKM/XAPK container parser
    ├── ZipReader.swift            Minimal ZIP reader (central directory)
    └── PreviewHTML.swift          HTML template for preview
Scripts/
├── AppIcon.svg              App icon source (Android robot + APK text)
├── svg_to_icns.sh           SVG → .icns conversion (uses rsvg-convert)
├── setup-aapt.sh            Copies aapt2 from Android SDK
└── reinstall.sh             Build + install helper
project.yml                  XcodeGen spec (source of truth)
```

## Bundle Identifiers

| Target | Bundle ID |
|--------|-----------|
| Host App | `ml.craz.ApkQuickLook` |
| Preview Extension | `ml.craz.ApkQuickLook.Preview` |
| Thumbnail Extension | `ml.craz.ApkQuickLook.Thumbnail` |
| XPC Service | `ml.craz.ApkQuickLook.Service` |
| App Group | `group.ml.craz.ApkQuickLook` |

## Notes

- The fast path (ZIP random read + resources.arsc parsing) handles most APKs without invoking aapt2, significantly improving performance on large files (e.g., 282MB APK: ~4s vs ~26s with aapt2).
- Adaptive icons are composited at 432px canvas, cropped to the 72dp visible area (288px output), matching the visual density of traditional pre-baked icons.
- The resources.arsc parser follows `TYPE_REFERENCE` chains (up to 4 levels) and handles obfuscated resource tables where type names are renamed or file paths are mangled.
- Cache keys include `sha256(path + size + mtime)`, so modifying an APK in place correctly invalidates.
- The XPC service runs unsandboxed to allow aapt2 execution; the extensions themselves are sandboxed.
