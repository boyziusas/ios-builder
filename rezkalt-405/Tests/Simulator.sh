#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
dest="$PWD/output/simulator"
mkdir -p "$dest"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
echo "Preparing iOS 27.2 fixtures"
python3 Tests/Scenes.py "$temp/scene"
xcrun swift Tests/Video.swift "$temp/sample.mp4"
xcrun swift Tests/Video.swift "$temp/feature.mp4"
cp Tests/Media/index.{mkv,avi} "$temp/"
cd "$temp/scene"
python3 Tools/project.py
xcodebuild -project RezkaLT.xcodeproj -target RezkaLT -configuration Debug -sdk iphonesimulator ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO CONFIGURATION_BUILD_DIR="$temp/app" OBJROOT="$temp/obj" SYMROOT="$temp/sym" build > "$temp/log" 2>&1 || { grep -E "error:" "$temp/log" | head -25; exit 1; }
bundle="$temp/app/RezkaLT.app"
cp "$temp/index.mkv" "$temp/index.avi" "$temp/sample.mp4" "$temp/feature.mp4" "$bundle/"
phone="$(xcrun simctl create 'RezkaLT 15 Pro' com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)"
trap 'xcrun simctl shutdown "$phone" >/dev/null 2>&1 || true; xcrun simctl delete "$phone" >/dev/null 2>&1 || true; rm -rf "$temp"' EXIT
echo "Booting iPhone 15 Pro iOS 27.2"
xcrun simctl bootstatus "$phone" -b
xcrun simctl install "$phone" "$bundle"
for name in programme import imported badfile external compatible mkv avi picker quality header covers warm player seven live; do
    if [[ "$name" == player || "$name" == trailer || "$name" == paused || "$name" == early || "$name" == cancel ]]; then test -f "$bundle/sample.mp4" || continue; fi
    data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
    rm -f "$data/Documents/$name.txt"
    launch="$(SIMCTL_CHILD_RZ_SCENE="$name" xcrun simctl launch --terminate-running-process "$phone" lt.matas.RezkaLT)"
    pid="$(echo "$launch" | awk 'END {print $NF}')"
    if [ "$name" = warm ]; then sleep 13; elif [[ "$name" == mkv || "$name" == avi ]]; then sleep 10; elif [ "$name" = player ]; then
        data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
        for _ in {1..18}; do [[ -s "$data/Documents/popover.txt" ]] && break; sleep 1; done
    elif [ "$name" = seven ]; then sleep 17; elif [ "$name" = live ]; then sleep 73; elif [ "$name" = programme ]; then sleep 10; elif [ "$name" = home ]; then sleep 5; elif [ "$name" = external ]; then sleep 12; elif [[ "$name" == compatible || "$name" == warm || "$name" == import || "$name" == badfile ]]; then sleep 8; else sleep 3; fi
    # Result scenes finish asynchronously; fixed sleeps killed the app
    # before compatible/mkv/avi/warm wrote their result on slow CI.
    case "$name" in
      programme|import|imported|badfile|external|compatible|mkv|avi|warm|seven)
        for _ in $(seq 1 120); do grep -qsE '^(PASS|FAIL)' "$data/Documents/$name.txt" && break; sleep 1; done ;;
    esac
    kill -0 "$pid"
    xcrun simctl io "$phone" screenshot "$dest/$name.png"
    echo "PASS launch $name"
done
data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"

cat "$data/Documents/routes.txt" || true; echo
cat "$data/Documents/live.txt" || true; echo
cat "$data/Documents/metadata.txt" || true; echo
status=0
for name in programme import imported badfile external compatible warm controls popover mkv avi seven; do
    result="$(cat "$data/Documents/$name.txt" 2>/dev/null || echo "FAIL missing $name result")"
    echo "$result"
    cat "$data/Documents/$name-stage.txt" 2>/dev/null; echo
    [[ "$result" = PASS* ]] || status=1
done
exit "$status"
