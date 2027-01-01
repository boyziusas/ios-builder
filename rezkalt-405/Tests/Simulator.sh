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
status=0
harvest() {
    # Copy a scene result out of the app container immediately: the final
    # report must not depend on the container surviving later launches.
    if [[ -s "$data/Documents/$1.txt" ]]; then
        cp "$data/Documents/$1.txt" "$dest/$1.txt" || true
    fi
    if [[ -s "$data/Documents/$1-stage.txt" ]]; then
        cp "$data/Documents/$1-stage.txt" "$dest/$1-stage.txt" || true
    fi
}
for name in programme import imported badfile external compatible mkv avi picker quality header covers warm player seven live; do
    if [[ "$name" == player || "$name" == trailer || "$name" == paused || "$name" == early || "$name" == cancel ]]; then test -f "$bundle/sample.mp4" || continue; fi
    data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
    rm -f "$data/Documents/$name.txt" "$data/Documents/$name-stage.txt" "$dest/$name.txt" "$dest/$name-stage.txt"
    if [[ "$name" == player ]]; then
        rm -f "$data/Documents/controls.txt" "$data/Documents/popover.txt" "$dest/controls.txt" "$dest/popover.txt"
    fi
    launch="$(SIMCTL_CHILD_RZ_SCENE="$name" xcrun simctl launch --terminate-running-process "$phone" lt.matas.RezkaLT)"
    pid="$(echo "$launch" | awk 'END {print $NF}')"
    # Container path can change on first launch; always re-resolve it
    # before polling/harvesting instead of trusting the pre-launch path.
    data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
    if [ "$name" = warm ]; then sleep 13; elif [[ "$name" == mkv || "$name" == avi ]]; then sleep 10; elif [ "$name" = player ]; then
        for _ in {1..18}; do [[ -s "$data/Documents/popover.txt" ]] && break; sleep 1; done
    elif [ "$name" = seven ]; then sleep 17; elif [ "$name" = live ]; then sleep 73; elif [ "$name" = programme ]; then sleep 10; elif [ "$name" = home ]; then sleep 5; elif [ "$name" = external ]; then sleep 12; elif [[ "$name" == compatible || "$name" == warm || "$name" == import || "$name" == badfile ]]; then sleep 8; else sleep 3; fi
    # Result scenes finish asynchronously; fixed sleeps killed the app
    # before compatible/mkv/avi/warm wrote their result on slow CI.
    # mkv/avi run index+server+range+asset+seek+frame checks whose
    # bounded deadlines alone can exceed 120s on a slow runner.
    case "$name" in
      programme|import|imported|badfile|external|compatible|warm|seven)
        for _ in $(seq 1 120); do grep -qsE '^(PASS|FAIL)' "$data/Documents/$name.txt" && break; sleep 1; done ;;
      mkv|avi)
        for _ in $(seq 1 240); do grep -qsE '^(PASS|FAIL)' "$data/Documents/$name.txt" && break; sleep 1; done ;;
    esac
    case "$name" in
      programme|import|imported|badfile|external|compatible|mkv|avi|warm|seven)
        if ! grep -qsE '^(PASS|FAIL)' "$data/Documents/$name.txt"; then
            echo "FAIL timeout $name: no PASS/FAIL result written"
            cat "$data/Documents/$name-stage.txt" 2>/dev/null || echo "NOTE no $name stage file"
            status=1
        fi ;;
    esac
    harvest "$name"
    if [[ "$name" == player ]]; then harvest controls; harvest popover; fi
    if kill -0 "$pid" 2>/dev/null; then
        echo "PASS launch $name"
    else
        echo "FAIL launch $name: process $pid not running"
        status=1
    fi
    xcrun simctl io "$phone" screenshot "$dest/$name.png" || { echo "FAIL screenshot $name"; status=1; }
done
data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
# live/routes/metadata are informational network probes, not assertions:
# report them when present, note them when absent, never fail on them
# and never let a missing file abort the scene report below.
for info in routes live metadata; do
    if [[ -s "$data/Documents/$info.txt" ]]; then
        cat "$data/Documents/$info.txt" || true; echo
    else
        echo "NOTE missing $info.txt (informational probe did not finish)"
    fi
done
for name in programme import imported badfile external compatible warm controls popover mkv avi seven; do
    result=""
    if [[ -s "$dest/$name.txt" ]]; then
        result="$(cat "$dest/$name.txt" 2>/dev/null || true)"
    elif [[ -s "$data/Documents/$name.txt" ]]; then
        result="$(cat "$data/Documents/$name.txt" 2>/dev/null || true)"
    fi
    if [[ -z "$result" ]]; then
        result="FAIL missing $name result"
    fi
    echo "$result"
    # Stage file is optional diagnostics. A bare `cat` here under
    # `set -e` killed the report after the first scene (programme has
    # no stage file), hiding every later result and forcing exit 1.
    if [[ -s "$dest/$name-stage.txt" ]]; then
        cat "$dest/$name-stage.txt" 2>/dev/null || true; echo
    elif [[ -s "$data/Documents/$name-stage.txt" ]]; then
        cat "$data/Documents/$name-stage.txt" 2>/dev/null || true; echo
    fi
    [[ "$result" = PASS* ]] || status=1
done
# Belt and braces (run 12 reported SIMULATOR_EXIT=0 with mkv/avi
# FAIL): any harvested result starting with FAIL fails the run,
# even if a scene was added to the harvest list but not the report
# list above.
if grep -qs '^FAIL' "$dest"/*.txt; then status=1; fi
echo "=== simulator diagnostics (harvested) ==="
for f in "$dest"/*.txt; do
    [[ -e "$f" ]] || continue
    echo "--- $(basename "$f")"
    cat "$f" 2>/dev/null || true; echo
done
if [[ "$status" -eq 0 ]]; then echo "PASS simulator scenes"; else echo "FAIL simulator scenes"; fi
exit "$status"
