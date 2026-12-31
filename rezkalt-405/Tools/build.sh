#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 Tools/project.py
python3 Tests/NativeOnly.py
swiftc -swift-version 5 Core/*.swift App/MatroskaRemux.swift App/Theater.swift Tests/MockPlayback.swift Tests/Regression.swift -o "$RUNNER_TEMP/suite"
RZ_TRACK_CHECK="$RUNNER_TEMP/tracks.mp4" "$RUNNER_TEMP/suite"
python3 Tests/AudioStreams.py "$RUNNER_TEMP/tracks.mp4"
mkdir -p output
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcodebuild -version
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
if [[ "$sdk" != "27.2" ]]; then
    echo "Reikia iOS 27.2 SDK. Pasirinkta $sdk." >&2
    exit 1
fi
xcodebuild -project RezkaLT.xcodeproj -target RezkaLT -configuration Release -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" CONFIGURATION_BUILD_DIR="$tmp/build" OBJROOT="$tmp/obj" SYMROOT="$tmp/sym" build 2>&1 | tee output/xcode.log
mkdir -p "$tmp/Payload"
ditto "$tmp/build/RezkaLT.app" "$tmp/Payload/RezkaLT.app"
app="$tmp/Payload/RezkaLT.app"
if codesign -dv "$app" >/dev/null 2>&1; then
    codesign --remove-signature "$app"
fi
dest="$PWD/output/RezkaLT_4.0.10_131_iOS27_Unsigned.ipa"
(cd "$tmp" && /usr/bin/zip -qry "$tmp/new.ipa" Payload)
python3 Tools/verify.py "$tmp/new.ipa"
mv "$tmp/new.ipa" "$dest"
shasum -a 256 "$dest"
