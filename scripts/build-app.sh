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
for product in SkymacApp skymac-mcp skymac-cli skymac-restart skymac-script skymac-read skymac-display; do
  swift build -c release --product $product --explicit-target-dependency-import-check error
done
products=$(swift build -c release --show-bin-path)

work=build/work
app=$work/Skymac.app
rm -rf "$work"
mkdir -p "$work" "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" \
  "$app/Contents/Library/Helpers" "$app/Contents/Library/LaunchAgents"
cp "$products/SkymacApp" "$app/Contents/MacOS/Skymac"
cp "$products/skymac-mcp" "$app/Contents/MacOS/skymac-mcp"
# Not named skymac: the file system ignores case, and Skymac is there.
cp "$products/skymac-cli" "$app/Contents/MacOS/skymac-cli"
cp "$products/skymac-restart" "$products/skymac-script" "$products/skymac-read" "$products/skymac-display" "$app/Contents/Library/Helpers/"
strip -x "$app"/Contents/MacOS/* "$app"/Contents/Library/Helpers/*
cp Resources/crash-recovery.plist "$app/Contents/Library/LaunchAgents/$id.crash-recovery.plist"

# The recorder's libraries. Both come with ggml, in the same version, and llama's is the
# fuller one, so it is copied last.
for library in whisper llama; do
  for file in Recorder/Vendors/$library/lib/*.[01].dylib Recorder/Vendors/$library/lib/*.coreml.dylib; do
    case $file in *'*'* | *.0.0.1.dylib) continue ;; esac
    cp -L "$file" "$app/Contents/Frameworks/"
  done
done
# The app looks for libraries in itself only, not in this build folder.
otool -l "$app/Contents/MacOS/Skymac" | awk '/LC_RPATH/ {f = 1} f && / path \// {print $2; f = 0}' |
  while read -r path; do install_name_tool -delete_rpath "$path" "$app/Contents/MacOS/Skymac" 2>/dev/null; done

# Shortcuts and Spotlight read the app's actions from this. Only the app's own build counts: a build for the tests lies beside
# it, and with both each action has its inputs twice. macOS then crashes whenever it lists the actions, of all apps.
sdk=$(xcrun --sdk macosx --show-sdk-path)
toolchain=$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")
find "$PWD"/Sources/SkymacApp -name '*.swift' >"$work/sources"
find "$PWD/.build/out/Intermediates.noindex/skymac.build/Release" \
  -path '*/SkymacApp-p.build/*' -name '*.swiftconstvalues' >"$work/constvalues"
xcrun appintentsmetadataprocessor --output "$app/Contents/Resources" \
  --toolchain-dir "$toolchain" --module-name SkymacApp --sdk-root "$sdk" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
  --platform-family macOS --deployment-target 27.0 \
  --target-triple "$(uname -m)-apple-macos27.0" \
  --source-file-list "$work/sources" --swift-const-vals-list "$work/constvalues" \
  --no-app-shortcuts-localization --force --quiet-warnings
/usr/bin/python3 - "$app/Contents/Resources/Metadata.appintents/extract.actionsdata" <<'EOF'
import json, sys
actions = json.load(open(sys.argv[1]))["actions"]
names = {name: [each["name"] for each in action["parameters"]] for name, action in actions.items()}
if set(names) != {"AskClaude", "TalkToClaude"} or any(len(set(each)) != len(each) for each in names.values()):
    sys.exit(f"The list of actions for Shortcuts is wrong: {names}")
EOF

xcrun actool Resources/AppIcon.icon Recorder/UI/Assets.xcassets --compile "$app/Contents/Resources" --app-icon AppIcon \
  --platform macosx --minimum-deployment-target 27.0 --target-device mac \
  --output-partial-info-plist "$work/icon.plist" --errors \
  --output-format human-readable-text >"$work/actool.log" ||
  { cat "$work/actool.log" >&2; exit 1; }

plist=$app/Contents/Info.plist
cp Resources/Info.plist "$plist"
plutil -insert CFBundleIdentifier -string "$id" "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"
plutil -insert RecorderGitCommit -string "$(git rev-parse --short HEAD)" "$plist"
plutil -insert RecorderGitCommitFull -string "$(git rev-parse HEAD)" "$plist"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"

for file in "$app"/Contents/Frameworks/*.dylib; do codesign --force --sign "$identity" "$file"; done
codesign --force --identifier "$id.restart" --sign "$identity" "$app/Contents/Library/Helpers/skymac-restart"
codesign --force --identifier "$id.script" --sign "$identity" "$app/Contents/Library/Helpers/skymac-script"
codesign --force --identifier "$id.read" --sign "$identity" "$app/Contents/Library/Helpers/skymac-read"
codesign --force --identifier "$id.display" --sign "$identity" "$app/Contents/Library/Helpers/skymac-display"
codesign --force --identifier "$id.mcp" --sign "$identity" "$app/Contents/MacOS/skymac-mcp"
codesign --force --identifier "$id.cli" --sign "$identity" "$app/Contents/MacOS/skymac-cli"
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
