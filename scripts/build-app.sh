#!/bin/sh
# Builds and signs Skymac.app. Needs Xcode 27.
#
#   scripts/build-app.sh [--install]
#
# --install moves it to ~/Applications. Otherwise it stays in build/.
#
# The app is put together elsewhere and moved into place once it is signed. macOS ties a
# permission to the app as it is at that moment: granted to a half-built one, it fits no
# finished build.
#
# SKYMAC_SIGN_IDENTITY names the signing certificate, and is the only signing
# setting. The default is the first Apple Development one. macOS ties permissions to
# the certificate and the bundle id, so keep both the same between builds. Set it to
# "-" to sign ad hoc; macOS then forgets every permission at each build.
#
# The steps follow DeskDive's scripts/macos-app.sh. See THIRD_PARTY_NOTICES.md.
set -eu
cd "$(dirname "$0")/.."

id=io.github.calvingunther66.skymac
version=0.1.0
install=
case "${1:-}" in
  --install) install=1 ;;
  "") ;;
  *) echo "usage: scripts/build-app.sh [--install]" >&2; exit 2 ;;
esac

identity=${SKYMAC_SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
  sed -n 's/.*"\(Apple Development: .*\)"$/\1/p' | head -1)}
if [ -z "$identity" ]; then
  echo "No Apple Development certificate. Make one in Xcode > Settings > Accounts, or set" >&2
  echo "SKYMAC_SIGN_IDENTITY (\"-\" signs ad hoc, and permissions are lost at each build)." >&2
  exit 1
fi

# The check keeps Freefall's input code out of every target but SkymacControl.
for product in SkymacApp skymac-mcp; do
  swift build -c release --product $product --explicit-target-dependency-import-check error
done
products=$(swift build -c release --show-bin-path)

work=build/work
app=$work/Skymac.app
rm -rf "$work"
mkdir -p "$work" "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/SkymacApp" "$app/Contents/MacOS/Skymac"
cp "$products/skymac-mcp" "$app/Contents/MacOS/skymac-mcp"
strip -x "$app/Contents/MacOS/Skymac" "$app/Contents/MacOS/skymac-mcp"

# Shortcuts and Spotlight read the app's actions from this.
sdk=$(xcrun --sdk macosx --show-sdk-path)
toolchain=$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")
ls "$PWD"/Sources/SkymacApp/*.swift >"$work/sources"
find "$PWD/.build/out/Intermediates.noindex/skymac.build/Release" \
  -path '*SkymacApp*' -name '*.swiftconstvalues' >"$work/constvalues"
xcrun appintentsmetadataprocessor --output "$app/Contents/Resources" \
  --toolchain-dir "$toolchain" --module-name SkymacApp --sdk-root "$sdk" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
  --platform-family macOS --deployment-target 27.0 \
  --target-triple "$(uname -m)-apple-macos27.0" \
  --source-file-list "$work/sources" --swift-const-vals-list "$work/constvalues" \
  --no-app-shortcuts-localization --force --quiet-warnings

xcrun actool Resources/AppIcon.icon --compile "$app/Contents/Resources" --app-icon AppIcon \
  --platform macosx --minimum-deployment-target 27.0 --target-device mac \
  --output-partial-info-plist "$work/icon.plist" --errors \
  --output-format human-readable-text >"$work/actool.log" ||
  { cat "$work/actool.log" >&2; exit 1; }

plist=$app/Contents/Info.plist
cp Resources/Info.plist "$plist"
plutil -insert CFBundleIdentifier -string "$id" "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"

codesign --force --identifier "$id.mcp" --sign "$identity" "$app/Contents/MacOS/skymac-mcp"
codesign --force --identifier "$id" --sign "$identity" "$app"
codesign --verify --strict "$app"

final=build/Skymac.app
if [ -n "$install" ]; then
  final=$HOME/Applications/Skymac.app
  mkdir -p "$HOME/Applications"
  rm -rf build/Skymac.app
fi
rm -rf "$final"
mv "$app" "$final"
echo "Built $final"
