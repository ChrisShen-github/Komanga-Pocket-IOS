#!/bin/bash
set -eu
cd "$1"

printf 'Mac workspace: %s\n' "$PWD"
printf 'macOS: '
/usr/bin/sw_vers -productVersion
printf 'Architecture: '
/usr/bin/uname -m

developer_dir=${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p 2>/dev/null || true)}
if [ -z "$developer_dir" ] || [ ! -x "$developer_dir/usr/bin/xcodebuild" ]; then
    developer_dir=''
    for app in /Applications/Xcode.app "$HOME"/Desktop/Xcode.app /Applications/Xcode*.app "$HOME"/Applications/Xcode*.app; do
        if [ -x "$app/Contents/Developer/usr/bin/xcodebuild" ]; then
            developer_dir="$app/Contents/Developer"
            break
        fi
    done
fi
if [ -z "$developer_dir" ]; then
    echo 'Full Xcode was not found in the selected directory, /Applications, ~/Desktop, or ~/Applications.'
    echo 'Install Xcode (for macOS Sequoia 15.8.x, use Xcode 26.3), open it once, then retry.'
    exit 2
fi
export DEVELOPER_DIR="$developer_dir"
printf 'Active Xcode: %s\n' "$DEVELOPER_DIR"

if [ "${3:-skip-checks}" = reading-checks ]; then
    /usr/bin/xcrun swiftc -swift-version 6 KomangaPocket/Persistence/PocketReadingStore.swift \
        tests/ReadingProgressChecks.swift -o "$PWD/reading-checks"
    "$PWD/reading-checks"
    /usr/bin/xcrun swiftc -swift-version 6 KomangaPocket/Persistence/PocketReadingStore.swift \
        KomangaPocket/Features/Catalog/PocketManga.swift KomangaPocket/Features/Reader/PocketReadingModel.swift \
        tests/ReadingModelChecks.swift -o "$PWD/reading-model-checks"
    "$PWD/reading-model-checks"
    /usr/bin/xcrun swiftc -swift-version 6 KomangaPocket/Persistence/PocketReadingStore.swift \
        KomangaPocket/Persistence/PocketMediaStore.swift KomangaPocket/Features/Catalog/PocketManga.swift \
        KomangaPocket/Networking/ConnectionModels.swift KomangaPocket/Networking/KomgaCatalogModels.swift \
        KomangaPocket/Networking/KomgaClient.swift KomangaPocket/Networking/PocketImageRequests.swift \
        KomangaPocket/Features/Reader/PocketPagePipeline.swift tests/MediaReadingChecks.swift -o "$PWD/media-reading-checks"
    "$PWD/media-reading-checks"
    /usr/bin/xcrun swiftc -swift-version 6 KomangaPocket/Persistence/PocketReadingStore.swift \
        KomangaPocket/Persistence/PocketMediaStore.swift KomangaPocket/Features/Catalog/PocketManga.swift \
        KomangaPocket/Networking/ConnectionModels.swift KomangaPocket/Networking/KomgaCatalogModels.swift \
        KomangaPocket/Networking/KomgaClient.swift KomangaPocket/Features/Downloads/PocketDownloadModel.swift \
        tests/OfflineQueueChecks.swift -o "$PWD/offline-queue-checks"
    "$PWD/offline-queue-checks"
fi

pgrep_status=0
/usr/bin/pgrep -lx xcodebuild || pgrep_status=$?
case "$pgrep_status" in
    0) echo 'An Xcode build is already running.'; exit 3 ;;
    1) ;;
    *) echo 'Unable to check running Xcode builds.'; exit 3 ;;
esac

build_log="$PWD/komanga-build.log"
build_status=0
/usr/bin/xcodebuild -project KomangaPocket.xcodeproj -scheme KomangaPocket -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$PWD/Build" \
    CODE_SIGNING_ALLOWED=NO build >"$build_log" 2>&1 || build_status=$?
if [ "$build_status" -ne 0 ]; then
    /usr/bin/grep -E -A 2 '(^|: )error:|While emitting IR|While evaluating request IRGen' "$build_log" | /usr/bin/head -n 80 || true
    /usr/bin/tail -n 100 "$build_log"
    exit "$build_status"
fi
/usr/bin/tail -n 12 "$build_log"

device_lines=$(/usr/bin/xcrun simctl list devices available)
device=$(printf '%s\n' "$device_lines" | /usr/bin/awk -F '[(]' '/iPhone/ && /\(Booted\)/ { sub(/\).*/, "", $2); print $2; exit }')
if [ -z "$device" ]; then
    device=$(printf '%s\n' "$device_lines" | /usr/bin/awk -F '[(]' '/iPhone/ && /\(Shutdown\)/ { sub(/\).*/, "", $2); print $2; exit }')
    if [ -z "$device" ]; then
        echo 'Build succeeded. No iPhone simulator device is available.'
        exit 4
    fi
    /usr/bin/xcrun simctl boot "$device"
fi
printf 'SIMULATOR_DEVICE=%s\n' "$device"
/usr/bin/xcrun simctl bootstatus "$device" -b
/usr/bin/open -a "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$device"
/usr/bin/xcrun simctl install "$device" "$PWD/Build/Build/Products/Debug-iphonesimulator/KomangaPocket.app"
bundle_id=com.chrisshen.komangapocket

original_appearance=$(/usr/bin/xcrun simctl ui "$device" appearance)
restore_appearance() {
    case "$original_appearance" in
        light|dark) /usr/bin/xcrun simctl ui "$device" appearance "$original_appearance" >/dev/null 2>&1 || true ;;
    esac
}
trap restore_appearance EXIT
capture_screen() {
    local name="$1"
    local screenshot="$PWD/$name.png"
    /bin/sleep 2
    /usr/bin/xcrun simctl io "$device" screenshot "$screenshot"
    printf 'KOMANGA_IMAGE_%s=' "$name"
    /usr/bin/base64 -i "$screenshot" | /usr/bin/tr -d '\n'
    printf '\n'
}

if [ "${2:-connection}" = demo ]; then
    /usr/bin/xcrun simctl ui "$device" appearance light
    for screen in home library detail reader me; do
        /usr/bin/xcrun simctl launch --terminate-running-process "$device" "$bundle_id" --pocket-preview "$screen"
        capture_screen "$screen"
    done
    /usr/bin/xcrun simctl launch --terminate-running-process "$device" "$bundle_id" --pocket-preview home
else
    /usr/bin/xcrun simctl launch --terminate-running-process "$device" "$bundle_id"
    for appearance in light dark; do
        /usr/bin/xcrun simctl ui "$device" appearance "$appearance"
        capture_screen "onboarding-$appearance"
    done
fi
printf 'KOMANGA_SIMULATOR_LAUNCHED=1\n'
