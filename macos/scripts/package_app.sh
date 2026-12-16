#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SWIFT="${SWIFT:-$(command -v swift || true)}"
if [[ -z "$SWIFT" || ! -x "$SWIFT" ]]; then
  echo "Error: swift toolchain not found in PATH" >&2
  exit 1
fi

APP_NAME="MiFiBar"
BUNDLE_ID="com.mifibar.app"
VERSION="${VERSION:-1.1.5}"
BUILD_NUMBER="${BUILD_NUMBER:-15}"
UNIVERSAL="${UNIVERSAL:-1}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "[2/4] Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

if [[ "$UNIVERSAL" == "1" ]]; then
  echo "[1/4] Building ${APP_NAME} (release, CLT-compatible universal arm64 + x86_64 via lipo)..."
  "$SWIFT" build -c release --triple arm64-apple-macosx13.0 --product "$APP_NAME"
  ARM64_BIN="$("$SWIFT" build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/${APP_NAME}"
  "$SWIFT" build -c release --triple x86_64-apple-macosx13.0 --product "$APP_NAME"
  X86_64_BIN="$("$SWIFT" build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/${APP_NAME}"
  if [[ ! -x "$ARM64_BIN" || ! -x "$X86_64_BIN" ]]; then
    echo "Error: Built slice missing ($ARM64_BIN / $X86_64_BIN)" >&2
    exit 1
  fi
  /usr/bin/lipo -create -output "$MACOS_DIR/${APP_NAME}" "$ARM64_BIN" "$X86_64_BIN"
else
  echo "[1/4] Building ${APP_NAME} (release, host arch)..."
  "$SWIFT" build -c release --product "$APP_NAME"
  BIN_PATH="$("$SWIFT" build -c release --show-bin-path)/${APP_NAME}"
  if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH" >&2
    exit 1
  fi
  cp "$BIN_PATH" "$MACOS_DIR/${APP_NAME}"
fi

/usr/bin/strip -x "$MACOS_DIR/${APP_NAME}"
chmod 755 "$MACOS_DIR/${APP_NAME}"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

echo "[3/4] Generating AppIcon.icns and Info.plist..."
"$SWIFT" "$ROOT_DIR/scripts/generate_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>MiFiBar 需要访问局域网以读取和管理您的中兴 F50 Pro 随身 Wi-Fi（查看信号、流量、设备与短信）。</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

/usr/bin/plutil -lint "$CONTENTS_DIR/Info.plist"
/usr/bin/xattr -cr "$APP_BUNDLE"

echo "[4/4] Signing and verifying ${APP_BUNDLE}..."
if [[ -n "$CODESIGN_IDENTITY" ]]; then
  echo "Signing with explicit identity '${CODESIGN_IDENTITY}'..."
  if [[ "$CODESIGN_IDENTITY" == Developer\ ID\ Application* ]]; then
    /usr/bin/codesign --force --options runtime --sign "$CODESIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
  else
    /usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
  fi
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"MiFiBar Dev"'; then
  echo "Found local 'MiFiBar Dev' certificate; signing with persistent identity..."
  /usr/bin/codesign --force --sign "MiFiBar Dev" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
else
  echo "Signing ad-hoc (codesign -s -) with identifier ${BUNDLE_ID}..."
  /usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE"
fi

/usr/bin/codesign --verify --deep --strict -vv "$APP_BUNDLE"
echo "Successfully packaged: $APP_BUNDLE"
