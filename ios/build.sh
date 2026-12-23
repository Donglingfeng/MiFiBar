#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -project MiFiBar.xcodeproj -target MiFiBar -parallelizeTargets -configuration Release \
  -sdk iphoneos SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/Payload"
ditto --norsrc build/Release-iphoneos/MiFiBar.app "$work/Payload/MiFiBar.app"
test -x "$work/Payload/MiFiBar.app/MiFiBar"
test -x "$work/Payload/MiFiBar.app/PlugIns/MiFiWidgets.appex/MiFiWidgets"
test -s "$work/Payload/MiFiBar.app/Assets.car"
test -s "$work/Payload/MiFiBar.app/Vendors.txt"
test -s "$work/Payload/MiFiBar.app/Notices.txt"
ditto -c -k --norsrc --keepParent "$work/Payload" build/MiFiBar-unsigned.ipa
unzip -tq build/MiFiBar-unsigned.ipa
