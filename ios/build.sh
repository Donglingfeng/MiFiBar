#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -project MiFiBar.xcodeproj -target MiFiBar -configuration Release \
  -sdk iphoneos SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/Payload"
ditto build/Release-iphoneos/MiFiBar.app "$work/Payload/MiFiBar.app"
test -x "$work/Payload/MiFiBar.app/MiFiBar"
test -x "$work/Payload/MiFiBar.app/PlugIns/MiFiWidgets.appex/MiFiWidgets"
ditto -c -k --keepParent "$work/Payload" build/MiFiBar-unsigned.ipa
unzip -tq build/MiFiBar-unsigned.ipa
