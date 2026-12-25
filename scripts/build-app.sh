#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

configuration=${1:-debug}
case "$configuration" in
    debug) bundleName=Screenshot-Debug.app ;;
    release) bundleName=Screenshot.app ;;
    *) echo "用法为 $0 [debug|release]" >&2; exit 2 ;;
esac

app="${APP_OUTPUT_ROOT:-release}/$bundleName"
info="$app/Contents/Info.plist"
entitlements=Resources/ScreenshotApp.entitlements
plutil -lint Resources/Info.plist "$entitlements"
executable=$(plutil -extract CFBundleExecutable raw Resources/Info.plist)
xcrun swift build -c "$configuration" --product "$executable"
binaryDirectory=$(xcrun swift build -c "$configuration" --show-bin-path)

mkdir -p "$app/Contents/MacOS"
install -m 755 "$binaryDirectory/$executable" "$app/Contents/MacOS/$executable"
install -m 644 Resources/Info.plist "$info"
if [[ "$configuration" == debug ]]; then
    identifier=$(plutil -extract CFBundleIdentifier raw "$info")
    plutil -replace CFBundleIdentifier -string "$identifier.debug" "$info"
fi

codesign --force --sign "${CODE_SIGN_IDENTITY:--}" --entitlements "$entitlements" "$app"
codesign --verify --strict --verbose "$app"
echo "已生成 $app"
