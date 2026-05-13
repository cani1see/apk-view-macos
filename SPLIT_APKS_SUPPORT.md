# Split APKs 和 AAB 支持设计

## 文件格式概述

### 1. XAPK (APKPure)
- **容器**: ZIP
- **主 APK**: `{package}.apk` 或 `base.apk`
- **元数据**: `manifest.json`
- **图标**: 在 manifest 中指定或在主 APK 中
- **Split APKs**: `config.{lang}.apk`, `config.{dpi}.apk`

### 2. APKS (SAI - Split APKs Installer)
- **容器**: ZIP
- **主 APK**: `base.apk`
- **元数据**: `meta.sai_v2.json`
- **图标**: `icon.png` (独立文件)
- **Split APKs**: `split_config.{lang}.apk`, `split_config.{dpi}.apk`

### 3. APKM (APKMirror)
- **容器**: ZIP
- **主 APK**: `base.apk`
- **元数据**: `info.json`
- **图标**: `icon.png` (独立文件)
- **Split APKs**: `split_config.{arch}.apk`, `split_config.{lang}.apk`, `split_config.{dpi}.apk`

### 4. AAB (Android App Bundle)
- **容器**: ZIP
- **结构**: 模块化 (base/, feature modules/)
- **元数据**: `BundleConfig.pb` (protobuf)
- **Manifest**: `base/manifest/AndroidManifest.xml` (binary XML)
- **资源**: `base/res/`, `base/dex/`, `base/lib/`
- **注意**: 不是直接可安装格式，需要 bundletool 转换

## 实现策略

### 阶段 1: Split APKs 支持 (XAPK, APKS, APKM)

#### 1.1 文件类型识别
```swift
enum SplitApkFormat {
    case xapk    // manifest.json
    case apks    // meta.sai_v2.json
    case apkm    // info.json
    case unknown
}
```

#### 1.2 解析流程
1. 检测 ZIP 文件，读取根目录文件列表
2. 根据元数据文件识别格式
3. 优先读取元数据文件获取信息
4. 如果元数据不完整，回退到解析 base.apk

#### 1.3 图标提取优先级
1. **APKS/APKM**: 直接读取 `icon.png`
2. **XAPK**: 检查 manifest.json 中的 icon 字段
3. **回退**: 从 base.apk 中提取图标

#### 1.4 信息提取
- **包名/版本**: 优先从元数据文件读取
- **权限**: XAPK 的 manifest.json 包含完整权限列表
- **架构/语言/DPI**: 从 split APK 文件名推断
- **总大小**: 所有 APK 文件大小之和

### 阶段 2: AAB 支持

#### 2.1 挑战
- Binary XML 需要解析 (AndroidManifest.xml)
- Protobuf 格式 (BundleConfig.pb)
- 不包含直接可用的图标文件
- 需要从 base/res/ 中提取资源

#### 2.2 简化方案
- 使用 aapt2 dump 命令解析 base 模块
- 提取 base/manifest/AndroidManifest.xml 并用 aapt2 解析
- 从 base/res/ 中提取图标资源

#### 2.3 完整方案 (可选)
- 集成 bundletool 生成 universal APK
- 解析生成的 APK

## 实现计划

### Step 1: 添加 UTI 类型声明
```xml
<key>UTImportedTypeDeclarations</key>
<array>
    <!-- XAPK -->
    <dict>
        <key>UTTypeIdentifier</key>
        <string>com.apkpure.xapk</string>
        <key>UTTypeConformsTo</key>
        <array>
            <string>public.data</string>
            <string>public.archive</string>
        </array>
        <key>UTTypeTagSpecification</key>
        <dict>
            <key>public.filename-extension</key>
            <array><string>xapk</string></array>
        </dict>
    </dict>
    <!-- APKS -->
    <dict>
        <key>UTTypeIdentifier</key>
        <string>com.sai.apks</string>
        ...
    </dict>
    <!-- APKM -->
    <dict>
        <key>UTTypeIdentifier</key>
        <string>com.apkmirror.apkm</string>
        ...
    </dict>
    <!-- AAB -->
    <dict>
        <key>UTTypeIdentifier</key>
        <string>com.google.android.app-bundle</string>
        ...
    </dict>
</array>
```

### Step 2: 创建 SplitApkParser
```swift
struct SplitApkParser {
    static func parse(at url: URL) throws -> ApkInfo
    static func detectFormat(zipEntries: [String]) -> SplitApkFormat
    static func extractIcon(from zip: URL, format: SplitApkFormat) -> Data?
    static func parseMetadata(from zip: URL, format: SplitApkFormat) -> [String: Any]?
}
```

### Step 3: 扩展 ApkParseEngine
- 在 `parseProgressively()` 中检测文件类型
- 如果是 split APKs，调用 SplitApkParser
- 如果是 AAB，调用 AabParser

### Step 4: 测试
- 测试 XAPK 文件
- 测试 APKS 文件
- 测试 APKM 文件
- 测试 AAB 文件

## 优先级

1. **高优先级**: APKS, APKM (有独立 icon.png，元数据完整)
2. **中优先级**: XAPK (需要解析 manifest.json)
3. **低优先级**: AAB (复杂度高，需要额外工具)

## 注意事项

1. **性能**: Split APKs 文件可能很大 (100MB+)，避免一次性读取所有内容
2. **缓存**: 缓存键需要包含文件类型和修改时间
3. **错误处理**: 元数据损坏时回退到解析 base.apk
4. **兼容性**: 保持对单个 APK 文件的支持
