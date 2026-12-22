---
name: build-unsigned-ipa
disable-model-invocation: true
description: Build, archive and package Bittern into an unsigned IPA for sideloading.
---

# Build Unsigned IPA

Build an unsigned `.ipa` file from the Bittern Xcode project for sideloading or testing.

## Prerequisites

- iOS device support must be installed for the deployment target version (check with `xcodebuild -showBuildSettings` or install via Xcode → Settings → Components)
- The project file is at `Bittern.xcodeproj`, scheme is `Bittern`

## Build Steps

Run each step in order. The project root is the current working directory.

### 1. Archive with code signing disabled

```bash
rm -rf build/Bittern.xcarchive

xcodebuild archive \
  -project Bittern.xcodeproj \
  -scheme Bittern \
  -destination 'generic/platform=iOS' \
  -archivePath build/Bittern.xcarchive \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO
```

If the archive step fails with a destination error (e.g. "iOS X.Y is not installed"), tell the user to install the matching iOS platform support in Xcode → Settings → Components.

### 2. Package into IPA

Once the archive succeeds, package the `.app` into an unsigned IPA:

```bash
cd build
rm -rf Payload
mkdir -p Payload
cp -R Bittern.xcarchive/Products/Applications/Bittern.app Payload/

# Drop the 1024 px bitmaps of the app icon (2.6 MB). iOS 26 and later draw
# the icon from its layers, which stay, as do the app's own images and colors.
assets=Payload/Bittern.app/Assets.car
xcrun assetutil --idiom tv --display-gamut all -o build-assets.car "$assets"
xcrun assetutil -I build-assets.car | grep -q IconImageStack && mv build-assets.car "$assets"

rm -f Bittern.ipa
zip -r -q -9 Bittern.ipa Payload
rm -rf Payload
```

The icon bitmaps stay in the archive: App Store Connect needs them, sideloading doesn't.

The output is `build/Bittern.ipa`, an unsigned IPA ready for sideloading.
