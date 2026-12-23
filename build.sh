#!/bin/bash
# Builds SnoopDecrypt.app + snoopdecrypt CLI and packages rootless and rootful .debs.
# Needs macOS with Xcode, ldid and dpkg (brew install ldid dpkg).
set -euo pipefail
cd "$(dirname "$0")"

BUILD_NO="${BUILD_NO:-0}"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC=$(xcrun --sdk iphoneos -f clang)
FLAGS=(-isysroot "$SDK" -arch arm64 -miphoneos-version-min=14.0 -O2 -Wall)
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" app/Info.plist)

rm -rf build && mkdir -p build/obj build/SnoopDecrypt.app

"$CC" "${FLAGS[@]}" -c src/sd_engine.c -o build/obj/sd_engine.o
"$CC" "${FLAGS[@]}" -c src/cli.c -o build/obj/cli.o
"$CC" "${FLAGS[@]}" -fobjc-arc -c app/main.m -o build/obj/main.o

"$CC" "${FLAGS[@]}" build/obj/main.o build/obj/sd_engine.o \
    -framework UIKit -framework Foundation -framework CoreFoundation -lz \
    -o build/SnoopDecrypt.app/SnoopDecrypt
"$CC" "${FLAGS[@]}" build/obj/cli.o build/obj/sd_engine.o \
    -framework CoreFoundation -lz -o build/snoopdecrypt

cp app/Info.plist app/Resources/*.png build/SnoopDecrypt.app/
plutil -convert binary1 build/SnoopDecrypt.app/Info.plist
ldid -Sentitlements.plist build/SnoopDecrypt.app/SnoopDecrypt
ldid -Sentitlements.plist build/snoopdecrypt

make_deb() {
    local prefix="$1" arch="$2" flavour="$3"
    local root="build/deb-$flavour"
    mkdir -p "$root/DEBIAN" "$root$prefix/Applications" "$root$prefix/usr/bin"
    cp -R build/SnoopDecrypt.app "$root$prefix/Applications/"
    cp build/snoopdecrypt "$root$prefix/usr/bin/"
    chmod 755 "$root$prefix/Applications/SnoopDecrypt.app/SnoopDecrypt" "$root$prefix/usr/bin/snoopdecrypt"
    cat > "$root/DEBIAN/control" <<CONTROL
Package: com.snoopytools.snoopdecrypt
Name: SnoopDecrypt
Version: $VERSION-$BUILD_NO
Architecture: $arch
Maintainer: gremlin247
Author: gremlin247
Section: Utilities
Description: Decrypt your installed App Store apps to IPAs for tweak development.
CONTROL
    cat > "$root/DEBIAN/postinst" <<POST
#!/bin/sh
$prefix/usr/bin/uicache -p $prefix/Applications/SnoopDecrypt.app || true
exit 0
POST
    cat > "$root/DEBIAN/prerm" <<PRE
#!/bin/sh
$prefix/usr/bin/uicache -u $prefix/Applications/SnoopDecrypt.app || true
exit 0
PRE
    chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/prerm"
    dpkg-deb -Zgzip --root-owner-group -b "$root" \
        "build/com.snoopytools.snoopdecrypt_${VERSION}-${BUILD_NO}_${arch}.deb"
}

make_deb /var/jb iphoneos-arm64 rootless
make_deb ""      iphoneos-arm   rootful
ls -la build/*.deb
