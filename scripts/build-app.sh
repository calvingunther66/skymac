#!/bin/sh
# Builds and signs Skymac.app. Needs Xcode 27.
#
#   scripts/build-app.sh [--install]
#
# --install puts it in ~/Applications. Otherwise it stays in build/.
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
swift build -c release --product SkymacApp --explicit-target-dependency-import-check error
products=$(swift build -c release --show-bin-path)

work=build/work
app=build/Skymac.app
rm -rf "$work" "$app"
mkdir -p "$work" "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/SkymacApp" "$app/Contents/MacOS/Skymac"
strip -x "$app/Contents/MacOS/Skymac"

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

codesign --force --identifier "$id" --sign "$identity" "$app"
codesign --verify --strict "$app"

if [ -n "$install" ]; then
  mkdir -p "$HOME/Applications"
  # Replaced in one step, so a failed copy never leaves half an app.
  rm -rf "$HOME/Applications/.Skymac.app.new"
  cp -R "$app" "$HOME/Applications/.Skymac.app.new"
  rm -rf "$HOME/Applications/Skymac.app"
  mv "$HOME/Applications/.Skymac.app.new" "$HOME/Applications/Skymac.app"
  app=$HOME/Applications/Skymac.app
fi
echo "Built $app"
