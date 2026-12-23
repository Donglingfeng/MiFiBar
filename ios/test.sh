#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
    ../macos/Sources/MiFiBarCore/{Models,RouterClient,TelemetryParser,TrafficLedgerStore,ValidatorsAndCrypto}.swift \
    App/{GatewayStore,MessageThreads,DeviceIdentity}.swift Shared/Usage.swift Tests/Smoke.swift -o "$work/smoke"
"$work/smoke"
