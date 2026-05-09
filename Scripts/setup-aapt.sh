#!/usr/bin/env bash
# Copies aapt2 from $ANDROID_HOME into the given destination directory.
# Usage: setup-aapt.sh <dest-dir>
set -euo pipefail

DEST="${1:?missing destination directory}"
mkdir -p "$DEST"

if [[ -z "${ANDROID_HOME:-}" ]]; then
  # Fall back to ANDROID_SDK_ROOT or the common default install location.
  if [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then
    ANDROID_HOME="$ANDROID_SDK_ROOT"
  elif [[ -d "$HOME/Library/Android/sdk" ]]; then
    ANDROID_HOME="$HOME/Library/Android/sdk"
  else
    echo "setup-aapt.sh: ANDROID_HOME is not set and no SDK found" >&2
    exit 1
  fi
fi

BT="$ANDROID_HOME/build-tools"
if [[ ! -d "$BT" ]]; then
  echo "setup-aapt.sh: $BT does not exist" >&2
  exit 1
fi

# Pick the highest-versioned build-tools dir containing aapt2.
VERSION_DIR=""
while IFS= read -r dir; do
  if [[ -x "$dir/aapt2" ]]; then
    VERSION_DIR="$dir"
  fi
done < <(ls -d "$BT"/*/ 2>/dev/null | sort -V)

if [[ -z "$VERSION_DIR" ]]; then
  echo "setup-aapt.sh: no aapt2 found under $BT" >&2
  exit 1
fi

SRC="$VERSION_DIR/aapt2"
DST="$DEST/aapt2"

# Skip copy if source and destination are identical.
if [[ -f "$DST" ]]; then
  SRC_SUM=$(shasum -a 256 "$SRC" | awk '{print $1}')
  DST_SUM=$(shasum -a 256 "$DST" | awk '{print $1}')
  if [[ "$SRC_SUM" == "$DST_SUM" ]]; then
    exit 0
  fi
fi

cp "$SRC" "$DST"
chmod +x "$DST"
xattr -d com.apple.quarantine "$DST" 2>/dev/null || true
# Re-sign ad-hoc so Xcode's nested-bundle signing doesn't reject it.
codesign --force --sign - "$DST" >/dev/null 2>&1 || true
echo "setup-aapt.sh: copied $SRC -> $DST"
