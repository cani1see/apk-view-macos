#!/bin/bash

# Script to convert SVG to macOS .icns icon
# Usage: ./svg_to_icns.sh input.svg output.icns

# Ensure homebrew tools (rsvg-convert) are discoverable when run from Xcode.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

set -e

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 input.svg output.icns"
    exit 1
fi

INPUT_SVG="$1"
OUTPUT_ICNS="$2"

if [ ! -f "$INPUT_SVG" ]; then
    echo "Error: Input SVG file not found: $INPUT_SVG"
    exit 1
fi

# Create temporary iconset directory
ICONSET_DIR=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET_DIR"

echo "Converting SVG to PNG at various sizes..."

# Generate PNG files at all required sizes for macOS icons
# Using rsvg-convert (from librsvg) or sips (built-in macOS tool)

# Check if rsvg-convert is available (better quality)
if command -v rsvg-convert &> /dev/null; then
    CONVERTER="rsvg"
    echo "Using rsvg-convert for conversion"
elif command -v qlmanage &> /dev/null; then
    CONVERTER="qlmanage"
    echo "Using qlmanage for conversion"
else
    CONVERTER="sips"
    echo "Using sips for conversion"
fi

# Function to convert SVG to PNG at specific size
convert_size() {
    local size=$1
    local output=$2

    if [ "$CONVERTER" = "rsvg" ]; then
        rsvg-convert -w $size -h $size "$INPUT_SVG" -o "$output"
    elif [ "$CONVERTER" = "qlmanage" ]; then
        # Use qlmanage to render SVG, then resize with sips
        qlmanage -t -s $size -o "$(dirname "$output")" "$INPUT_SVG" > /dev/null 2>&1
        # qlmanage creates filename.svg.png, rename it
        mv "$(dirname "$output")/$(basename "$INPUT_SVG").png" "$output" 2>/dev/null || true
        sips -z $size $size "$output" --out "$output" > /dev/null 2>&1
    else
        # Fallback to sips (may have quality issues with SVG)
        sips -s format png "$INPUT_SVG" --out "$output" > /dev/null 2>&1
        sips -z $size $size "$output" --out "$output" > /dev/null 2>&1
    fi

    echo "  Generated: $(basename "$output") (${size}x${size})"
}

# Generate all required icon sizes
convert_size 16 "$ICONSET_DIR/icon_16x16.png"
convert_size 32 "$ICONSET_DIR/icon_16x16@2x.png"
convert_size 32 "$ICONSET_DIR/icon_32x32.png"
convert_size 64 "$ICONSET_DIR/icon_32x32@2x.png"
convert_size 128 "$ICONSET_DIR/icon_128x128.png"
convert_size 256 "$ICONSET_DIR/icon_128x128@2x.png"
convert_size 256 "$ICONSET_DIR/icon_256x256.png"
convert_size 512 "$ICONSET_DIR/icon_256x256@2x.png"
convert_size 512 "$ICONSET_DIR/icon_512x512.png"
convert_size 1024 "$ICONSET_DIR/icon_512x512@2x.png"

echo "Converting iconset to .icns..."
iconutil -c icns "$ICONSET_DIR" -o "$OUTPUT_ICNS"

# Clean up
rm -rf "$(dirname "$ICONSET_DIR")"

echo "✓ Successfully created: $OUTPUT_ICNS"
ls -lh "$OUTPUT_ICNS"
