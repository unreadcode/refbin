#!/usr/bin/env bash
# Builds Refbin for Apple silicon in Release and packages it as a styled drag-to-install DMG:
# dist/Refbin-<version>-arm64.dmg.
#
#   ./scripts/package_dmg.sh [version]
#
# version   Optional; must match CFBundleShortVersionString in project.yml (checked, not applied).
#
# Environment:
#   SIGN_IDENTITY   "Developer ID Application: …" to sign for distribution. Without it the app keeps
#                   Xcode's ad-hoc signature, which is fine for local testing only.
#   NOTARY_PROFILE  notarytool keychain profile (xcrun notarytool store-credentials). Needs
#                   SIGN_IDENTITY; the DMG is then notarized and stapled.
#   TITLEBAR_HEIGHT Finder title bar height used to size the window (default 28).
#   REFBIN_DMG_LAYOUT  auto (default), finder or skip. The styled window (background, icon
#                   positions) is laid out by Finder through AppleScript. auto tries it with a time
#                   limit and falls back to a plain window when Finder can't be reached (no desktop
#                   session, no automation permission), as on CI; finder makes that a failure;
#                   skip never asks Finder.
#   LAYOUT_TIMEOUT  Seconds to wait for Finder (default 60, or 90 when CI is set).
#
# Writes dist/Refbin-<version>-arm64.dmg and its checksum, dist/Refbin-<version>-arm64.dmg.sha256
# (shasum -a 256 format, so `shasum -a 256 -c` verifies it).
#
# Needs Xcode, XcodeGen, and permission for this terminal to control Finder (to lay out the window).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Refbin"
VOLUME_NAME="Refbin"
WORK="$ROOT/build/package"
DERIVED="$WORK/DerivedData"
STAGE="$WORK/stage"
DIST="$ROOT/dist"
# Window and icon geometry; must match Tools/DMG/RenderDMGBackground.swift.
WINDOW_W=660 WINDOW_H=420
APP_X=170 APP_Y=240 APPLICATIONS_X=490 APPLICATIONS_Y=240
ICON_SIZE=128
TITLEBAR_HEIGHT="${TITLEBAR_HEIGHT:-28}"
DMG_LAYOUT="${REFBIN_DMG_LAYOUT:-auto}"
if [[ -n "${CI:-}" ]]; then LAYOUT_TIMEOUT="${LAYOUT_TIMEOUT:-90}"; else LAYOUT_TIMEOUT="${LAYOUT_TIMEOUT:-60}"; fi

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }

# Runs a command, killing it after $1 seconds. Returns its status, or 124 on timeout.
run_with_timeout() {
    local seconds=$1 pid watcher status flag
    shift
    flag=$(mktemp -t refbin-timeout)
    rm -f "$flag"
    "$@" &
    pid=$!
    ( sleep "$seconds"; touch "$flag"; kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null ) &
    watcher=$!
    status=0
    wait "$pid" 2>/dev/null || status=$?
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
    if [[ -e "$flag" ]]; then
        rm -f "$flag"
        status=124
    fi
    return "$status"
}

[[ -n "${NOTARY_PROFILE:-}" && -z "${SIGN_IDENTITY:-}" ]] && fail "NOTARY_PROFILE needs SIGN_IDENTITY."
case "$DMG_LAYOUT" in auto|finder|skip) ;; *) fail "REFBIN_DMG_LAYOUT must be auto, finder or skip." ;; esac
for tool in xcodegen xcodebuild hdiutil ditto tiffutil iconutil codesign; do
    command -v "$tool" >/dev/null || fail "$tool not found."
done
[[ -e "/Volumes/$VOLUME_NAME" ]] && fail "/Volumes/$VOLUME_NAME is already mounted; eject it first."

# MARK: Build

step "Generating the Xcode project"
xcodegen generate --quiet

step "Building $APP_NAME (Release, arm64)"
rm -rf "$WORK"
mkdir -p "$WORK" "$DIST"
if ! xcodebuild -project Refbin.xcodeproj -scheme Refbin -configuration Release \
        -derivedDataPath "$DERIVED" -destination 'generic/platform=macOS' \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build >"$WORK/build.log" 2>&1; then
    grep -E "error:" "$WORK/build.log" | head -20 >&2 || tail -30 "$WORK/build.log" >&2
    fail "xcodebuild failed; full log: $WORK/build.log"
fi
warnings=$( { grep -E "warning:" "$WORK/build.log" || true; } | { grep -v appintents || true; } | sort -u | wc -l | tr -d ' ')
echo "built; $warnings warning(s); log: $WORK/build.log"

APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
[[ -d "$APP" ]] || fail "$APP not found."
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
if [[ -n "${1:-}" && "$1" != "$VERSION" ]]; then
    fail "asked for version $1 but the app is $VERSION; update CFBundleShortVersionString in project.yml."
fi

# MARK: Verify the bundle

step "Checking the bundle"
XPC="$APP/Contents/XPCServices/RefbinAnalyzer.xpc"
HELPER="$APP/Contents/Helpers/refbin-mcp"
[[ -x "$XPC/Contents/MacOS/RefbinAnalyzer" ]] || fail "RefbinAnalyzer.xpc is missing from the app."
[[ -x "$HELPER" ]] || fail "refbin-mcp is missing from Contents/Helpers."
for binary in "$APP/Contents/MacOS/$APP_NAME" "$XPC/Contents/MacOS/RefbinAnalyzer" "$HELPER"; do
    archs=$(lipo -archs "$binary")
    [[ "$archs" == "arm64" ]] || fail "${binary#"$APP/"} is '$archs', expected arm64."
    echo "  arm64  ${binary#"$APP/"}"
done

# Signed code, innermost first: nested code must be signed before what contains it.
COMPONENTS=("$HELPER" "$XPC" "$APP")
entitlements_of() { codesign -d --entitlements - --xml "$1" 2>/dev/null || true; }
for component in "${COMPONENTS[@]}"; do
    entitlements_of "$component" >"$WORK/$(basename "$component").entitlements.before"
done

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    step "Signing with $SIGN_IDENTITY"
    for component in "${COMPONENTS[@]}"; do
        codesign --force --timestamp --options runtime \
            --preserve-metadata=identifier,entitlements,flags \
            --sign "$SIGN_IDENTITY" "$component"
    done
fi

for component in "${COMPONENTS[@]}"; do
    name=$(basename "$component")
    codesign --verify --strict --verbose=1 "$component" 2>/dev/null || fail "codesign verification failed for $name."
    entitlements_of "$component" >"$WORK/$name.entitlements.after"
    cmp -s "$WORK/$name.entitlements.before" "$WORK/$name.entitlements.after" \
        || fail "entitlements of $name changed while signing."
    flags=$(codesign -dv "$component" 2>&1 | sed -n 's/^CodeDirectory.*flags=\([^ ]*\).*/\1/p')
    [[ "$flags" == *runtime* ]] || fail "$name is not signed with the hardened runtime ($flags)."
    # Xcode adds get-task-allow for debugging; notarization rejects it.
    grep -q "get-task-allow" "$WORK/$name.entitlements.after" && fail "$name carries get-task-allow."
    if [[ -n "${SIGN_IDENTITY:-}" ]] && grep -q "com.apple.application-identifier" "$WORK/$name.entitlements.after"; then
        echo "  warning: $name has com.apple.application-identifier; without a provisioning profile a"
        echo "           Developer ID build may refuse to launch. Run it once before publishing."
    fi
    count=$(grep -c "<key>" "$WORK/$name.entitlements.after" || true)
    echo "  signed  $name  flags=$flags  entitlements=$count"
done
codesign --verify --deep --strict "$APP" || fail "deep codesign verification failed."
echo "  codesign --verify --deep --strict: ok"

# MARK: Stage the volume

step "Staging the volume"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

swift Tools/DMG/RenderDMGBackground.swift "$WORK/background" Resources/Assets.xcassets/AppIcon.appiconset "$VERSION" >/dev/null
tiffutil -cathidpicheck "$WORK/background/background.png" "$WORK/background/background@2x.png" \
    -out "$STAGE/.background/background.tiff" 2>/dev/null
echo "  background.tiff (660×420 pt, 1x + 2x)"

mkdir -p "$WORK/VolumeIcon.iconset"
cp Resources/Assets.xcassets/AppIcon.appiconset/icon_*.png "$WORK/VolumeIcon.iconset/"
iconutil -c icns "$WORK/VolumeIcon.iconset" -o "$WORK/VolumeIcon.icns"
echo "  VolumeIcon.icns"

# MARK: Lay out the window on a read-write image

step "Laying out the Finder window"
RW_DMG="$WORK/$APP_NAME-rw.dmg"
size_mb=$(( $(du -sm "$STAGE" | cut -f1) + 32 ))
hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -size "${size_mb}m" "$RW_DMG"

# hdiutil attach is deprecated in macOS 26 in favour of diskutil image, which macOS 14 lacks.
DEVICE=$(hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen 2> >(grep -v "deprecated" >&2) | awk '/Apple_HFS/ {print $1}')
MOUNT="/Volumes/$VOLUME_NAME"
detach() {
    [[ -n "${DEVICE:-}" ]] || return 0
    for _ in 1 2 3 4 5; do
        hdiutil detach "$DEVICE" -quiet && { DEVICE=""; return 0; }
        sleep 2
    done
    hdiutil detach "$DEVICE" -force -quiet || true
    DEVICE=""
}
trap detach EXIT
[[ -d "$MOUNT" ]] || fail "the image did not mount at $MOUNT."

left=200 top=120
cat >"$WORK/layout.applescript" <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        set bounds of container window to {$left, $top, $((left + WINDOW_W)), $((top + WINDOW_H + TITLEBAR_HEIGHT))}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to $ICON_SIZE
        set text size of viewOptions to 13
        set label position of viewOptions to bottom
        set shows item info of viewOptions to false
        set shows icon preview of viewOptions to false
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "$APP_NAME.app" of container window to {$APP_X, $APP_Y}
        set position of item "Applications" of container window to {$APPLICATIONS_X, $APPLICATIONS_Y}
        -- Out of sight for anyone who shows hidden files.
        repeat with hiddenRef in {".background", ".fseventsd", ".Trashes"}
            try
                set position of item (contents of hiddenRef) of container window to {$((WINDOW_W + 200)), $((WINDOW_H + 200))}
            end try
        end repeat
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT

# Finder writes .DS_Store lazily: wait until it exists and stops changing.
wait_for_ds_store() {
    local previous="" current
    for _ in $(seq 1 30); do
        current=$(stat -f '%z %m' "$MOUNT/.DS_Store" 2>/dev/null || true)
        [[ -n "$current" && "$current" == "$previous" ]] && return 0
        previous="$current"
        sleep 1
    done
    [[ -f "$MOUNT/.DS_Store" ]]
}

laid_out=false
if [[ "$DMG_LAYOUT" == skip ]]; then
    echo "  skipped (REFBIN_DMG_LAYOUT=skip): plain window"
elif [[ "$(launchctl managername 2>/dev/null || true)" != "Aqua" && "$DMG_LAYOUT" == auto ]]; then
    warn "no desktop session (launchctl managername is not Aqua); the window keeps the plain layout."
elif run_with_timeout "$LAYOUT_TIMEOUT" osascript "$WORK/layout.applescript" && wait_for_ds_store; then
    laid_out=true
    echo "  .DS_Store written ($(stat -f %z "$MOUNT/.DS_Store") bytes)"
else
    [[ "$DMG_LAYOUT" == finder ]] && fail "Finder did not lay out the window; allow this terminal to control Finder and retry."
    warn "Finder did not lay out the window within ${LAYOUT_TIMEOUT}s; the window keeps the plain layout."
    # Whatever Finder half-wrote would show a broken window; start from a clean slate.
    rm -f "$MOUNT/.DS_Store"
    osascript -e "tell application \"Finder\" to close (every window whose name is \"$VOLUME_NAME\")" >/dev/null 2>&1 &
fi

# The volume icon goes in after Finder is done with the window, which otherwise drops it.
ditto "$WORK/VolumeIcon.icns" "$MOUNT/.VolumeIcon.icns"
if xcrun --find SetFile >/dev/null 2>&1; then
    xcrun SetFile -a V "$MOUNT/.VolumeIcon.icns"
    xcrun SetFile -a C "$MOUNT"
    echo "  volume icon set"
else
    echo "  SetFile not found; the volume keeps the generic disk icon."
fi

rm -rf "$MOUNT/.fseventsd"
chmod -Rf go-w "$MOUNT" 2>/dev/null || true
sync
detach
trap - EXIT

# MARK: Compress

step "Compressing"
OUTPUT="$DIST/$APP_NAME-$VERSION-arm64.dmg"
rm -f "$OUTPUT"
hdiutil convert -quiet "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT"
rm -f "$RW_DMG"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    step "Signing the disk image"
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$OUTPUT"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    step "Notarizing"
    xcrun notarytool submit "$OUTPUT" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUTPUT"
    spctl --assess --type open --context context:primary-signature --verbose "$OUTPUT"
fi
hdiutil verify -quiet "$OUTPUT"

( cd "$DIST" && shasum -a 256 "$(basename "$OUTPUT")" >"$(basename "$OUTPUT").sha256" )

step "Done"
echo "  $OUTPUT"
echo "  size    $(du -h "$OUTPUT" | cut -f1 | tr -d ' ')  ($(stat -f %z "$OUTPUT") bytes)"
echo "  sha256  $(cut -d' ' -f1 "$OUTPUT.sha256")  ($(basename "$OUTPUT").sha256)"
$laid_out || echo "  note: plain window layout (Finder was not used); the DMG installs the same way."
[[ -z "${SIGN_IDENTITY:-}" ]] && echo "  note: ad-hoc signed; set SIGN_IDENTITY and NOTARY_PROFILE for a public release."
exit 0
