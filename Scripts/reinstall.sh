#!/usr/bin/env bash
# Install & reload the ApkQuickLook extension, then tail the debug log.
#
# Usage:
#   Scripts/reinstall.sh              # build + install + reload + tail log
#   Scripts/reinstall.sh --no-build    # skip xcodebuild (use existing DerivedData)
#   Scripts/reinstall.sh --no-tail     # don't tail log at the end
#   Scripts/reinstall.sh --preview FILE.apk   # also run qlmanage -p on FILE
#
# Notes:
#   - Requires the project to already be generated (run `xcodegen generate` once).
#   - Copies the built .app to /Applications so Launch Services trusts it.
#   - Clears the App Group cache so the previous error doesn't stick.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

PROJECT="ApkQuickLook.xcodeproj"
SCHEME="ApkQuickLook"
CONFIG="Debug"
APP_NAME="ApkQuickLook.app"
APP_GROUP_ID="group.com.example.ApkQuickLook"
LS_REG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
GROUP_DIR="$HOME/Library/Group Containers/$APP_GROUP_ID"
LOG_FILE="$GROUP_DIR/Library/Caches/ApkQuickLook/debug.log"
TMP_LOG="/tmp/apkquicklook.log"

do_build=1
do_tail=1
preview_file=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-build) do_build=0; shift ;;
    --no-tail)  do_tail=0;  shift ;;
    --preview)  preview_file="${2:?missing path}"; shift 2 ;;
    -h|--help)
      sed -n '2,16p' "$0"; exit 0 ;;
    *)
      echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

log() { printf '\033[1;34m==> %s\033[0m\n' "$*"; }

if [[ $do_build -eq 1 ]]; then
  log "Ensuring aapt2 is staged before generating project"
  "$SCRIPT_DIR/setup-aapt.sh" "$ROOT/ApkQuickLook/Service/Resources" >/dev/null

  log "Generating Xcode project"
  xcodegen generate >/dev/null

  log "Building $SCHEME ($CONFIG)"
  xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIG" \
    -destination 'platform=macOS' \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY=- \
    CODE_SIGNING_REQUIRED=YES \
    CODE_SIGNING_ALLOWED=YES \
    build >/tmp/apkql-build.log 2>&1 || {
      tail -60 /tmp/apkql-build.log >&2
      echo "build failed; see /tmp/apkql-build.log" >&2
      exit 1
    }
fi

log "Locating built app"
BUILT_APP=$(
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIG" \
    -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}'
)
SRC_APP="$BUILT_APP/$APP_NAME"
[[ -d "$SRC_APP" ]] || { echo "built app not found at $SRC_APP" >&2; exit 1; }

log "Installing to /Applications"
rm -rf "/Applications/$APP_NAME"
cp -R "$SRC_APP" "/Applications/"

log "Re-registering with Launch Services"
"$LS_REG" -f -R "/Applications/$APP_NAME" >/dev/null

log "Refreshing Quick Look"
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

log "Restarting Finder"
killall Finder >/dev/null 2>&1 || true

log "Clearing App Group cache"
rm -rf "$GROUP_DIR/Library/Caches/ApkQuickLook"
mkdir -p "$(dirname "$LOG_FILE")"
: > "$LOG_FILE"
: > "$TMP_LOG"

log "Current default handler for .apk"
swift - <<'SWIFT' || true
import CoreServices
import Foundation
let uti: CFString = "com.google.android.package-archive" as NSString
if let h = LSCopyDefaultRoleHandlerForContentType(uti, .viewer)?.takeRetainedValue() {
    print("  \(h)")
} else {
    print("  (none)")
}
SWIFT

log "Launching app once so extensions get registered"
open -g -a "/Applications/$APP_NAME"
# LS scans embedded plug-ins asynchronously; give it a beat.
sleep 2

log "Preview extensions registered:"
pattern='com\.example\.ApkQuickLook\.(Preview|Thumbnail)'
found=$(pluginkit -m -v 2>/dev/null | grep -E "$pattern" || true)
if [[ -z "$found" ]]; then
  echo "  (not registered yet — forcing pluginkit -a)"
  pluginkit -a "/Applications/$APP_NAME/Contents/PlugIns/ApkPreview.appex"   >/dev/null 2>&1 || true
  pluginkit -a "/Applications/$APP_NAME/Contents/PlugIns/ApkThumbnail.appex" >/dev/null 2>&1 || true
  sleep 1
  found=$(pluginkit -m -v 2>/dev/null | grep -E "$pattern" || true)
fi
if [[ -z "$found" ]]; then
  echo "  (still none; dumping anything ApkQuickLook-ish pluginkit knows about)"
  pluginkit -m -v 2>/dev/null | grep -i apkquicklook || echo "  (nothing — check Console.app for pluginkit errors)"
else
  echo "$found"
fi

if [[ -n "$preview_file" ]]; then
  log "Testing preview generator for $preview_file"
  qlmanage -p "$preview_file" 2>&1 | head -30 || true
fi

if [[ $do_tail -eq 1 ]]; then
  log "Tailing $TMP_LOG + log stream  (Ctrl+C to stop)"
  echo "  (service writes to $TMP_LOG; preview is sandboxed so only log stream catches it)"
  touch "$TMP_LOG"
  tail -F "$TMP_LOG" 2>/dev/null &
  tail_pid=$!
  trap 'kill $tail_pid 2>/dev/null || true' EXIT
  exec log stream --style compact \
    --predicate 'subsystem == "com.example.ApkQuickLook"'
fi
