#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! xcrun simctl list runtimes available | grep 'com.apple.CoreSimulator.SimRuntime.iOS-27-2' >/dev/null; then
  echo 'SKIP No iOS 27.2 simulator runtime'
  exit 0
fi
temp="$(mktemp -d)"
phone=""
cleanup() {
  if [ -n "$phone" ]; then
    xcrun simctl shutdown "$phone" >/dev/null 2>&1 || true
    xcrun simctl delete "$phone" >/dev/null 2>&1 || true
  fi
  rm -rf "$temp"
}
trap cleanup EXIT
cp -R App Core Tools RezkaLT.xcodeproj "$temp/"
cp Tests/Media/index.mkv "$temp/"
cp Tests/CoverSmoke.swift "$temp/App/"
xcrun swift Tests/Video.swift "$temp/sample.mp4"
cd "$temp"
python3 - <<'PY'
from pathlib import Path
# Only the disposable simulator copy accepts an HTTP response from the
# loopback fixture. The device application requires HTTPS.
core = Path("Core/Catalog.swift")
condition = 'let final = http.url, final.scheme == "https"'
assert core.read_text().count(condition) == 1
core.write_text(core.read_text().replace(condition, 'let final = http.url, final.scheme == "https" || (final.scheme == "http" && final.host == "127.0.0.1")'))
src = Path('App/RezkaLT.swift')
s = src.read_text()
assert s.count('            MainTabs()\n') == 1
src.write_text(s.replace('            MainTabs()\n','            CoverSmoke()\n'))
PY
python3 Tools/project.py
xcodebuild -project RezkaLT.xcodeproj -target RezkaLT -configuration Debug -sdk iphonesimulator ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO CONFIGURATION_BUILD_DIR="$temp/app" OBJROOT="$temp/obj" SYMROOT="$temp/sym" build > "$temp/log" 2>&1 || { grep -E "error:" "$temp/log" | cut -c1-300 | head -20; exit 1; }
bundle="$temp/app/RezkaLT.app"
cp sample.mp4 index.mkv "$bundle/"
phone="$(xcrun simctl create 'RezkaLT Cover Test' com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)"
xcrun simctl bootstatus "$phone" -b > "$temp/boot.log"
xcrun simctl install "$phone" "$bundle"
data="$(xcrun simctl get_app_container "$phone" lt.matas.RezkaLT data)"
result="$data/Documents/smoke-result.txt"
run_test() {
  rm -f "$result"
  xcrun simctl launch "$phone" lt.matas.RezkaLT "$@"
  for _ in {1..115}; do
    if [[ -s "$result" ]]; then cat "$result"; echo; grep -q '^PASS' "$result"; return $?; fi
    sleep 1
  done
  echo 'FAIL simulator timed out'
  return 1
}
run_test
xcrun simctl terminate "$phone" lt.matas.RezkaLT
run_test --reopen
