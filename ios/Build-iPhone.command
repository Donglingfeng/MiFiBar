#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 && [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo '未找到 iOS SDK。请安装完整 Xcode，打开一次并完成组件安装。'
    exit 1
fi
echo '正在用模拟数据检测 MiFiBar 核心功能…'
bash test.sh
echo '正在构建 iPhone 版…'
bash build.sh
echo "构建完成，请自行签名后安装。文件位于 $PWD/build/MiFiBar-unsigned.ipa"
open -R "$PWD/build/MiFiBar-unsigned.ipa"
