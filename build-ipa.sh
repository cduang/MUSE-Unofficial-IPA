#!/bin/bash
# 在 Mac 上本地编译未签名 IPA（需要 Xcode）。
# 用法：./build-ipa.sh
# 产物：dist/MuseShell-unsigned.ipa，用 TrollStore（巨魔）安装。
set -euo pipefail
cd "$(dirname "$0")"

swift Tools/make-icon.swift "MuseShell/Assets.xcassets/AppIcon.appiconset/Icon-1024.png"

xcodebuild -project MuseShell.xcodeproj \
  -scheme MuseShell \
  -destination 'generic/platform=iOS' \
  -configuration Release \
  -derivedDataPath build \
  build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=""

APP="build/Build/Products/Release-iphoneos/MuseShell.app"
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist")
echo "MinimumOSVersion: $MIN_OS"
[ "$MIN_OS" = "16.0" ] || { echo "最低系统版本不是 16.0，中止"; exit 1; }

rm -rf "$APP/_CodeSignature" "$APP/embedded.mobileprovision"
rm -rf Payload dist
mkdir -p Payload dist
cp -R "$APP" Payload/
ditto -c -k --sequesterRsrc --keepParent Payload "dist/MuseShell-unsigned.ipa"
rm -rf Payload
echo "完成：dist/MuseShell-unsigned.ipa"
